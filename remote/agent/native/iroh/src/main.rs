//! Private child process: authenticated Iroh streams to one local Agent HTTPS port.
//! Configuration/roster arrive only through the parent's anonymous stdin pipe.
use anyhow::{Context, Result, ensure};
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD as B64};
use iroh::{Endpoint, SecretKey, PublicKey, Signature, endpoint::{presets, Connection, PortmapperConfig, QuicTransportConfig}};
use serde::Deserialize;
use serde_json::json;
use std::{collections::HashSet, net::{Ipv4Addr, SocketAddr}, sync::Arc, time::{Duration,SystemTime,UNIX_EPOCH}};
use tokio::{io::{AsyncBufReadExt, AsyncWriteExt, BufReader}, net::TcpStream, sync::{Semaphore,OwnedSemaphorePermit,watch,mpsc}, time::timeout};
const ALPN: &[u8]=b"italk-paired-tls/1";
const DOMAIN: &[u8]=b"italk-iroh-phone-v1\n";
#[derive(Deserialize)] #[serde(rename_all="camelCase")]
struct Config { seed:String, port:u16, phones:Vec<String>, public_network:bool, bind_addr:Option<SocketAddr>, proxy:Option<String> }
#[derive(Deserialize)] struct Roster { phones:Vec<String> }
fn roster(values:Vec<String>)->Result<HashSet<[u8;32]>> {ensure!(values.len()<=4096,"roster too large");values.into_iter().map(|v| B64.decode(v)?.try_into().map_err(|_|anyhow::anyhow!("bad key"))).collect()}
fn now()->u64{SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default().as_millis() as u64}
#[derive(Clone,Copy)] enum Event { Incoming, Authenticated, Rejected, Failed }
async fn serve(conn:Connection, port:u16, mut allowed:watch::Receiver<HashSet<[u8;32]>>, local:[u8;32], events:mpsc::Sender<Event>, pending:OwnedSemaphorePermit, active:Arc<Semaphore>)->Result<()> {
    let result=async {
        let proof=timeout(Duration::from_secs(8), async {
            let (mut send,mut recv)=conn.accept_bi().await?;
            let mut version=[0;1];recv.read_exact(&mut version).await?;ensure!(version==[1],"bad version");
            let mut nonce=[0;32];getrandom::fill(&mut nonce).map_err(|_|anyhow::anyhow!("entropy unavailable"))?;
            send.write_all(&nonce).await?;
            let mut proof=[0;96];recv.read_exact(&mut proof).await?;
            let key:[u8;32]=proof[..32].try_into()?;
            let mut message=DOMAIN.to_vec();message.extend_from_slice(&nonce);message.extend_from_slice(&local);message.extend_from_slice(conn.remote_id().as_bytes());
            let valid=allowed.borrow().contains(&key)&&PublicKey::from_bytes(&key).is_ok_and(|pk|pk.verify(&message,&Signature::from_bytes(proof[32..].try_into().unwrap())).is_ok());
            Ok::<_,anyhow::Error>((valid,key,send,recv))
        }).await;
        let (valid,key,mut send,mut recv)=match proof{Ok(Ok(p))=>p,_=>{let _=events.send(Event::Failed).await;return Ok(())}};
        if !valid || !allowed.borrow().contains(&key){let _=events.send(Event::Rejected).await;return Ok(())}
        let Ok(_active)=active.try_acquire_owned() else{return Ok(())};
        drop(pending);
        let socket=timeout(Duration::from_secs(3),TcpStream::connect((Ipv4Addr::LOCALHOST,port))).await??;
        if !allowed.borrow().contains(&key){return Ok(())}
        send.write_all(&[1]).await?;let _=events.send(Event::Authenticated).await;
        let (mut rd,mut wr)=socket.into_split();
        let transfer=async {
            let up=async{tokio::io::copy(&mut recv,&mut wr).await?;wr.shutdown().await?;Ok::<_,anyhow::Error>(())};
            let down=async{tokio::io::copy(&mut rd,&mut send).await?;send.finish()?;Ok::<_,anyhow::Error>(())};
            tokio::try_join!(up,down)?;Ok::<_,anyhow::Error>(())
        };
        let revoked=async{loop{if !allowed.borrow_and_update().contains(&key){break}if allowed.changed().await.is_err(){break}}};
        tokio::select!{r=transfer=>r,_=revoked=>Ok(()),_=conn.closed()=>Ok(())}
    }.await;
    conn.close(0u32.into(),b"closed");result
}
#[tokio::main] async fn main()->Result<()> {
    let mut lines=BufReader::new(tokio::io::stdin()).lines();
    let config:Config=serde_json::from_str(&lines.next_line().await?.context("missing config")?)?;
    ensure!(config.port>0,"invalid port");let seed:[u8;32]=B64.decode(config.seed)?.try_into().map_err(|_|anyhow::anyhow!("bad seed"))?;
    let mut b=if config.public_network{Endpoint::builder(presets::N0)}else{Endpoint::builder(presets::Minimal)};
    b=b.secret_key(SecretKey::from_bytes(&seed)).alpns(vec![ALPN.to_vec()]).portmapper_config(PortmapperConfig::Disabled).transport_config(QuicTransportConfig::builder().max_concurrent_bidi_streams(1u32.into()).max_concurrent_uni_streams(0u32.into()).build());
    if let Some(addr)=config.bind_addr{b=b.bind_addr(addr)?;}
    if config.public_network{if let Some(proxy)=config.proxy{let u=proxy.parse()?;b=b.proxy_url(u);}}
    let ep=b.bind().await?;let local=*ep.id().as_bytes();let (tx,rx)=watch::channel(roster(config.phones)?);let (events,mut incoming)=mpsc::channel(64);let slots=Arc::new(Semaphore::new(8));let active=Arc::new(Semaphore::new(12));let mut interval=tokio::time::interval(Duration::from_secs(1));
    let (mut total,mut authenticated,mut rejected,mut failed,mut last_incoming,mut last_auth)=(0u64,0u64,0u64,0u64,None,None);
    loop{tokio::select!{
        line=lines.next_line()=>{match line?{Some(l)=>{let r:Roster=serde_json::from_str(&l)?;tx.send_replace(roster(r.phones)?);},None=>break}},
        accepted=ep.accept()=>{let Some(c)=accepted else{break};if let Ok(permit)=slots.clone().try_acquire_owned(){let events=events.clone();let rx=rx.clone();let port=config.port;let active=active.clone();tokio::spawn(async move{let _=events.send(Event::Incoming).await;match timeout(Duration::from_secs(8),c).await{Ok(Ok(conn))=>{let _=serve(conn,port,rx,local,events,permit,active).await;},_=>{let _=events.send(Event::Failed).await;}}});}else{c.refuse();}},
        event=incoming.recv()=>{match event{Some(Event::Incoming)=>{total+=1;last_incoming=Some(now())},Some(Event::Authenticated)=>{authenticated+=1;last_auth=Some(now())},Some(Event::Rejected)=>rejected+=1,Some(Event::Failed)=>failed+=1,None=>break}},
        _=interval.tick()=>{let addr=ep.addr();let relay=addr.relay_urls().next().map(ToString::to_string);let addresses:Vec<_>=addr.ip_addrs().take(16).map(ToString::to_string).collect();println!("{}",json!({"route":{"id":B64.encode(local),"addresses":addresses,"relayUrl":relay,"publicNetwork":config.public_network},"relayOnline":relay.is_some(),"diagnostics":{"incoming":total,"authenticated":authenticated,"rejected":rejected,"handshakeFailed":failed,"lastIncomingAt":last_incoming,"lastAuthenticatedAt":last_auth}}));}
    }}
    tx.send_replace(HashSet::new());ep.close().await;Ok(())
}
