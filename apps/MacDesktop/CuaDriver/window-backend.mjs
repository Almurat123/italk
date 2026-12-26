// Candidate for the signed desktop host. This module deliberately has no
// listener, MCP endpoint, shell entrypoint, or approval implementation.
// Only the trusted host may supply the three policy callbacks below.
import { randomUUID } from 'node:crypto';

export const PIN = Object.freeze({ driverVersion: '0.76.2', contractVersion: '0.9.0' });
const deny = code => { throw Object.assign(new Error(code), { code }); };
const protectedLabel = /securetext|password|passcode|keychain|authoriz|permission|approve|sign.?in|log.?in|密码|密钥|授权|允许|登录|支付/i;
const protectedApp = /systempreferences|securityagent|loginwindow|keychain|password|authenticator|terminal|iterm|italk|remote.?desktop/i;
const integer = (n,min,max) => Number.isSafeInteger(n) && n>=min && n<=max;
const rectValid = r => r && ['x','y','width','height'].every(k=>Number.isFinite(r[k])) && r.width>2 && r.height>2;
const sameRect = (a,b) => rectValid(a) && rectValid(b) && ['x','y','width','height'].every(k=>Math.abs(a[k]-b[k])<=1);
function scopeKey(s) {
  if (!s || typeof s.owner!=='string' || !s.owner || typeof s.epoch!=='string' || !s.epoch ||
      typeof s.app!=='string' || !/^[A-Za-z0-9][A-Za-z0-9.-]{2,160}$/.test(s.app) || protectedApp.test(s.app) ||
      !integer(s.pid,1,2147483647) || !integer(s.window,1,4294967295)) deny('invalid_target');
  return JSON.stringify([s.owner,s.epoch,s.app,s.pid,s.window]);
}

export async function openRuntime(sdk) {
  const runtime = sdk.CuaDriver.createConfigured({
    claudeCodeCompatibility:false,
    authorization:{allowedModes:[sdk.SessionPermissionMode.Standard],compatibilityMode:sdk.SessionPermissionMode.Standard,
      unrestrictedAcknowledged:false,maxSessionTtlSeconds:300n,maxIdleTtlSeconds:60n}
  });
  try {
    const metadata=await runtime.metadata();
    if (metadata.driverVersion!==PIN.driverVersion || metadata.contractVersion!==PIN.contractVersion || metadata.embedded!==true) deny('driver_contract_mismatch');
    return {runtime,metadata};
  } catch(error) { await runtime.shutdown();runtime.uniffiDestroy();throw error; }
}

