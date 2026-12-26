import { randomBytes } from 'node:crypto';
import { readFileSync, writeFileSync, chmodSync, renameSync, rmSync } from 'node:fs';
import path from 'node:path';
import net from 'node:net';
import { verifySignature } from './identity.mjs';

const ALPN = [...Buffer.from('italk-paired-tls/1')];
const DOMAIN = Buffer.from('italk-iroh-phone-v1\n');
const closeConnection = c => { try { c?.close(0n, []); } catch {} };

// This transport accepts only signed proofs from an existing, non-revoked
// phone. It forwards only to the agent's own loopback HTTPS listener. The
// original TLS certificate pin and per-request signatures still apply.
export class IrohNode {
  constructor({stateDir, port, phones, enabled, publicNetwork = true, bindAddr, load = () => import('@number0/iroh'),log=()=>{}}) {
    Object.assign(this,{file:path.join(stateDir,'iroh.key'),settings:path.join(stateDir,'iroh-connectivity.json'),port,phones,publicNetwork,bindAddr,load,log});
    this.diagnostics={incoming:0,authenticated:0,rejected:0,handshakeFailed:0,lastIncomingAt:null,lastAuthenticatedAt:null};
    this.wanted=false;try{this.wanted=JSON.parse(readFileSync(this.settings,'utf8')).enabled===true}catch{}
    this.enabled=enabled??(()=>this.wanted);
    this.endpoint=null;this.starting=false;this.closed=false;this.sessions=new Set();this.nextAttempt=0;this.relayOnline=false;this.error=null;
  }
  status() {
    if(!this.endpoint) return {enabled:this.enabled(),ready:false,relayOnline:false,error:this.error,route:null,diagnostics:{...this.diagnostics}};
    const addr=this.endpoint.addr();
    return {enabled:this.enabled(),ready:true,relayOnline:this.relayOnline,error:null,route:{id:Buffer.from(addr.id().toBytes()).toString('base64url'),addresses:addr.directAddresses().slice(0,16),relayUrl:this.relayOnline?addr.relayUrl():null,publicNetwork:this.publicNetwork},diagnostics:{...this.diagnostics}};
  }
  start(){if(this.timer)return;this.timer=setInterval(()=>this.tick(),2000);this.timer.unref();this.tick();}
  setEnabled(value){if(typeof value!=='boolean')throw Error('invalid_enabled');const tmp=this.settings+'.tmp';try{writeFileSync(tmp,JSON.stringify({enabled:value}),{mode:0o600});renameSync(tmp,this.settings)}finally{rmSync(tmp,{force:true})}this.wanted=value;this.nextAttempt=0;this.tick();return this.status();}
  tick(){
    if(this.closed)return;
    const allowed=new Set(this.phones());
    for(const s of this.sessions)if(s.key&&!allowed.has(s.key)){s.socket?.destroy();closeConnection(s.conn)}
    if(!this.enabled()||!allowed.size){if(this.endpoint)void this.stopEndpoint();return;}
    if(!this.endpoint&&!this.starting&&Date.now()>=this.nextAttempt)void this.open();
  }
  async open(){
    this.starting=true;
    try{
      const {Endpoint}=await this.load();
      let seed;try{seed=readFileSync(this.file)}catch(e){if(e.code!=='ENOENT')throw e;seed=randomBytes(32);writeFileSync(this.file,seed,{mode:0o600,flag:'wx'})}
      if(seed.length!==32)throw Error('invalid_iroh_identity');chmodSync(this.file,0o600);
      const b=Endpoint.builder();this.publicNetwork?b.applyN0():b.applyMinimal();b.secretKey([...seed]);b.alpns([ALPN]);if(this.bindAddr)b.bindAddr(this.bindAddr);
      const ep=await b.bind();if(this.closed||!this.enabled()||!this.phones().length){await ep.close();return;}
      this.endpoint=ep;this.error=null;
      // N-API's threadsafe callback uses (error, value) at runtime even
      // though the generated declaration describes just the value.
      this.watcher=ep.watchHomeRelay((error,urls)=>{if(this.endpoint===ep){const next=(Array.isArray(urls)?urls:Array.isArray(error)?error:[]).length>0;if(next!==this.relayOnline){this.relayOnline=next;this.log('iroh_relay_state',{online:next})}}});
      void this.acceptLoop(ep);
    }catch{this.error='transport_unavailable';this.nextAttempt=Date.now()+30_000;}
    finally{this.starting=false;}
  }
  async acceptLoop(ep){
    try{while(this.endpoint===ep){const incoming=await ep.acceptNext();if(!incoming)break;
      if(this.sessions.size>=12){await incoming.refuse().catch(()=>{});continue;}
      this.diagnostics.incoming++;this.diagnostics.lastIncomingAt=Date.now();
      const slot={conn:null,socket:null,key:null};this.sessions.add(slot);void this.serve(incoming,slot,ep);
    }}catch{}finally{if(this.endpoint===ep){await this.stopEndpoint();this.nextAttempt=Date.now()+5000;}}
  }
  async serve(incoming,slot,ep){
    let timer;let expired=false;
    try{
      timer=setTimeout(()=>{expired=true;closeConnection(slot.conn)},8000);timer.unref();
      const conn=await (await incoming.accept()).connect();slot.conn=conn;if(expired||this.endpoint!==ep)return;
      const bi=await conn.acceptBi();const send=bi.send,recv=bi.recv;
      if(Buffer.from(await recv.readExact(1))[0]!==1)return;
      const nonce=randomBytes(32);await send.writeAll([...nonce]);
      const proof=Buffer.from(await recv.readExact(96)),key=proof.subarray(0,32),signature=proof.subarray(32);
      const key64=key.toString('base64url');
      const message=Buffer.concat([DOMAIN,nonce,Buffer.from(ep.id().toBytes()),Buffer.from(conn.remoteId().toBytes())]);
      if(expired||!this.phones().includes(key64)||!verifySignature(key,message,signature)){this.diagnostics.rejected++;return;}
      slot.key=key64;clearTimeout(timer);
      this.diagnostics.authenticated++;this.diagnostics.lastAuthenticatedAt=Date.now();
      const socket=net.connect({host:'127.0.0.1',port:this.port()});slot.socket=socket;
      socket.on('error',()=>closeConnection(conn));socket.on('close',()=>closeConnection(conn));
      await new Promise((resolve,reject)=>{socket.once('connect',resolve);socket.once('error',reject);socket.once('close',reject)});
      await send.writeAll([1]);
      const upload=async()=>{while(true){const data=Buffer.from(await recv.read(32768));if(!data.length){socket.end();return;}await new Promise((resolve,reject)=>socket.write(data,e=>e?reject(e):resolve()));}};
      const download=async()=>{for await(const chunk of socket){await send.writeAll([...chunk]);}await send.finish();};
      await Promise.race([upload(),download(),conn.closed()]);
    }catch{if(!slot.key)this.diagnostics.handshakeFailed++;}finally{clearTimeout(timer);slot.socket?.destroy();closeConnection(slot.conn);this.sessions.delete(slot);}
  }
  async stopEndpoint(){const ep=this.endpoint;this.endpoint=null;this.relayOnline=false;const watcher=this.watcher;this.watcher=null;for(const s of this.sessions){s.socket?.destroy();closeConnection(s.conn)};await watcher?.stop().catch(()=>{});await ep?.close().catch(()=>{});}
  async close(){this.closed=true;clearInterval(this.timer);await this.stopEndpoint();}
}
