import { randomUUID } from 'node:crypto';
import { CloudError } from './cloud.mjs';

// One native SDK invocation has a 25s cancellation deadline. An observation
// can retire an earlier session; authorized input readback adds one read.
// Transport must not time out earlier than the admitted native operation.
export function computerRequestTimeout(operation,args,observeAfter=false){
  if(['screen_vision','image_vision'].includes(operation))return 150000;
  if(operation==='permissions')return 5000;
  if(['gui','gui_navigation'].includes(operation))return observeAfter?95000:65000;
  return 30000;
}

// Only reachable from the owner-only Unix control socket, never from HTTPS.
// Catalog entries contain model identifiers and capabilities, never credentials.
export class NativeModelBridge {
  constructor(onChange = () => {}) { this.onChange = onChange; this.socket = null; this.models = []; this.visionModels = []; this.pending = new Map(); this.computerPending = new Map(); this.computerSessions = []; }
  attach(socket, reply) {
    if (this.socket === socket) return;
    if (this.socket) {
      for (const p of this.pending.values()) p.fail(new CloudError('native_unavailable','Mac 模型服务已重新连接。'));
      for (const p of this.computerPending.values()) p.fail(new Error('desktop_disconnected'));
      this.socket.destroy();
    }
    this.socket = socket; this.reply = reply; this.models = []; this.visionModels = []; this.onChange();
    const heartbeat = setInterval(() => reply({type:'native_heartbeat'}), 4000);
    socket.on('close', () => {
      clearInterval(heartbeat);
      if (this.socket !== socket) return;
      this.socket = null; this.models = []; this.visionModels = []; this.onChange();
      for (const p of this.pending.values()) p.fail(new CloudError('native_unavailable','Mac 原生模型服务已断开。'));
      for (const p of this.computerPending.values()) p.fail(new Error('desktop_disconnected'));
    });
    reply({type:'native_attached'});
    reply({type:'computer_sessions',ids:this.computerSessions});
  }
  setComputerSessions(ids) {
    this.computerSessions=ids;
    if(this.socket)try{this.reply({type:'computer_sessions',ids});}catch{}
  }
  catalog(socket, rows, visionRows = []) {
    if (socket !== this.socket || !Array.isArray(rows)) return;
    const next = rows.slice(0,500).filter(m => typeof m.id === 'string' && m.id.length <= 200 && ['native-local','native-byok'].includes(m.backend)).map(m => ({
      id:m.id, backend:m.backend, name:String(m.name ?? m.id).slice(0,200), developer:String(m.developer ?? '').slice(0,100),
      contextTokens:Number.isSafeInteger(m.contextTokens) ? m.contextTokens : null, supportsTools:m.supportsTools===true,
      supportsReasoning:m.supportsReasoning===true, supportsImages:false, reasoningOptions:Array.isArray(m.reasoningOptions)?m.reasoningOptions.filter(x=>["none","minimal","low","medium","high","xhigh","max"].includes(x)):[]
    }));
    // Separate capability: the text-chat protocol does not accept images.
    const vision=Array.isArray(visionRows)?visionRows.slice(0,200).filter(m=>m && typeof m.id==='string' && /^[a-zA-Z0-9._-]{1,200}$/.test(m.id)).map(m=>({id:m.id,name:String(m.name??m.id).slice(0,200),selected:m.selected===true})):[];
    if (JSON.stringify(next)!==JSON.stringify(this.models)||JSON.stringify(vision)!==JSON.stringify(this.visionModels)) { this.models=next; this.visionModels=vision; this.onChange(); }
  }
  event(socket, event) {
    if (socket !== this.socket) return;
    this.pending.get(event.id)?.event(event);
  }
  computerResult(socket, message) {
    if (socket !== this.socket) return;
    this.computerPending.get(message.id)?.finish(message);
  }
  computerRequest(operation, app, signal, args, owner, options={}) {
    return new Promise((resolve,reject)=>{
      if (!this.socket || signal?.aborted) return reject(new Error('desktop_unavailable'));
      if (!['permissions','inspect','screenshot','gui','gui_navigation','screen_vision','image_vision'].includes(operation)) return reject(new Error('invalid_operation'));
      if (this.computerPending.size >= 8) return reject(new Error('desktop_busy'));
      const id=randomUUID(),reply=this.reply,socket=this.socket;
      let timer;
      const cleanup=()=>{clearTimeout(timer);this.computerPending.delete(id);signal?.removeEventListener('abort',abort);};
      const fail=e=>{cleanup();reject(e);};
      const cancelNative=()=>{if(this.socket===socket){try{reply({type:'computer_cancel',id});}catch{}}};
      const abort=()=>{cancelNative();fail(new Error('cancelled'));};
      this.computerPending.set(id,{fail,finish:m=>{
        cleanup();
        if(m.ok===true && typeof m.stdout==='string' && m.stdout.length<=(operation==='screenshot'?1_666_668:operation==='gui'&&['capture','observe_window'].includes(args?.action)?2_000_000:120000)) resolve({stdout:m.stdout,code:0});
        else reject(new Error(['screen_capture_authorization_required','computer_permission_required','capture_failed'].includes(m.error)?m.error:'desktop_helper_failed'));
      }});
      signal?.addEventListener('abort',abort,{once:true});
      const observeAfter=options.observeAfter===true&&['gui','gui_navigation'].includes(operation);
      timer=setTimeout(()=>{cancelNative();fail(new Error('desktop_timeout'));},computerRequestTimeout(operation,args,observeAfter));
      reply({type:'computer_request',id,operation,...(operation==='inspect'?{app}:['gui','gui_navigation'].includes(operation)?{app,args,owner,observeAfter}:['screen_vision','image_vision'].includes(operation)?{args}: {})});
    });
  }
  access(backend) {
    return { configured:true, describe:()=>({configured:false}), verify:async()=>{
      const models=this.socket ? this.models.filter(m=>m.backend===backend).map(({backend,...m})=>m) : [];
      return {ok:models.length>0,models,code:models.length?null:this.socket?'native_no_models':'native_unavailable'};
    }};
  }
  client(backend) {
    return {step:({model,messages,tools,maxTokens,reasoningEffort,signal,onText,onReasoning,onStatus,runId,nativeTools,temperature})=>new Promise((resolve,reject)=>{
      if (!this.socket || !this.models.some(m=>m.id===model&&m.backend===backend)) return reject(new CloudError('native_unavailable','所选电脑模型已不可用。'));
      if (this.pending.size) return reject(new CloudError("native_busy","Mac 正在执行模型任务。"));
      if (signal?.aborted) return reject(signal.reason ?? new Error('cancelled'));
      const id=randomUUID(), socket=this.socket, reply=this.reply;
      let text='', reasoning='', usage=null, toolCalls=[], timer;
      const cleanup=()=>{clearTimeout(timer);this.pending.delete(id);signal?.removeEventListener('abort',abort);};
      const fail=error=>{cleanup();reject(error);};
      const abort=()=>{reply({type:'native_cancel',id});fail(signal?.reason ?? new Error('cancelled'));};
      const event=e=>{
        if(e.type==='native_text'){text+=String(e.text??'');onText?.(String(e.text??''));}
        else if(e.type==='native_reasoning'){reasoning+=String(e.text??'');onReasoning?.(String(e.text??''));}
        else if(e.type==='native_status'){onStatus?.(String(e.text??''));}
        else if(e.type==='native_tool'){toolCalls.push(e.call);}
        else if(e.type==='native_usage'){usage=e.usage;}
        else if(e.type==='native_error'){fail(new CloudError(e.code??'native_model_error',String(e.message??'电脑模型执行失败')));}
        else if(e.type==='native_complete'){cleanup();resolve({model,text,reasoning,toolCalls,usage,finish:e.finish??(toolCalls.length?'toolCalls':'stop')});}
      };
      this.pending.set(id,{event,fail});
      signal?.addEventListener('abort',abort,{once:true});
      timer=setTimeout(()=>{if(this.socket===socket) reply({type:'native_cancel',id});fail(new CloudError('native_timeout','电脑模型响应超时'));}, 20*60_000);
      reply({type:'native_request',id,backend,model,messages,tools,maxTokens,reasoningEffort,runId,nativeTools,temperature});
    })};
  }
}
