import http from 'node:http';
import { attachRelay } from './broker.mjs';
const allowedNodes=new Set((process.env.RELAY_ALLOWED_NODES||'').split(',').map(s=>s.trim()).filter(Boolean));
const server=http.createServer((req,res)=>{if(req.method==='GET'&&req.url==='/health'){res.writeHead(200,{'content-type':'application/json','cache-control':'no-store'});res.end('{"status":"ok"}')}else{res.writeHead(404);res.end()}});
const relay=attachRelay(server,{allowedNodes});
// Loopback only; public access requires a trusted HTTPS/WSS reverse proxy.
server.listen(Number(process.env.RELAY_PORT||8796),'127.0.0.1',()=>console.log('iTalk Relay listening on loopback'));
for(const signal of ['SIGINT','SIGTERM'])process.on(signal,()=>{relay.close();server.close(()=>process.exit(0))});