// The adapter accepts the authenticated host's scope, not model-provided app
// or PID guesses. Authorize must check current sharing/approval generation;
// currentWindow must check bundle/PID/window identity and actual frontmost
// focus; hitTest must independently reject protected targets/ancestors.
export class CuaWindowBackend {
  #sdk; #driver; #policy; #snapshots=new Map(); #busy=false; #closed=false; #now;
  constructor({sdk,driver,policy,now=Date.now}) {
    if (!driver || !sdk || !policy || !['authorize','currentWindow','hitTest'].every(k=>typeof policy[k]==='function')) deny('host_policy_required');
    this.#sdk=sdk;this.#driver=driver;this.#policy=policy;this.#now=now;
  }
  async #exclusive(fn) {
    if(this.#closed) deny('driver_closed');
    if(this.#busy) deny('driver_busy');
    this.#busy=true;try{return await fn();}finally{this.#busy=false;}
  }
  async #guard(scope,action,signal) {
    scopeKey(scope);
    if(signal?.aborted) deny('cancelled');
    if(await this.#policy.authorize(scope,action)!==true) deny('approval_or_sharing_changed');
    const w=await this.#policy.currentWindow(scope);
    if(!w || w.app!==scope.app || w.pid!==scope.pid || w.window!==scope.window || !rectValid(w.frame)) deny('window_identity_changed');
    if(signal?.aborted) deny('cancelled');
    return w;
  }
  #forgetOwner(owner){for(const [id,s] of this.#snapshots)if(s.owner===owner)this.#snapshots.delete(id);}
  async observe(scope,{signal}={}) {
    return this.#exclusive(async()=>{
      const key=scopeKey(scope), w=await this.#guard(scope,'observe_window',signal);
      this.#forgetOwner(scope.owner);
      const started=performance.now();
      const r=await this.#driver.getWindowState({pid:scope.pid,windowId:BigInt(scope.window),includeAccessibilityTree:true,includeScreenshot:true,treeFormat:'elements',maxElements:120,maxDepth:48,timeoutMs:1000,maxImageDimension:2048},signal?{signal}:undefined);
      const after=await this.#guard(scope,'observe_window',signal);
      if(r.pid!==scope.pid || r.windowId!==BigInt(scope.window) || !r.snapshotId || r.screenshotFrameValid!==true || !sameRect(w.frame,after.frame) || !sameRect(w.frame,r.windowBounds)) deny('window_capture_unverified');
      const image=r.images?.[0], width=r.screenshotWidth,height=r.screenshotHeight;
      if(!integer(width,1,4096)||!integer(height,1,4096)||r.images?.length!==1||!image||!['image/png','image/jpeg'].includes(image.mimeType)||typeof image.dataBase64!=='string'||image.dataBase64.length>8_000_000) deny('invalid_image');
      const bytes=Buffer.from(image.dataBase64,'base64');
      if(image.mimeType==='image/jpeg'?(bytes.length<4||bytes[0]!==255||bytes[1]!==216||bytes.at(-2)!==255||bytes.at(-1)!==217):!bytes.subarray(0,8).equals(Buffer.from([137,80,78,71,13,10,26,10]))) deny('invalid_image');
      // Never forward upstream raw markdown, values, URLs, tokens, or action
      // summaries. Password-like rows and descendants are suppressed. Exact
      // hit-testing still belongs to the host before any actual input.
      const elements=[], byIndex=new Map((r.elements??[]).map(row=>[row.elementIndex,row]));
      const unsafe=row=>{
        const seen=new Set();
        for(let item=row;item;){
          if(item.isPassword===true||protectedLabel.test(`${item.role??''} ${item.label??''}`))return true;
          const parent=item.parentIndex;
          if(parent===undefined||parent===null)return false;
          if(seen.has(parent)||!byIndex.has(parent))return true;
          seen.add(parent);item=byIndex.get(parent);
        }
        return false;
      };
      for(const row of [...(r.elements??[]),...(r.observations??[])]){
        if(unsafe(row))continue;
        elements.push({role:String(row.role??'').slice(0,80),label:String(row.label??'').slice(0,160),contextOnly:true,enabled:row.enabled!==false});
        if(elements.length>=120)break;
      }
      const id=randomUUID();
      this.#snapshots.set(id,{key,owner:scope.owner,frame:after.frame,width,height,expires:this.#now()+30_000});
      while(this.#snapshots.size>8)this.#snapshots.delete(this.#snapshots.keys().next().value);
      return {snapshot:id,window:scope.window,foreground:after.foreground===true,width,height,elements,truncated:r.truncated===true||r.elementsComplete!==true,
        // Private attachment only; never include data in a model transcript.
        attachment:{mimeType:image.mimeType,bytes},observationMillis:Math.round(performance.now()-started)};
    });
  }
  async click(scope,{snapshot,x,y,kind='click_at',signal}={}) {
    return this.#exclusive(async()=>{
      const key=scopeKey(scope),s=this.#snapshots.get(snapshot);
      if(!s||s.key!==key||s.expires<=this.#now()) deny('stale_snapshot');
      if(!integer(x,0,1000)||!integer(y,0,1000)||!['click_at','double_click','right_click'].includes(kind)) deny('invalid_coordinates');
      const w=await this.#guard(scope,kind,signal);
      // Visible-task candidate: never activate a different app implicitly.
      if(w.foreground!==true||!sameRect(w.frame,s.frame))deny('window_or_focus_changed');
      const local={x:Math.min(s.width-1,Math.floor(x*s.width/1000)),y:Math.min(s.height-1,Math.floor(y*s.height/1000))};
      const desktop={x:w.frame.x+Math.min(w.frame.width-1,w.frame.width*x/1000),y:w.frame.y+Math.min(w.frame.height-1,w.frame.height*y/1000)};
      if(await this.#policy.hitTest(scope,desktop)!==true)deny('protected_or_unverified_hit_target');
      const latest=await this.#guard(scope,kind,signal);
      if(latest.foreground!==true||!sameRect(latest.frame,s.frame))deny('window_or_focus_changed');
      // Consume before dispatch. No fallback, retries, or automated escalation
      // even after timeouts: an event may already have reached the OS.
      this.#forgetOwner(scope.owner);
      const sdk=this.#sdk;
      let result;
      try{result=await this.#driver.click({target:sdk.ActionTarget.Window.new({pid:scope.pid,windowId:BigInt(scope.window)}),position:sdk.ClickPosition.Coordinates.new(local),deliveryMode:sdk.InputDeliveryMode.Foreground,button:kind==='right_click'?sdk.ClickButton.Right:sdk.ClickButton.Left,count:kind==='double_click'?2:1},signal?{signal}:undefined);}
      catch{deny('input_outcome_unknown_observe_before_retry');}
      if(result?.effect===sdk.ActionEffect.Refused)deny('driver_refused');
      // Even Cua's confirmed effect is not the user's task postcondition.
      return {ok:true,effect:'unverified',driverEffect:sdk.ActionEffect[result?.effect]??'unknown',requiresFreshObservation:true};
    });
  }
  invalidate(){this.#snapshots.clear();}
  async shutdown(){this.#closed=true;this.invalidate();await this.#driver.shutdown();this.#driver.uniffiDestroy();}
}
