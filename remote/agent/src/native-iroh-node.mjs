import { spawn } from 'node:child_process';
import { randomBytes, createPrivateKey, createPublicKey } from 'node:crypto';
import { accessSync, constants, readFileSync, writeFileSync, chmodSync, renameSync, rmSync } from 'node:fs';
import { createInterface } from 'node:readline';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
import { systemProxy } from './relay-node.mjs';
import { IrohNode } from './iroh-node.mjs';

const packagedBinary=fileURLToPath(new URL('../bin/italk-iroh-bridge',import.meta.url));
export function nativeIrohBinary(){for(const file of [packagedBinary+'-'+process.arch,packagedBinary]){try{accessSync(file,constants.X_OK);return file}catch{}}return null}
export function createIrohNode(options){const binary=nativeIrohBinary();return binary?new NativeIrohNode({...options,binary,autoPrepare:true}):new IrohNode(options)}
const freshDiagnostics=()=>({incoming:0,authenticated:0,rejected:0,handshakeFailed:0,lastIncomingAt:null,lastAuthenticatedAt:null});
function identity(file){let seed;try{seed=readFileSync(file)}catch(e){if(e.code!=='ENOENT')throw e;seed=randomBytes(32);writeFileSync(file,seed,{mode:0o600,flag:'wx'})}if(seed.length!==32)throw Error('invalid identity');chmodSync(file,0o600);const key=createPrivateKey({key:Buffer.concat([Buffer.from('302e020100300506032b657004220420','hex'),seed]),format:'der',type:'pkcs8'});return {seed:seed.toString('base64url'),id:createPublicKey(key).export({format:'der',type:'spki'}).subarray(-32).toString('base64url')}}
// The native helper has no listening control port. It receives the fixed local
// HTTPS port, endpoint seed, and authorized phone roster on an anonymous pipe.
// No phone-provided destinations or proxy configuration are accepted.
export class NativeIrohNode {
  constructor({stateDir,port,phones,enabled,publicNetwork=true,bindAddr,binary=packagedBinary,proxy=systemProxy,autoPrepare=false,log=()=>{}}){
    Object.assign(this,{file:path.join(stateDir,'iroh.key'),settings:path.join(stateDir,'iroh-connectivity.json'),port,phones,publicNetwork,bindAddr,binary,proxy,autoPrepare,log});
    this.wanted=false;this.preferenceKnown=false;try{this.wanted=JSON.parse(readFileSync(this.settings,'utf8')).enabled===true;this.preferenceKnown=true}catch(e){if(e.code!=='ENOENT')this.preferenceKnown=true}this.enabled=enabled??(()=>this.wanted);
    this.child=null;this.stopping=null;this.closed=false;this.timer=null;this.next=0;this.proxyAt=0;this.proxyURL=null;this.roster='';this.report=null;this.reportAt=0;this.nodeId=null;this.error=null;this.diagnostics=freshDiagnostics();
  }
  status(){const ready=!!this.report&&Date.now()-this.reportAt<8000;return {enabled:this.enabled(),ready,relayOnline:ready&&this.report.relayOnline===true,error:this.error,route:ready?this.report.route:this.enabled()&&this.publicNetwork&&this.nodeId?{id:this.nodeId,addresses:[],relayUrl:null,publicNetwork:true}:null,diagnostics:{...this.diagnostics},implementation:'rust',systemProxy:!!this.proxyURL};}
  start(){if(this.timer)return;this.timer=setInterval(()=>this.tick(),1000);this.timer.unref();this.tick();}
  setEnabled(value){if(typeof value!=='boolean')throw Error('invalid_enabled');const tmp=this.settings+'.tmp';try{writeFileSync(tmp,JSON.stringify({enabled:value}),{mode:0o600});renameSync(tmp,this.settings)}finally{rmSync(tmp,{force:true})}this.wanted=value;this.preferenceKnown=true;this.next=0;this.tick();return this.status();}
  prepareFirstPair(){if(this.autoPrepare&&!this.preferenceKnown&&this.phones().length===1){this.setEnabled(true);return true}return false}
  tick(){if(this.closed)return;const keys=[...new Set(this.phones())].sort();if(!this.enabled()||!keys.length){this.stop();return;}
    const now=Date.now();if(now>=this.proxyAt){this.proxyAt=now+10000;let next=null;try{if(this.publicNetwork)next=this.proxy('https://dns.iroh.link')||null}catch{}if(next!==this.proxyURL){this.proxyURL=next;this.stop();this.next=now;this.log('iroh_proxy_state',{enabled:!!next});}}
    const roster=JSON.stringify(keys);if(this.child){if(roster!==this.roster){this.roster=roster;this.write(this.child,{phones:keys});}if(this.reportAt&&now-this.reportAt>8000){this.error='transport_unavailable';this.stop();this.next=now+3000;}return;}
    if(!this.stopping&&now>=this.next)this.open(keys,roster);
  }
  write(child,value){if(!child.stdin.destroyed){try{child.stdin.write(JSON.stringify(value)+'\n')}catch{child.kill()}}}
  open(keys,roster){let child;try{const {seed,id}=identity(this.file);this.nodeId=id;const env={...process.env};for(const k of ['HTTP_PROXY','HTTPS_PROXY','ALL_PROXY','http_proxy','https_proxy','all_proxy'])delete env[k];child=spawn(this.binary,[],{env,stdio:['pipe','pipe','ignore']});this.child=child;this.roster=roster;this.reportAt=Date.now();this.error=null;const lines=createInterface({input:child.stdout});child.stdin.on('error',()=>{});child.on('error',()=>{if(this.child===child){this.error='transport_unavailable';this.stop();this.next=Date.now()+5000;}});child.on('exit',()=>{if(this.child===child){this.child=null;this.report=null;this.reportAt=0;this.error='transport_unavailable';this.next=Date.now()+5000;}});
    lines.on('line',line=>{if(this.child!==child||line.length>16384)return;try{const report=JSON.parse(line),r=report.route;if(r?.id!==id||!Array.isArray(r.addresses)||typeof report.relayOnline!=='boolean')return;const before=!!this.report?.relayOnline;this.report=report;this.reportAt=Date.now();this.diagnostics={...freshDiagnostics(),...report.diagnostics};if(before!==report.relayOnline)this.log('iroh_relay_state',{online:report.relayOnline,implementation:'rust'});}catch{}});
    this.write(child,{seed,port:this.port(),phones:keys,publicNetwork:this.publicNetwork,bindAddr:this.bindAddr??null,proxy:this.proxyURL});
  }catch{this.error='transport_unavailable';this.next=Date.now()+5000;child?.kill();}}
  stop(){const child=this.child;this.child=null;this.report=null;this.reportAt=0;if(child){this.stopping=child;child.once('exit',()=>{if(this.stopping===child)this.stopping=null});child.stdin.end();const timer=setTimeout(()=>{if(child.exitCode===null&&child.signalCode===null)child.kill('SIGKILL')},3000);timer.unref();child.once('exit',()=>clearTimeout(timer));}return child;}
  async close(){this.closed=true;clearInterval(this.timer);const child=this.stop()??this.stopping;if(child&&child.exitCode===null&&child.signalCode===null)await new Promise(r=>{child.once('exit',r);const t=setTimeout(r,3500);t.unref()});}
}
