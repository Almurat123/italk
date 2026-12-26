import https from 'node:https';
import net from 'node:net';
import path from 'node:path';
import { mkdirSync, chmodSync, rmSync, readdirSync } from 'node:fs';
import { homedir } from 'node:os';
import { spawn } from 'node:child_process';
import { readdir } from 'node:fs/promises';
import { AgentError, openDb } from './db.mjs';
import { loadOrCreateIdentity, ensureTlsCertificate } from './identity.mjs';
import { Pairing } from './pairing.mjs';
import { RequestAuth } from './auth.mjs';
import { Tasks, TERMINAL } from './tasks.mjs';
import { PathPolicy } from './policy.mjs';
import { MacTools, TOOL_SPECS } from './tools.mjs';
import { ComputerUseHost, COMPUTER_INSPECT_SPEC, COMPUTER_SCREENSHOT_SPEC, COMPUTER_USE_SPEC } from './computer-use.mjs';
import { ComputerActivitySessions } from './computer-sessions.mjs';
import { PersonalNode } from './personal-node.mjs';
import { RelayNode } from './relay-node.mjs';
import { createIrohNode } from './native-iroh-node.mjs';
import { loadManagedRelay } from './managed-relay.mjs';
import { BrowserUseHost, BROWSER_USE_SPEC } from './browser-use.mjs';
import { NativeModelBridge } from './native-models.mjs';
import { ITalkAgentBackend, AGENT_TOOL_SPECS } from './agent/loop.mjs';
import { SharedProfile } from './shared-profile.mjs';
import { PairedContent } from './paired-content.mjs';
import { ToolSelection } from './tool-selection.mjs';
import { DirectToolBackend, DIRECT_ACTIONS, isGUICommand } from './agent/direct.mjs';
import { handleMCP } from './mcp.mjs';
import { createBackends, endpoints as listEndpoints, lanAddresses, computerName, tailscaleIPv4 } from './config.mjs';

export { AGENT_VERSION } from './version.mjs';
import { AGENT_VERSION } from './version.mjs';
import { controlSocketPath } from './control-client.mjs';
import { guiReadinessIssue } from './permission-coordinator.mjs';
const MAX_BODY = 2_000_000;
// The Mac UI uses the existing user-private control socket. Its own tasks
// have a distinct owner; they never impersonate or inherit a paired phone.
const DESKTOP_OWNER = 'local-desktop';
export const platformLabel = (platform = process.platform) => ({ darwin: 'macOS', linux: 'Linux', win32: 'Windows' })[platform] ?? 'Other';

class RateLimiter {
  constructor(limit, windowMs, now) { Object.assign(this, { limit, windowMs, now }); this.hits = new Map(); }
  allow(key) {
    const t = this.now(), list = (this.hits.get(key) ?? []).filter(x => x > t - this.windowMs);
    if(list.length>=this.limit)return false;
    list.push(t); this.hits.delete(key);this.hits.set(key,list);
    while(this.hits.size>2000)this.hits.delete(this.hits.keys().next().value);
    return true;
  }
}

/** Counts failures only: ten bad signatures a minute from one address earn a short pause; good traffic is never limited. */
class FailureLimiter {
  constructor(limit, windowMs, now) { Object.assign(this, { limit, windowMs, now }); this.fails = new Map(); }
  record(key) { const t = this.now(), list = (this.fails.get(key) ?? []).filter(x => x > t - this.windowMs); if(list.length<this.limit)list.push(t);this.fails.delete(key);this.fails.set(key,list);while(this.fails.size>2000)this.fails.delete(this.fails.keys().next().value); }
  allow(key) { const t = this.now(), list = (this.fails.get(key) ?? []).filter(x => x > t - this.windowMs); if (!list.length) this.fails.delete(key); return list.length < this.limit; }
}

