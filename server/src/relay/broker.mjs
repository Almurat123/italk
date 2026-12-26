import { createHash, createPublicKey, randomBytes, verify } from 'node:crypto';
import { WebSocketServer, WebSocket } from 'ws';

const keyPattern=/^[A-Za-z0-9_-]{43}$/;
const sigPattern=/^[A-Za-z0-9_-]{86}$/;
const routePattern=/^[a-f0-9]{64}$/;
const routeFor=key=>createHash('sha256').update(Buffer.from(key,'base64url')).digest('hex');
const canonicalKey=k=>typeof k==='string'&&keyPattern.test(k)&&Buffer.from(k,'base64url').toString('base64url')===k;
function verified(key,signature,message){
  if(!canonicalKey(key)||typeof signature!=='string'||!sigPattern.test(signature))return false;
  try{return verify(null,Buffer.from(message),createPublicKey({key:Buffer.concat([Buffer.from('302a300506032b6570032100','hex'),Buffer.from(key,'base64url')]),format:'der',type:'spki'}),Buffer.from(signature,'base64url'));}catch{return false}
}
const registerMessage=(nonce,route,phones)=>`italk-relay-v1\nnode\n${nonce}\n${route}\n${phones.join(',')}`;
const connectMessage=(nonce,route,key)=>`italk-relay-v1\nphone\n${nonce}\n${route}\n${key}`;

// The relay sees public keys, routing metadata, and encrypted TLS records.
// The original Mac HTTPS service remains the TLS endpoint. No HTTP parsing,
// private keys, model content, or arbitrary destination forwarding here.
export function attachRelay(server,{allowedNodes,maxSockets=256,slotsPerNode=12,handshakeMs=8000}={}){
  if(!(allowedNodes instanceof Set)||!allowedNodes.size||[...allowedNodes].some(k=>!routePattern.test(k)))throw new Error('Explicit relay node admission required');
  const wss=new WebSocketServer({noServer:true,maxPayload:65536,perMessageDeflate:false});
  const nodes=new Map(), all=new Set(), ips=new Map();
  let closed=false;
  const send=(ws,value)=>{if(ws.readyState===WebSocket.OPEN)ws.send(JSON.stringify(value));};
  function drop(ws,code=1008,reason='relay_rejected'){if(ws.readyState===WebSocket.OPEN)ws.close(code,reason);else ws.terminate();}
  function forward(from,to){
    from.on('message',(data,binary)=>{
      if(!binary||to.readyState!==WebSocket.OPEN||to.bufferedAmount+data.length>1024*1024){from.terminate();to.terminate();return;}
      from.pause();to.send(data,{binary:true},err=>{if(err){from.terminate();to.terminate();}else if(from.readyState===WebSocket.OPEN)from.resume();});
    });
  }
  function upgrade(req,socket,head){
    const role=req.url==='/v1/relay/node'?'node':req.url==='/v1/relay/connect'?'phone':null;
    if(!role){socket.destroy();return;}
    const ip=req.socket.remoteAddress||'unknown';
    if(closed||all.size>=maxSockets||(ips.get(ip)||0)>=maxSockets){socket.end('HTTP/1.1 503 Service Unavailable\r\nConnection: close\r\n\r\n');return;}
    wss.handleUpgrade(req,socket,head,ws=>{
      all.add(ws);ips.set(ip,(ips.get(ip)||0)+1);ws.alive=true;
      const nonce=randomBytes(32).toString('base64url');let slot=null,peer=null;
      const deadline=setTimeout(()=>drop(ws),handshakeMs);deadline.unref();
      ws.on('error',()=>ws.terminate());ws.on('pong',()=>{ws.alive=true});
      ws.on('close',()=>{clearTimeout(deadline);all.delete(ws);const n=(ips.get(ip)||1)-1;if(n)ips.set(ip,n);else ips.delete(ip);if(slot){const set=nodes.get(slot.route);set?.delete(slot);if(!set?.size)nodes.delete(slot.route);}if(peer&&peer.readyState!==WebSocket.CLOSED)peer.close(1000,'peer_closed');});
      ws.once('message',(data,binary)=>{
        if(binary||data.length>12000)return drop(ws);
        let m;try{m=JSON.parse(data.toString())}catch{return drop(ws)}
        if(!m||!routePattern.test(m.route)||!allowedNodes.has(m.route))return drop(ws);
        if(role==='node'){
          if(m.type!=='register'||!canonicalKey(m.key)||routeFor(m.key)!==m.route||!Array.isArray(m.phones)||m.phones.length>64||m.phones.some(k=>!canonicalKey(k)))return drop(ws);
          const phones=[...new Set(m.phones)].sort();
          if(!verified(m.key,m.signature,registerMessage(nonce,m.route,phones)))return drop(ws);
          let set=nodes.get(m.route);if(!set){set=new Set();nodes.set(m.route,set)}
          if(set.size>=slotsPerNode)return drop(ws,1013,'node_capacity');
          slot={route:m.route,ws,phones:new Set(phones),busy:false,attach(phone){slot.busy=true;peer=phone;ws.removeListener('message',idleGuard);}};set.add(slot);
          const idleGuard=()=>drop(ws);ws.on('message',idleGuard);clearTimeout(deadline);send(ws,{type:'registered'});
        }else{
          if(m.type!=='connect'||!canonicalKey(m.key)||!verified(m.key,m.signature,connectMessage(nonce,m.route,m.key)))return drop(ws);
          const candidates=[...(nodes.get(m.route)||[])];
          const available=candidates.find(s=>!s.busy&&s.ws.readyState===WebSocket.OPEN&&s.phones.has(m.key));
          if(!available)return drop(ws,1013,'node_unavailable');
          available.attach(ws);peer=available.ws;clearTimeout(deadline);
          forward(ws,peer);forward(peer,ws);send(peer,{type:'attached'});send(ws,{type:'attached'});
        }
      });
      send(ws,{type:'challenge',nonce});
    });
  }
  server.on('upgrade',upgrade);
  const timer=setInterval(()=>{for(const ws of all){if(!ws.alive){ws.terminate();continue}ws.alive=false;if(ws.readyState===WebSocket.OPEN)ws.ping();}},20000);timer.unref();
  return {stats:()=>({nodes:nodes.size,sockets:all.size,idle:[...nodes.values()].flatMap(s=>[...s]).filter(s=>!s.busy).length}),close(){closed=true;clearInterval(timer);server.off('upgrade',upgrade);for(const ws of all)ws.terminate();wss.close();}};
}
