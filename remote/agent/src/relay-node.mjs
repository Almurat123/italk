import { createHash } from 'node:crypto';
import { readFileSync, writeFileSync, renameSync, rmSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import path from 'node:path';
import net from 'node:net';
import WebSocket from 'ws';
import { HttpsProxyAgent } from 'https-proxy-agent';

export function relayURL(raw){
  if(raw==null||raw==='')return null;
  if(typeof raw!=='string'||raw.length>300)throw new Error('invalid_relay_url');
  const u=new URL(raw);if(u.protocol!=='https:'||u.username||u.password||u.search||u.hash||u.pathname!=='/')throw new Error('invalid_relay_url');return u.origin;
}
export function systemProxy(url){
  const host=new URL(url).hostname;
  if(['localhost','127.0.0.1','[::1]'].includes(host))return null;
  const explicit=process.env.HTTPS_PROXY||process.env.https_proxy;
  if(explicit){try{const u=new URL(explicit);if(['http:','https:'].includes(u.protocol))return u.href}catch{}}
  if(process.platform!=='darwin')return null;
  try{const data=execFileSync('/usr/sbin/scutil',['--proxy'],{encoding:'utf8',timeout:1500});
    const get=k=>data.match(new RegExp('^\\s*'+k+'\\s*:\\s*(\\S+)','m'))?.[1];
    const proxyHost=get('HTTPSProxy'),port=Number(get('HTTPSPort'));
    if(get('HTTPSEnable')==='1'&&proxyHost&&/^[a-zA-Z0-9.-]+$/.test(proxyHost)&&port>0&&port<=65535)return `http://${proxyHost}:${port}`;
  }catch{}return null;
}
export class RelayNode {
  constructor({stateDir,identity,phones,port,proxy=systemProxy,websocketOptions={},managed=null}){
    Object.assign(this,{identity,phones,port,proxy,websocketOptions,managed,file:path.join(stateDir,'relay.json')});
    this.route=createHash('sha256').update(identity.publicRaw).digest('hex');this.customURL=null;this.managedEnabled=false;this.sockets=new Set();this.timer=null;this.generation=0;this.backoff=0;this.next=0;this.roster='';
    try{const saved=JSON.parse(readFileSync(this.file,'utf8'));this.customURL=relayURL(saved.url);this.managedEnabled=saved.managedEnabled===true;}catch{}
  }
  get url(){return this.customURL??(this.managedEnabled?this.managed?.origin:null)??null;}
  status(){const online=!!this.url&&[...this.sockets].some(s=>s.phase==='idle'||s.phase==='active');return {url:this.url,online,state:!this.url?'disabled':online?'connected':'connecting',mode:this.customURL?'custom':this.url?'managed':'off',customURL:this.customURL,managedAvailable:!!this.managed,managedEnabled:this.managedEnabled,managedProvider:this.managed?.provider??null,managedRegion:this.managed?.region??null};}
  save(url,managedEnabled){const tmp=this.file+'.tmp';try{writeFileSync(tmp,JSON.stringify({url,managedEnabled}),{mode:0o600});renameSync(tmp,this.file)}finally{rmSync(tmp,{force:true})}this.customURL=url;this.managedEnabled=managedEnabled;this.reset();this.tick();return this.status();}
  set(raw){return this.save(relayURL(raw),this.managedEnabled);}
  setManaged(enabled){if(typeof enabled!=='boolean'||(enabled&&!this.managed))throw new Error('managed_relay_unavailable');return this.save(enabled?null:this.customURL,enabled);}
  start(){if(this.timer)return;this.timer=setInterval(()=>this.tick(),1000);this.timer.unref();this.tick();}
  reset(){this.generation++;for(const s of this.sockets){s.local?.destroy();s.ws.terminate()}this.sockets.clear();this.next=0;this.backoff=0;}
  close(){clearInterval(this.timer);this.timer=null;this.reset();}
  tick(){if(!this.url||!this.timer)return;
    const list=[...new Set(this.phones())].sort().slice(0,64);const roster=list.join(',');if(roster!==this.roster){this.roster=roster;this.reset()}
    if(!list.length||Date.now()<this.next)return;
    const waiting=[...this.sockets].filter(s=>s.phase!=='active').length;
    if(waiting<3&&this.sockets.size<10)this.open(list);
  }
  open(phones){const generation=this.generation;let ws;
    try{const url=new URL('/v1/relay/node',this.url);url.protocol='wss:';const proxy=this.customURL?this.proxy(this.url):null;ws=new WebSocket(url,{handshakeTimeout:8000,maxPayload:65536,perMessageDeflate:false,...(proxy?{agent:new HttpsProxyAgent(proxy)}:{}),...this.websocketOptions});}catch{this.failed();return;}
    const slot={ws,phase:'challenge',local:null};this.sockets.add(slot);
    const deadline=setTimeout(()=>ws.terminate(),12000);deadline.unref();
    ws.on('error',()=>ws.terminate());ws.on('close',()=>{clearTimeout(deadline);slot.local?.destroy();this.sockets.delete(slot);if(generation===this.generation&&['challenge','registering'].includes(slot.phase))this.failed();});
    ws.on('message',(data,binary)=>{
      if(generation!==this.generation)return ws.terminate();
      if(slot.phase==='active'){
        if(!binary||!slot.local||slot.local.writableLength+data.length>1024*1024)return ws.terminate();
        ws.pause();slot.local.write(data,err=>{if(err)ws.terminate();else if(ws.readyState===WebSocket.OPEN)ws.resume()});return;
      }
      if(binary||data.length>1024)return ws.terminate();let m;try{m=JSON.parse(data.toString())}catch{return ws.terminate()}
      if(slot.phase==='challenge'&&m.type==='challenge'&&/^[A-Za-z0-9_-]{43}$/.test(m.nonce)){
        const signature=this.identity.sign(`italk-relay-v1\nnode\n${m.nonce}\n${this.route}\n${phones.join(',')}`).toString('base64url');
        ws.send(JSON.stringify({type:'register',route:this.route,key:this.identity.publicRaw.toString('base64url'),phones,signature}));slot.phase='registering';
      }else if(slot.phase==='registering'&&m.type==='registered'){slot.phase='idle';clearTimeout(deadline);this.backoff=0;this.next=0;
      }else if(slot.phase==='idle'&&m.type==='attached'){
        slot.phase='active';const local=net.connect({host:'127.0.0.1',port:this.port()});slot.local=local;
        local.on('error',()=>ws.terminate());local.on('close',()=>ws.close());
        local.on('data',data=>{if(ws.readyState!==WebSocket.OPEN||ws.bufferedAmount+data.length>1024*1024){local.destroy();return}local.pause();ws.send(data,{binary:true},err=>{if(err)local.destroy();else local.resume()})});
        this.tick();
      }else ws.terminate();
    });
  }
  failed(){this.backoff=Math.min(30,Math.max(1,this.backoff*2));this.next=Date.now()+this.backoff*1000;}
}