const readBody = (req, limit = MAX_BODY) => new Promise((resolve, reject) => {
  const chunks = []; let size = 0;
  req.on('data', (c) => { size += c.length; if (size > limit) { reject(new AgentError('body_too_large', 413)); req.destroy(); } else chunks.push(c); });
  req.on('end', () => resolve(Buffer.concat(chunks)));
  req.on('error', reject);
});
const parseJson = (buf) => { if (!buf.length) return {}; try { return JSON.parse(buf.toString('utf8')); } catch { throw new AgentError('invalid_json', 400); } };
const send = (res, status, body, headers = {}) => { res.writeHead(status, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store', ...headers }); res.end(JSON.stringify(body)); };
const sendError = (res, error) => {
  if (!(error instanceof AgentError)) error = new AgentError('internal_error', 500);
  if (res.headersSent) return res.end();
  send(res, error.status, { error: { code: error.code, ...(error.detail ? { detail: error.detail } : {}) } });
};

export async function createAgent({ stateDir, config, fetcher, localFetcher, keychain, web, opener, sleep, now = () => Date.now(), log = () => {}, home = homedir(), autoApprovePairing = false, dnssd = false, irohFactory = createIrohNode }) {
  mkdirSync(stateDir, { recursive: true, mode: 0o700 });
  const identity = loadOrCreateIdentity(stateDir);
  const tls = ensureTlsCertificate(stateDir, { hostnames: [], addresses: lanAddresses() });
  const db = openDb(path.join(stateDir, 'agent.sqlite'));
  const policy = new PathPolicy({ roots: config.roots, home, extraDeny: [stateDir] });
  const backends = await createBackends(config, { db, home, fetcher, localFetcher, stateDir, keychain, web, opener, sleep, now, log });
  const allDeviceTools=[...TOOL_SPECS,...AGENT_TOOL_SPECS,COMPUTER_INSPECT_SPEC,COMPUTER_SCREENSHOT_SPEC,COMPUTER_USE_SPEC,BROWSER_USE_SPEC];
  const selection=new ToolSelection(stateDir,allDeviceTools.map(t=>t.name));
  const profile=new SharedProfile(stateDir,id=>!!db.prepare("SELECT 1 FROM phones WHERE id=? AND revoked_at IS NULL").get(id),selection);
  const pairedContent=new PairedContent(db,profile);
  const toolEnabled=name=>selection.enabled(name);
  const toolInventory=()=>allDeviceTools.map(t=>({name:t.name,description:t.description,enabled:toolEnabled(t.name),
    kind:AGENT_TOOL_SPECS.some(a=>a.name===t.name)?'agent':'mac'}));
  const native = new NativeModelBridge(() => { probeCache = { at: 0, value: null }; for (const id of ['native-local','native-byok']) backends.get(id)?.invalidate(); });
  // The desktop app owns its own macOS permission grant. Never fall back to
  // an unrelated terminal, background CLI, or another app's authorized host.
  const computerUse=new ComputerUseHost({
    stateDir, isPaired:id=>!!db.prepare("SELECT 1 FROM phones WHERE id=? AND revoked_at IS NULL").get(id),
    ...(process.platform==='darwin'?{
      permissionOwner:'com.italk.desktop',
      capture:signal=>native.computerRequest('screenshot',undefined,signal),
      interact:(app,args,owner,signal,operation='gui',options)=>native.computerRequest(operation,app,signal,args,owner,options),
      exec:(_file,args,options)=>native.computerRequest(args[0]==='permissions'?'permissions':'inspect',
        args[0]==='inspect-ui'?args[args.indexOf('--app-target')+1]:undefined,options?.signal)
    }:{})
  });
  computerUse.log=log;
  const browserUse=new BrowserUseHost();
  const computerSessions=new ComputerActivitySessions({target:owner=>computerUse.target(owner),enabled:()=>toolEnabled('computer_use'),publish:ids=>native.setComputerSessions(ids),now});
  // One approval preference for the current locally authorized sharing
  // relationship. Neither model arguments nor ordinary profile sync can
  // change it. New sharing/revocation defaults to ask. A restart restores
  // only a deliberately remembered choice on the same persistent share;
  // runtime generation remains fresh so old task grants cannot be reused.
  let approvalMode={generation:null,revision:0,fullPermissions:false};
  function approvalModeStatus(owner){
    const target=computerUse.target(DESKTOP_OWNER);
    const generation=target?.epoch??null;
    if(approvalMode.generation!==generation)approvalMode={generation,revision:0,fullPermissions:target?.persistent===true&&target.rememberFullPermissions===true,
      ...(target?.personalAccess===true&&target.rememberFullPermissions===true?{personalAccess:true}:{})};
    const available=!!target&&(owner===DESKTOP_OWNER||(target.persistent===true&&target.owners.includes(owner)&&computerUse.target(owner)===target));
    return available?{...approvalMode,available:true}:{generation:null,revision:0,fullPermissions:false,available:false};
  }
  function setApprovalMode(owner,body){
    if(typeof body?.fullPermissions!=='boolean'||typeof body.generation!=='string'||!Number.isSafeInteger(body.revision)||body.revision<0||(body.remember!==undefined&&typeof body.remember!=='boolean'))throw new AgentError('invalid_arguments',400);
    const current=approvalModeStatus(owner);
    if(!current.available)throw new AgentError('computer_share_required',403);
    if(body.generation!==current.generation||body.revision!==current.revision)throw new AgentError('approval_mode_changed',409);
    const target=computerUse.target(DESKTOP_OWNER);
    if(body.personalAccess!==undefined&&typeof body.personalAccess!=='boolean')throw new AgentError('invalid_arguments',400);
    const personal=body.fullPermissions&&body.remember===true&&body.personalAccess===true&&target?.app==='*'&&target.persistent===true&&target.owners.length===1;
    const personalChanged=personal!==(current.personalAccess===true);
    const rememberChanged=target?.persistent===true&&(body.remember!==undefined||!body.fullPermissions)&&Boolean(target.rememberFullPermissions)!==(body.fullPermissions&&body.remember===true);
    if(rememberChanged||personalChanged)computerUse.rememberApprovalMode(target,body.fullPermissions&&body.remember===true,personal);
    if(current.fullPermissions!==body.fullPermissions||rememberChanged||personalChanged){
      approvalMode={generation:current.generation,revision:current.revision+1,fullPermissions:body.fullPermissions,...(personal?{personalAccess:true}:{})};
      if(body.fullPermissions)tasks.refreshPendingReadMode(owner,current.generation,approvalModeGrant(owner));
    }
    return approvalModeStatus(owner);
  }
  const approvalModeGrant=owner=>{const s=approvalModeStatus(owner);return s.fullPermissions?s.generation+':'+s.revision:null;};
  // Temporary shares are deliberately ownerless: the Mac's authenticated
  // local owner is the only authority that can select their approval mode.
  // A paired phone may still use the exact shared app, so its direct tasks
  // must carry the Mac owner's current grant rather than silently clamping
  // every request to ask mode because the phone status endpoint is unavailable.
  const approvalModeOwner=(owner,target)=>target?.persistent===false?DESKTOP_OWNER:owner;
  const fullPermissionEnabled=(owner,grant)=>{
    if(typeof grant!=='string')return false;
    const target=computerUse.target(owner);
    if(!target||computerUse.target(DESKTOP_OWNER)!==target)return false;
    return grant===approvalModeGrant(approvalModeOwner(owner,target));
  };
  const personalAccessEnabled=(owner,grant)=>{
    if(owner===DESKTOP_OWNER||!fullPermissionEnabled(owner,grant))return false;
    const target=computerUse.target(owner);
    return target?.persistent===true&&target.app==='*'&&target.owners.length===1&&target.owners[0]===owner&&approvalModeStatus(owner).personalAccess===true;
  };
  // The user's authenticated mode selection on the Mac is authoritative for
  // native GUI actions. IT1225-EXEC (AgentRuntime/Runner.swift). Bind eligible
  // command reads to the explicit personal pairing, never a request flag.
  // The backend checks the host plan and live grant again before dispatch.
  const directModeOptions=(owner,name,legacyFlag)=>{
    const target=name==='computer_use'?computerUse.target(owner):null;
    const modeOwner=approvalModeOwner(owner,target);
    const modeState=name==='computer_use'?approvalModeStatus(modeOwner):null;
    return {
      approvalModeGrant:name==='computer_use'?approvalModeGrant(modeOwner):
        ['computer_screenshot','run_command'].includes(name)&&personalAccessEnabled(owner,approvalModeGrant(owner))?approvalModeGrant(owner):
        (['browser_use','computer_inspect'].includes(name)&&legacyFlag===true?approvalModeGrant(owner):null),
      approvalModeGeneration:name==='computer_use'?modeState.generation:null
    };
  };
  async function computerStatus(owner){
    const cu=await computerUse.status(owner);
    const reason=!toolEnabled('computer_use')?'tool_disabled':!computerUse.supportsGUI?'computer_unavailable':
      guiReadinessIssue(cu)??(!cu.sharedApplication?'computer_share_required':null);
    return {...cu,ready:cu.enabled&&reason===null,reason};
  }
  backends.set('direct', new DirectToolBackend({ db, web, opener, computerUse,browserUse,toolEnabled,fullPermissionEnabled,personalAccessEnabled }));
  const italk = backends.get('italk');
  if (process.platform === 'darwin') for (const [id,name,kind] of [['native-local','Mac 本地模型','local'],['native-byok','Mac API Key 模型','byok']]) {
    const backend = new ITalkAgentBackend({access:native.access(id),client:native.client(id),sessions:backends.sessions,home,stateDir,web,opener,maxSteps:config.maxSteps,retentionMs:config.retentionDays*86_400_000,localOnly:id==='native-local',now,log});
    Object.assign(backend,{id,name,kind,resumable:false});
    backends.set(id,backend);
  }
  for(const backend of backends.values())if(backend instanceof ITalkAgentBackend){backend.toolEnabled=toolEnabled;backend.skillEnabled=name=>profile.enabled('skill.'+name,true);}
  const notifyHooks = [];
  const tasks = new Tasks({ db, backends, policy, home, maxMode: config.maxPermissionMode, maxConcurrent: config.maxConcurrentTasks, retentionMs: config.retentionDays * 86_400_000,
    approvalTimeoutMs: config.approvalTimeoutMinutes * 60_000, now, log, notify: (e) => notifyHooks.forEach(h => { try { h(e); } catch {} }) });
  // While a task runs (or waits for the person's answer) the Mac must not fall asleep, or the phone could not reach it.
  let awake = null;
  tasks.on('busy', (count) => {
    if (count > 0 && !awake) {
      const child = spawn('/usr/bin/caffeinate', ['-i', '-w', String(process.pid)], { stdio: 'ignore' });
      child.unref();                                   // never keeps this process alive; `-w` ends it when this process ends
      child.on('error', () => { if (awake === child) awake = null; }); child.on('exit', () => { if (awake === child) awake = null; });
      awake = child;
    } else if (count === 0 && awake) { awake.kill(); awake = null; }
  });
  const personalNode=new PersonalNode(stateDir);
  const relayNode=new RelayNode({stateDir,identity,port:()=>port,managed:loadManagedRelay(),phones:()=>db.prepare("SELECT public_key FROM phones WHERE revoked_at IS NULL ORDER BY public_key").all().map(p=>p.public_key)});
  const irohNode=irohFactory({stateDir,port:()=>port,log,phones:()=>db.prepare("SELECT public_key FROM phones WHERE revoked_at IS NULL ORDER BY public_key").all().map(p=>p.public_key)});
  let topologyCache=null,topologyAt=-Infinity;
  function connectionInfo(force=false){
    if(force||!topologyCache||now()-topologyAt>=10_000){
      const tailnet=tailscaleIPv4();
      topologyCache={endpoints:listEndpoints({port,publicUrls:config.publicUrls,tailnetAddress:tailnet}),privateNetwork:!!tailnet};
      topologyAt=now();
    }
    return {...topologyCache,personalNode:personalNode.status(),nativeAttached:!!native.socket,relay:relayNode.status(),iroh:irohNode.status()};
  }
  const auth = new RequestAuth({ db, now });
  let pairSession = null;
  const pairing = new Pairing({ db, identity, tls, endpoints: [], name: config.name ?? computerName(), now,
    approve: async (phone) => (autoApprovePairing ? true : pairSession ? pairSession.confirm(phone) : false) });
  const unsignedLimit = new RateLimiter(30, 60_000, now);
  const authFailures = new FailureLimiter(10, 60_000, now);
  const nativeStreams = new Map(); // phone id → abort controller
  const streams = new Map();       // phoneId → open SSE count
  let port = config.port, probeCache = { at: 0, value: null };

  const probeBackends = async () => {
    if (probeCache.value && now() - probeCache.at < 10_000) return probeCache.value;
    const out = await Promise.all([...backends.values()].filter(b => b.id !== 'direct').map(async b => {
      let timer;
      const timeout = new Promise(resolve => { timer = setTimeout(() => resolve({ available: false, detail: 'probe_timeout' }), 4000); });
      const p = await Promise.race([b.probe().catch(() => ({ available: false, detail: 'probe failed' })), timeout]);
      clearTimeout(timer);
      return { id: b.id, name: b.name, kind: b.kind, available: Boolean(p.available), detail: p.detail ?? null, models: p.models ?? [], modelInfo: p.modelInfo ?? [], defaultModel: p.defaultModel ?? null, subscription: p.subscription ?? null, ...(b.capabilities?.() ?? {}) };
    }));
    probeCache = { at: now(), value: out };
    return out;
  };

  const status = async (phone) => ({
    directApprovalProtocol: 1,
    visionModels: native.visionModels,
    connection: connectionInfo(),
    agent: { id: identity.deviceId, name: config.name ?? computerName(), version: AGENT_VERSION, platform: platformLabel(), fingerprint: identity.fingerprint },
    backends: await probeBackends(),
    limits: { maxPermissionMode: config.maxPermissionMode, maxConcurrentTasks: config.maxConcurrentTasks, approvalTimeoutMinutes: config.approvalTimeoutMinutes, retentionDays: config.retentionDays },
    roots: policy.roots, home: policy.home, phone: { id: phone.phoneId, name: phone.phoneName }, time: now(),
  });

  function streamTask(req, res, phoneId, taskId, after) {
    const snapshot = tasks.get(phoneId, taskId);
    if ((streams.get(phoneId) ?? 0) >= 8) throw new AgentError('too_many_streams', 429);
    streams.set(phoneId, (streams.get(phoneId) ?? 0) + 1);
    res.writeHead(200, { 'content-type': 'text/event-stream; charset=utf-8', 'cache-control': 'no-store', connection: 'keep-alive', 'x-accel-buffering': 'no' });
    res.write(': ok\n\n');
    let last = after, live = false, closed = false, heartbeat = null, unsubscribe = () => {};
    const buffer = [];
    const finish = () => { if (closed) return; closed = true; clearInterval(heartbeat); unsubscribe(); streams.set(phoneId, Math.max(0, (streams.get(phoneId) ?? 1) - 1)); res.end(); };
    const emit = (e) => { if (e.seq <= last) return false; last = e.seq; res.write(`id: ${e.seq}\nevent: ${e.type}\ndata: ${JSON.stringify(e.data)}\n\n`); return TERMINAL.has(e.type); };
    res.on('close', finish);
    unsubscribe = tasks.subscribe(taskId, (e) => { if (closed) return; if (!live) buffer.push(e); else if (emit(e)) finish(); });
    for (;;) {
      const batch = tasks.events(phoneId, taskId, last, 500);
      for (const e of batch) if (emit(e)) return finish();
      if (batch.length < 500) break;
    }
    live = true;
    for (const e of buffer) if (emit(e)) return finish();
    if (TERMINAL.has(tasks.get(phoneId, taskId).state) && snapshot.lastSeq <= last) return finish();
    heartbeat = setInterval(() => { try { res.write(': keep-alive\n\n'); } catch {} }, 15_000);
  }

  async function handle(req, res) {
    const started = now();
    const url = new URL(req.url, 'https://agent.local');
    const route = `${req.method} ${url.pathname}`;
    let phoneTag = '-';
    try {
      if (route === 'GET /v1/hello') {
        if (!unsignedLimit.allow(req.socket.remoteAddress)) throw new AgentError('too_many_requests', 429);
        return send(res, 200, { agent: { id: identity.deviceId, name: config.name ?? computerName(), version: AGENT_VERSION }, time: now() });
      }
      if (route === 'POST /v1/pair') {
        if (!unsignedLimit.allow(req.socket.remoteAddress)) throw new AgentError('too_many_requests', 429);
        const firstPair=!db.prepare('SELECT 1 FROM phones LIMIT 1').get();
        const result=await pairing.complete(parseJson(await readBody(req,8192)));
        if(firstPair){try{irohNode.prepareFirstPair?.()}catch{log('iroh_prepare_failed',{})}}
        return send(res,200,result);
      }
      const contentRoute=/^\/v1\/paired-content\/(skills|history)\/(status|request|list|get|put)$/.exec(url.pathname);
      if(contentRoute && !db.prepare('SELECT 1 FROM phones WHERE id=? AND revoked_at IS NULL').get(String(req.headers['x-italk-key']??'')))throw new AgentError('unauthorized',401);
      if (!authFailures.allow(`fail:${req.socket.remoteAddress}`)) throw new AgentError('too_many_requests', 429);
      let phone,body;
      try {
        // Reject unauthenticated, revoked and stale callers before buffering a body.
        auth.preflight(req);
        body=await readBody(req,contentRoute?.[2]==='put' ? 16_100_000 : MAX_BODY);
        phone=auth.verify(req,body);
      } catch(error) { if(error instanceof AgentError&&[401,403].includes(error.status))authFailures.record(`fail:${req.socket.remoteAddress}`); throw error; }
      phoneTag = phone.phoneId.slice(0, 6);
      const m = (re) => url.pathname.match(re);
      let match;
      if(contentRoute && req.method==='POST')return send(res,200,pairedContent.dispatch(phone.phoneId,contentRoute[1],contentRoute[2],parseJson(body)));
      if (route === 'GET /v1/shared-profile') return send(res,200,profile.status(phone.phoneId));
      if (route === 'POST /v1/shared-profile/intent') {
        const b=parseJson(body);
        if(typeof b?.wanted!=='boolean'||typeof b?.historyWanted!=='boolean'||(b.activate!==undefined&&typeof b.activate!=='boolean'))throw new AgentError('invalid_arguments',400);
        const generation=profile.state.generation;
        const state=profile.setPhoneIntent(phone.phoneId,b.wanted,b.activate===true);
        if(generation!==profile.state.generation)pairedContent.prune();
        if(state.enabled&&state.allAllowed){
          pairedContent.request(phone.phoneId,'skills',b.wanted);
          pairedContent.request(phone.phoneId,'history',b.wanted&&b.historyWanted);
        }
        return send(res,200,state);
      }
      if (route === 'POST /v1/shared-profile') return send(res,200,profile.exchange(phone.phoneId,parseJson(body)));
      if (route === 'GET /v1/computer-approval-mode') return send(res,200,approvalModeStatus(phone.phoneId));
      if (route === 'POST /v1/computer-approval-mode') return send(res,200,setApprovalMode(phone.phoneId,parseJson(body)));
      if (route === 'POST /v1/computer-use/session') return send(res,200,computerSessions.update(phone.phoneId,parseJson(body)));
      if (route === 'GET /v1/status') return send(res, 200, await status(phone));
      // Signed, paired-device image inference. Never accept a remote file path,
      // arbitrary provider, screenshot task substitution or cloud fallback.
      if (route === 'POST /v1/models/image-vision') {
        const b=parseJson(body);
        if(!b||typeof b!=='object'||Array.isArray(b)||Object.keys(b).some(k=>!['model','image','question','realtime'].includes(k))||typeof b.model!=='string'||typeof b.image!=='string'||b.image.length>1_666_668||typeof b.question!=='string'||!b.question.trim()||b.question.length>4000||typeof b.realtime!=='boolean')throw new AgentError('invalid_arguments',400);
        if(!native.visionModels.some(m=>m.id===b.model))throw new AgentError('desktop_vision_unavailable',409);
        const bytes=Buffer.from(b.image,'base64');
        if(bytes.length<4||bytes.length>1_250_000||bytes[0]!==255||bytes[1]!==216||bytes.at(-2)!==255||bytes.at(-1)!==217||bytes.toString('base64')!==b.image)throw new AgentError('invalid_arguments',400);
        if(native.pending.size||native.computerPending.size>=8)throw new AgentError('native_busy',409);
        const controller=new AbortController();res.on('close',()=>controller.abort());
        try{
          const response=await native.computerRequest('image_vision',undefined,controller.signal,b);
          const result=JSON.parse(response.stdout);
          if(result?.status!=='ok'||result.modelId!==b.model||result.executionDevice!=='mac'||typeof result.answer!=='string'||!result.answer.trim())throw new Error('invalid_vision_result');
          return send(res,200,{status:'ok',modelId:result.modelId,executionDevice:'mac',answer:result.answer.slice(0,24000)});
        }catch(error){if(controller.signal.aborted)return;throw new AgentError('desktop_vision_unavailable',409);}
      }
      // A phone's ordinary conversation may use a Mac model as an inference
      // provider. The phone keeps its own runner and tool approvals; this
      // signed endpoint performs inference only, never executes tools.
      if (route === 'POST /v1/models/stream') {
        const b = parseJson(body);
        if (!['native-local','native-byok'].includes(b.backend) || !native.models.some(m=>m.backend===b.backend&&m.id===b.model)) throw new AgentError('native_unavailable',409);
        if (!Array.isArray(b.messages) || !b.messages.length || b.messages.length>400 || b.messages.some(m=>!m||!['system','user','assistant','tool'].includes(m.role)||typeof m.text!=='string'||m.images||m.attachmentIds)) throw new AgentError('invalid_arguments',400);
        if (!Array.isArray(b.nativeTools) || b.nativeTools.length>500 || !Number.isSafeInteger(b.maxTokens) || b.maxTokens<1 || b.maxTokens>393216 || !['none','minimal','low','medium','high','xhigh','max'].includes(b.reasoningEffort)) throw new AgentError('invalid_arguments',400);
        if (nativeStreams.has(phone.phoneId) || native.pending.size) throw new AgentError('native_busy',409);
        const abort = new AbortController(); nativeStreams.set(phone.phoneId,abort);
        res.writeHead(200,{'content-type':'text/event-stream','cache-control':'no-store','x-accel-buffering':'no'});
        res.write(': ok\n\n');
        const heartbeat=setInterval(()=>{if(!res.destroyed)res.write(': keep-alive\n\n');},5000);
        const emit=(type,data)=>{if(!res.destroyed)res.write('event: '+type+'\ndata: '+JSON.stringify(data)+'\n\n');};
        res.on('close',()=>abort.abort());
        try {
          const step=await native.client(b.backend).step({model:b.model,messages:b.messages,tools:[],nativeTools:b.nativeTools,maxTokens:b.maxTokens,temperature:b.temperature,reasoningEffort:b.reasoningEffort,signal:abort.signal,onText:text=>emit('text',{text}),onReasoning:text=>emit('reasoning',{text})});
          for(const call of step.toolCalls)emit('tool',call);
          if(step.usage)emit('usage',step.usage);
          emit('completed',{finish:step.finish});
        } catch(error) {
          if(!abort.signal.aborted)emit('failed',{code:error?.code??'native_model_error',message:'电脑模型执行失败，请在 Mac 检查模型或服务商连接。'});
        } finally {clearInterval(heartbeat);nativeStreams.delete(phone.phoneId);res.end();}
        return;
      }
      if (route === 'POST /v1/mcp') return await handleMCP(req, res, parseJson(body), { phone, tasks, policy, home, computerUse,browserUse, version: AGENT_VERSION,toolEnabled });
      // Direct, signed device tools. No model is needed and no existing approval
      // policy is bypassed. Mutating tools remain on the task/approval path.
      if (route === 'GET /v1/tools') {
        const cu=await computerStatus(phone.phoneId);
        const guiReady=cu.ready;
        const reason=cu.reason;
        return send(res, 200, { computerUse:cu, tools: [...TOOL_SPECS,...(computerUse.target(phone.phoneId)?.app&&computerUse.target(phone.phoneId).app!=='*'?[COMPUTER_INSPECT_SPEC]:[]),...(computerUse.supportsGUI?[COMPUTER_USE_SPEC]:[]),...(computerUse.supportsScreenshot?[COMPUTER_SCREENSHOT_SPEC]:[]),...(browserUse.available?[BROWSER_USE_SPEC]:[])].filter(t => toolEnabled(t.name) && (['list_directory', 'read_file'].includes(t.name) || DIRECT_ACTIONS.has(t.name))).map(t => ({ name: t.name, description: t.description, inputSchema: t.parameters, requiresTask: DIRECT_ACTIONS.has(t.name),...(t.name==='computer_use'?{ready:guiReady,reason:guiReady?null:reason}:{ready:true}) })) });
      }
      if (route === 'POST /v1/tools/tasks') {
        const b = parseJson(body);
        if (!DIRECT_ACTIONS.has(b.name) || !b.arguments || typeof b.arguments !== 'object' || Array.isArray(b.arguments)) throw new AgentError('invalid_arguments', 400);
        if(!toolEnabled(b.name))throw new AgentError('tool_disabled',403);
        const existing=db.prepare('SELECT 1 FROM tasks WHERE phone_id=? AND idem_key=?').get(phone.phoneId,req.headers['idempotency-key']??'');
        if(!existing&&b.name==='run_command'&&isGUICommand(b.arguments.command))throw new AgentError('use_native_computer_tools',403,'Use computer_use or browser_use for GUI operations.');
        if(!existing&&b.name==='computer_use'){
          // IT-1222-CU-PROBE (permission-coordinator.mjs). Validate scope here.
          // The durable task owns the native wait and the final pre-dispatch check.
          try{
            computerUse.planGUI(b.arguments,phone.phoneId);
          }catch(error){
            if(error instanceof AgentError){
              const {action,app}=b.arguments;
              // Do not log arbitrary model-provided names, UI text or values.
              log('computer_preflight_rejected',{action:COMPUTER_USE_SPEC.parameters.properties.action.enum.includes(action)?action:'unknown',target:app===undefined?'omitted':app==='*'?'wildcard':typeof app==='string'&&/^[A-Za-z0-9][A-Za-z0-9.-]{2,160}$/.test(app)?'identifier':'name_or_invalid',code:error.code,status:error.status});
            }
            throw error;
          }
        }
        if(!existing&&b.name==='computer_screenshot')computerUse.planScreenshot(b.arguments);
        if(b.fullPermissions!==undefined&&typeof b.fullPermissions!=='boolean')throw new AgentError('invalid_arguments',400,'approval mode');
        const out = tasks.create(phone.phoneId, req.headers['idempotency-key'], { backend: 'direct', prompt: JSON.stringify({ name: b.name, arguments: b.arguments }), cwd: b.cwd || policy.roots[0] || home, permissionMode: 'ask', title: 'Direct: ' + b.name },directModeOptions(phone.phoneId,b.name,b.fullPermissions));
        return send(res, out.created ? 201 : 200, { task: out.task });
      }
      if (route === 'GET /v1/tools/tasks') {
        const key = url.searchParams.get('key');
        const row = db.prepare("SELECT * FROM tasks WHERE phone_id=? AND idem_key=? AND backend='direct'").get(phone.phoneId, key ?? '');
        if (!row) throw new AgentError('task_not_found', 404);
        return send(res, 200, { task: tasks.snapshot(row) });
      }
      if (route === 'POST /v1/tools/call') {
        const b = parseJson(body);
        if (!['list_directory', 'read_file'].includes(b.name) || !b.arguments || typeof b.arguments !== 'object' || typeof b.arguments.path !== 'string') throw new AgentError('invalid_arguments', 400);
        if(!toolEnabled(b.name))throw new AgentError('tool_disabled',403);
        const cwd = policy.check(b.cwd || policy.roots[0] || home);
        if (cwd.verdict !== 'root') throw new AgentError('cwd_not_allowed', 403);
        const tools = new MacTools({ policy, mode: 'readOnly', cwd: cwd.path,toolEnabled });
        try {
          const plan = tools.plan(b.name, b.arguments);
          if (plan.access !== 'auto' || plan.risk !== 'read') throw new AgentError('tool_not_allowed', 403, plan.reason);
          const result = await tools.run(b.name, { ...b.arguments, path: plan.detail.path }, { plan });
          return send(res, 200, { ok: result.ok === true, output: result.output, preview: result.preview });
        } catch (error) {
          if (error instanceof AgentError) throw error;
          throw new AgentError('tool_failed', 400, String(error?.message ?? error).slice(0, 300));
        }
      }
      // ---- model access: the iPhone hands over a credential for iTalk's gateway; there is no other way to give this computer a model ----
      if (route === 'GET /v1/cloud') return send(res, 200, { cloud: backends.access.describe() });
      if (route === 'PUT /v1/cloud') {
        const b = parseJson(body);
        try { backends.access.save({ gateway: b.gateway, token: b.token, expiresAt: b.expiresAt, accountHint: b.accountHint, sessionName: b.sessionName }); }
        catch (error) { throw new AgentError(error?.code ?? 'invalid_arguments', 400, String(error?.message ?? error).slice(0, 160)); }
        italk.invalidate(); probeCache = { at: 0, value: null };
        return send(res, 200, { cloud: backends.access.describe(), verification: await italk.verify({ force: true }) });
      }
      if (route === 'POST /v1/cloud/verify') { italk.invalidate(); probeCache = { at: 0, value: null }; return send(res, 200, { cloud: backends.access.describe(), verification: await italk.verify({ force: true }) }); }
      if (route === 'DELETE /v1/cloud') { const { revoked } = await backends.access.revoke(); italk.invalidate(); probeCache = { at: 0, value: null }; return send(res, 200, { cloud: backends.access.describe(), revoked }); }
      // ---- what this computer can do for the phone: tools, skills, the project's own instructions ----
      if (route === 'GET /v1/capabilities') {
        let cwd = url.searchParams.get('cwd') || null;
        if (cwd) { const c = policy.check(cwd); if (c.verdict !== 'root') throw new AgentError('cwd_not_allowed', 403); cwd = c.path; }
        const info=italk.describe({cwd,policy}),cu=await computerStatus(phone.phoneId);
        if(computerUse.supportsScreenshot && toolEnabled('computer_screenshot'))info.tools.push({name:'computer_screenshot',summary:'Native Mac screenshot under explicit paired display access or one-time approval delivered to the requesting phone',risk:'sensitive',kind:'mac'});
        if(cu.enabled && cu.sharedApplication!=='*' && toolEnabled('computer_inspect')){
          info.tools.push({name:'computer_inspect',summary:'Inspect the locally shared application after approval',risk:'sensitive',kind:'mac'});
          info.skills.push({name:'computer_use',description:'Observe and interact with accessible controls of the shared Mac application after approval.',source:'bundled',category:'desktop'});
        }
        if(cu.ready)info.tools.push({name:'computer_use',summary:'Control shared apps and windows with native elements, window capture, OCR, coordinate mouse input and keyboard shortcuts after approval',risk:'sensitive',kind:'mac'});
        if(browserUse.available&&toolEnabled('browser_use'))info.tools.push({name:'browser_use',summary:'Control an isolated local Chrome session using rendered DOM controls',risk:'sensitive',kind:'mac'});
        return send(res, 200, { capabilities: { ...info, computerUse:cu, agent: { version: AGENT_VERSION }, cloud: backends.access.describe() } });
      }
      if ((match = m(/^\/v1\/questions\/([0-9a-f-]{36})$/)) && req.method === 'POST') return send(res, 200, tasks.answerQuestion(phone.phoneId, match[1], parseJson(body).answer));
      if (route === 'POST /v1/tasks') {
        const out = tasks.create(phone.phoneId, req.headers['idempotency-key'], parseJson(body));
        return send(res, out.created ? 201 : 200, { task: out.task, ...(out.modeClamped ? { modeClamped: true } : {}) });
      }
      if (route === 'GET /v1/tasks') return send(res, 200, { tasks: tasks.list(phone.phoneId, { limit: Number(url.searchParams.get('limit') ?? 30) }) });
      if ((match = m(/^\/v1\/tasks\/([0-9a-f-]{36})\/screenshot$/)) && req.method === 'GET') {
        const bytes=tasks.screenshot(phone.phoneId,match[1]);
        res.writeHead(200,{'content-type':'image/jpeg','content-length':bytes.length,'cache-control':'no-store'});return res.end(bytes);
      }
      // Reuse only this paired phone's previously approved, completed screenshot.
      // The phone cannot name an arbitrary file, supply a path, or invoke a GUI action here.
      if ((match = m(/^\/v1\/tasks\/([0-9a-f-]{36})\/screen-vision$/)) && req.method === 'POST') {
        const b=parseJson(body);
        if(!b || typeof b!=='object' || Array.isArray(b) || Object.keys(b).some(k=>k!=='target') || (b.target!==undefined && (typeof b.target!=='string'||b.target.length>240)))throw new AgentError('invalid_arguments',400);
        const bytes=tasks.screenshot(phone.phoneId,match[1]);
        if(!bytes.length || bytes.length>1_250_000)throw new AgentError('invalid_arguments',400);
        const controller=new AbortController();
        res.on('close',()=>controller.abort());
        try {
          const reply=await native.computerRequest('screen_vision',undefined,controller.signal,{image:bytes.toString('base64'),target:b.target??''});
          const result=JSON.parse(reply.stdout);
          if(!result || typeof result!=='object' || typeof result.status!=='string')throw new Error('invalid_vision_result');
          return send(res,200,result);
        } catch(error) {
          if(controller.signal.aborted)return;
          throw new AgentError('desktop_vision_unavailable',409);
        }
      }
      if ((match = m(/^\/v1\/tasks\/([0-9a-f-]{36})$/))) {
        if (req.method === 'GET') return send(res, 200, { task: tasks.get(phone.phoneId, match[1]) });
        if (req.method === 'DELETE') { tasks.delete(phone.phoneId, match[1]); res.writeHead(204); return res.end(); }
      }
      if ((match = m(/^\/v1\/tasks\/([0-9a-f-]{36})\/(events|stream|cancel)$/))) {
        const after = Math.max(0, Number(url.searchParams.get('after') ?? req.headers['last-event-id'] ?? 0) || 0);
        if (match[2] === 'events' && req.method === 'GET') return send(res, 200, { events: tasks.events(phone.phoneId, match[1], after, Math.min(Number(url.searchParams.get('limit') ?? 500), 1000)), task: tasks.get(phone.phoneId, match[1]) });
        if (match[2] === 'stream' && req.method === 'GET') return streamTask(req, res, phone.phoneId, match[1], after);
        if (match[2] === 'cancel' && req.method === 'POST') return send(res, 200, { task: tasks.cancel(phone.phoneId, match[1]) });
      }
      if (route === 'GET /v1/approvals') return send(res, 200, { approvals: tasks.pending(phone.phoneId) });
      if ((match = m(/^\/v1\/approvals\/([0-9a-f-]{36})$/)) && req.method === 'POST') {
        const b = parseJson(body);
        return send(res, 200, tasks.resolveApproval(match[1], { decision: b.decision, scope: b.scope, by: phone.phoneId }, { phoneId: phone.phoneId }));
      }
      if (route === 'GET /v1/audit') return send(res, 200, { entries: tasks.recentAudit(phone.phoneId, Number(url.searchParams.get('limit') ?? 100)) });
      if (route === 'GET /v1/folders') {
        // Without a path (or with `~`) the picker starts at the home folder, or at the first allowed folder when the owner restricted the agent to other roots.
        const asked = url.searchParams.get('path');
        let c = policy.check(asked || '~', { cwd: policy.home });
        if (c.verdict !== 'root' && (!asked || asked === '~') && policy.roots.length) c = policy.check(policy.roots[0], { cwd: policy.home });
        if (c.verdict !== 'root') throw new AgentError('path_not_allowed', 403);
        const entries = await readdir(c.path, { withFileTypes: true }).catch(() => { throw new AgentError('not_found', 404); });
        const folders = entries.filter(e => e.isDirectory() && !e.name.startsWith('.') && policy.check(path.join(c.path, e.name)).verdict === 'root').map(e => e.name).sort((a, b) => a.localeCompare(b)).slice(0, 300);
        return send(res, 200, { path: c.path, parent: c.path === policy.home || policy.roots.includes(c.path) ? null : path.dirname(c.path), folders });
      }
      if (route === 'GET /v1/device') { const d = db.prepare('SELECT id,name,paired_at AS pairedAt,last_seen AS lastSeen FROM phones WHERE id=?').get(phone.phoneId); return send(res, 200, { device: d }); }
      if (route === 'DELETE /v1/device') { await revokePhone(phone.phoneId); res.writeHead(204); return res.end(); }
      throw new AgentError('not_found', 404);
    } catch (error) {
      if (!(error instanceof AgentError)) log('unhandled', { route, message: String(error?.message ?? error) });
      sendError(res, error);
    } finally {
      if (!res.writableEnded || res.statusCode >= 400) log('request', { route, status: res.statusCode, ms: now() - started, phone: phoneTag });
    }
  }

  async function revokePhone(phoneId) {
    db.prepare('UPDATE phones SET revoked_at=? WHERE id=?').run(now(), phoneId);
    profile.revoke(phoneId); pairedContent.prune(); computerUse.revokeOwner(phoneId);
    computerSessions.prune();
    nativeStreams.get(phoneId)?.abort();
    for (const t of db.prepare("SELECT * FROM tasks WHERE phone_id=? AND state IN ('queued','running')").all(phoneId)) tasks.cancelRow(t);
    await browserUse.closeOwner(phoneId);
    if (!db.prepare('SELECT 1 FROM phones WHERE revoked_at IS NULL LIMIT 1').get()) {
      const revocation = backends.access.revoke();
      italk.invalidate(); probeCache = { at: 0, value: null };
      await revocation;
    }
  }

  // ---------- local control (CLI ↔ service) ----------
  const controlPath = controlSocketPath(stateDir);
  let controlServer = null;
  const startControl = () => new Promise((resolve, reject) => {
    rmSync(controlPath, { force: true });
    controlServer = net.createServer((sock) => {
      sock.setEncoding('utf8');
      let buffer = '';
      const reply = (obj) => { if (!sock.destroyed) sock.write(JSON.stringify(obj) + '\n'); };
      let answerWaiter = null;
      const ask = (obj, timeoutMs = 90_000) => new Promise((resolveAnswer) => {
        const timer = setTimeout(() => { answerWaiter = null; resolveAnswer(false); }, timeoutMs);
        answerWaiter = (v) => { clearTimeout(timer); answerWaiter = null; resolveAnswer(v); };
        reply(obj);
      });
      sock.on('close', () => { if (answerWaiter) answerWaiter(false); if (pairSession?.sock === sock) pairSession = null; });
      sock.on('error', () => {});
      sock.on('data', (chunk) => {
        buffer += chunk;
        if(Buffer.byteLength(buffer)>17_000_000){sock.destroy();return;}
        let i;
        while ((i = buffer.indexOf('\n')) >= 0) {
          const line = buffer.slice(0, i); buffer = buffer.slice(i + 1);
          if (!line.trim()) continue;
          let msg; try { msg = JSON.parse(line); } catch { continue; }
          if (msg.op === 'answer') { answerWaiter?.(Boolean(msg.approve)); continue; }
          control(msg, reply, ask, sock).catch((error) => reply({ type: 'error', code: error?.code ?? 'internal_error', message: String(error?.message ?? error) }));
        }
      });
    });
    controlServer.once('error', reject);
    controlServer.listen(controlPath, () => { chmodSync(controlPath, 0o600); resolve(); });
  });

  async function control(msg, reply, ask, sock) {
    switch (msg.op) {
      case 'computer_use_status': return reply({type:'computer_use_status',...(await computerUse.status())});
      case 'computer_approval_mode_status': return reply(approvalModeStatus(DESKTOP_OWNER));
      case 'computer_approval_mode_set': return reply(setApprovalMode(DESKTOP_OWNER,msg));
      case 'computer_use_share': {
        const phones=db.prepare('SELECT id FROM phones WHERE revoked_at IS NULL').all().map(r=>r.id);
        // Persistent scope is explicitly chosen on the local owner socket.
        // It binds to one existing phone; pairing another never grants access.
        const owners=msg.phoneId?[msg.phoneId]:phones;
        const status=await computerUse.share(msg.app,{persistent:msg.persistent??false,owners});
        computerSessions.prune();
        return reply({type:'computer_use_status',...status});
      }
      case 'native_attach': native.attach(sock,reply); return;
      case 'native_catalog': native.catalog(sock,msg.models,msg.visionModels); return;
      case 'native_event': native.event(sock,msg.event ?? {}); return;
      case 'native_computer_result': native.computerResult(sock,msg); return;
      case 'shared_profile_status': return reply(profile.status('mac'));
      case 'shared_profile_enroll': { const result=profile.enroll(msg.phoneId??null,msg.memoryAllowed,msg.all??false);pairedContent.prune();return reply(result); }
      case 'paired_content': return reply(pairedContent.dispatch('mac',msg.domain,msg.action,msg.body));
      case 'shared_profile_exchange': return reply(profile.exchange('mac',msg.body));
      case 'agent_tools': return reply({type:'agent_tools',tools:toolInventory()});
      case 'agent_tool_set': {
        if(!selection.names.has(msg.name)||typeof msg.enabled!=='boolean')throw new AgentError('invalid_arguments',400);
        selection.set(msg.name,msg.enabled);
        profile.localTool(msg.name,msg.enabled);
        return reply({type:'agent_tools',tools:toolInventory()});
      }
      case 'relay_set': {
        try{return reply({type:'relay',...relayNode.set(msg.url)});}catch{throw new AgentError('invalid_arguments',400,'Relay requires a trusted HTTPS origin.');}
      }
      case 'relay_managed_set': {
        try{return reply({type:'relay',...relayNode.setManaged(msg.enabled)});}catch{throw new AgentError('invalid_arguments',400,'No approved managed relay is included in this release.');}
      }
      case 'iroh_set': {
        if(typeof msg.enabled!=='boolean')throw new AgentError('invalid_arguments',400);
        return reply({type:'iroh',...irohNode.setEnabled(msg.enabled)});
      }
      case 'personal_node_set': {
        if(typeof msg.enabled!=='boolean')throw new AgentError('invalid_arguments',400);
        return reply({type:'personal_node',...personalNode.set(msg.enabled)});
      }
      case 'status': return reply({ type: 'status', desktopProtocol: 1, agent: { id: identity.deviceId, name: config.name, version: AGENT_VERSION, fingerprint: identity.fingerprint }, port, tasksRunning: tasks.running.size,
        devices: db.prepare('SELECT COUNT(*) AS n FROM phones WHERE revoked_at IS NULL').get().n, visionModels:native.visionModels, backends: await probeBackends(), ...connectionInfo() });
      // These operations are deliberately only on the 0600 Unix control
      // socket, never on the HTTPS phone API. All task validation, path policy,
      // model selection, tool approval and event persistence remain shared.
      case 'desktop_create': {
        if (!['italk', 'ollama'].includes(msg.body?.backend) || !['ask', 'readOnly'].includes(msg.body?.permissionMode)) throw new AgentError('invalid_arguments', 400);
        return reply({ type: 'desktop_task', ...tasks.create(DESKTOP_OWNER, msg.key, msg.body) });
      }
      case 'desktop_direct_create': {
        if (!['computer_use','browser_use','computer_screenshot'].includes(msg.name) || !msg.arguments || typeof msg.arguments!=='object' || Array.isArray(msg.arguments)) throw new AgentError('invalid_arguments',400);
        if(!toolEnabled(msg.name))throw new AgentError('tool_disabled',403);
        if(msg.fullPermissions!==undefined&&typeof msg.fullPermissions!=='boolean')throw new AgentError('invalid_arguments',400,'approval mode');
        return reply({type:'desktop_task',...tasks.create(DESKTOP_OWNER,msg.key,{backend:'direct',prompt:JSON.stringify({name:msg.name,arguments:msg.arguments}),cwd:policy.roots[0]||home,permissionMode:'ask',title:'Desktop: '+msg.name},directModeOptions(DESKTOP_OWNER,msg.name,msg.fullPermissions))});
      }
      case 'desktop_direct_lookup': {
        if(typeof msg.key!=='string'||!/^desktop-direct-[0-9a-f]{64}$/.test(msg.key))throw new AgentError('invalid_arguments',400);
        const row=db.prepare("SELECT * FROM tasks WHERE phone_id=? AND idem_key=? AND backend='direct'").get(DESKTOP_OWNER,msg.key);
        if(!row)throw new AgentError('task_not_found',404);
        return reply({type:'desktop_task',task:tasks.snapshot(row)});
      }
      case 'desktop_events': {
        const after = Number.isSafeInteger(msg.after) && msg.after >= 0 ? msg.after : 0;
        return reply({ type: 'desktop_events', task: tasks.get(DESKTOP_OWNER, msg.id), events: tasks.events(DESKTOP_OWNER, msg.id, after, 200) });
      }
      case 'desktop_screenshot': {
        const bytes=tasks.screenshot(DESKTOP_OWNER,msg.id);
        return reply({type:'desktop_screenshot',mime:'image/jpeg',image:bytes.toString('base64')});
      }
      case 'desktop_cancel': {
        tasks.get(DESKTOP_OWNER, msg.id);
        tasks.cancelRow(tasks.row(msg.id));
        return reply({ type: 'ok' });
      }
      case 'desktop_question': return reply({ type: 'ok', ...tasks.answerQuestion(DESKTOP_OWNER, msg.id, msg.answer) });
      case 'devices': return reply({ type: 'devices', devices: db.prepare('SELECT id,name,paired_at AS pairedAt,last_seen AS lastSeen,revoked_at AS revokedAt FROM phones ORDER BY paired_at DESC').all() });
      case 'revoke': { if (!db.prepare('SELECT 1 FROM phones WHERE id=?').get(msg.id)) return reply({ type: 'error', code: 'unknown_device' }); await revokePhone(msg.id); return reply({ type: 'ok' }); }
      case 'tasks': return reply({ type: 'tasks', tasks: tasks.listAll({ limit: 50 }) });
      case 'approvals': return reply({ type: 'approvals', approvals: tasks.pending() });
      case 'resolve': { const out = tasks.resolveApproval(msg.id, { decision: msg.decision, scope: msg.scope ?? 'once', by: 'mac' }); return reply({ type: 'ok', approval: out.approval }); }
      case 'cancel': { const row = tasks.row(msg.id); if (!row) return reply({ type: 'error', code: 'task_not_found' }); tasks.cancelRow(row); return reply({ type: 'ok' }); }
      case 'pair': {
        if (pairSession) return reply({ type: 'error', code: 'pairing_in_progress' });
        pairing.endpoints = listEndpoints({ port, publicUrls: config.publicUrls });
        const begun = pairing.begin();
        pairSession = { sock, confirm: (phone) => ask({ type: 'confirm', phoneName: phone.name, fingerprint: phone.fingerprint, phoneId: phone.phoneId }) };
        reply({ type: 'qr', uri: begun.uri, expiresAt: begun.expiresAt, endpoints: pairing.endpoints, agentFingerprint: identity.fingerprint });
        const watch = setInterval(() => {
          if (sock.destroyed) return clearInterval(watch);
          if (now() > begun.expiresAt) { clearInterval(watch); pairSession = null; reply({ type: 'expired' }); }
          else if (db.prepare('SELECT 1 FROM phones WHERE revoked_at IS NULL AND paired_at>=?').get(begun.expiresAt - 5 * 60_000)) { clearInterval(watch); pairSession = null; reply({ type: 'paired' }); }
        }, 500);
        sock.on('close', () => clearInterval(watch));
        return;
      }
      case 'cloud': return reply({ type: 'cloud', cloud: backends.access.describe(), verification: msg.verify ? await italk.verify({ force: true }) : null });
      case 'skills': { const d = italk.describe({ cwd: null, policy }); return reply({ type: 'skills', skills: d.skills, userDir: italk.userSkillsDir }); }
      case 'shutdown': reply({ type: 'ok' }); setTimeout(() => process.kill(process.pid, 'SIGTERM'), 50); return;
      default: return reply({ type: 'error', code: 'unknown_op' });
    }
  }

  // ---------- lifecycle ----------
  let httpsServer = null, bonjour = null, purgeTimer = null, computerSessionTimer = null, personalNodeTimer = null;
  const api = {
    identity, tls, db, tasks, policy, backends, auth, pairing, config, stateDir, controlPath,
    onNotify: (fn) => notifyHooks.push(fn),
    get port() { return port; },
    async listen({ port: wanted = config.port, host = '::' } = {}) {
      tasks.recover();
      httpsServer = https.createServer({ key: tls.key, cert: tls.cert, minVersion: 'TLSv1.2', honorCipherOrder: true }, handle);
      httpsServer.keepAliveTimeout = 30_000; httpsServer.headersTimeout = 20_000;
      await new Promise((resolve, reject) => { httpsServer.once('error', reject); httpsServer.listen({ port: wanted, host, ipv6Only: false }, resolve); });
      port = httpsServer.address().port;
      await startControl();
      relayNode.start();
      irohNode.start();
      personalNode.reconcile();personalNodeTimer=setInterval(()=>personalNode.reconcile(),5000);personalNodeTimer.unref?.();
      computerSessionTimer=setInterval(()=>computerSessions.prune(),1000); computerSessionTimer.unref?.();
      const housekeeping = () => {
        try { tasks.purge(); backends.sessions?.purge?.(config.retentionDays * 86_400_000); db.prepare('DELETE FROM audit WHERE at<?').run(now() - 90 * 86_400_000); } catch (error) { log('housekeeping_failed', { message: String(error?.message ?? error) }); }
        try { for (const f of readdirSync(path.join(stateDir, 'tmp'))) rmSync(path.join(stateDir, 'tmp', f), { force: true }); } catch {}
      };
      housekeeping();
      purgeTimer = setInterval(housekeeping, 6 * 3_600_000); purgeTimer.unref?.();
      if (dnssd) {
        bonjour = spawn('/usr/bin/dns-sd', ['-R', config.name ?? computerName(), '_italk-agent._tcp', '.', String(port), `id=${identity.deviceId}`, 'v=1'], { stdio: 'ignore' });
        bonjour.on('error', () => {});
      }
      return port;
    },
    async close() {
      clearInterval(computerSessionTimer); computerSessions.clear();
      clearInterval(personalNodeTimer);personalNode.close();relayNode.close();
      await irohNode.close();
      clearInterval(purgeTimer); bonjour?.kill(); awake?.kill(); awake = null;
      tasks.shutdown(); await tasks.drain().catch(() => {});
      await browserUse.close();
      await new Promise(r => (httpsServer ? httpsServer.close(() => r()) : r())); httpsServer?.closeAllConnections?.();
      await new Promise(r => (controlServer ? controlServer.close(() => r()) : r()));
      rmSync(controlPath, { force: true });
      db.close();
    },
  };
  return api;
}
