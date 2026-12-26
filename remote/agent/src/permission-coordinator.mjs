import { setTimeout as delay } from 'node:timers/promises';
import { AgentError } from './db.mjs';

// Native preflight is authoritative. No TCC database, no simulated grants,
// and no model-supplied permission name. Wait only BEFORE dispatch/approval.
export const permissionMessages=Object.freeze({screen_recording:'需要 Mac 屏幕录制权限',accessibility:'需要 Mac 辅助功能权限',event_synthesizing:'需要 Mac 键鼠操作权限'});
export function guiReadinessIssue(p){
  if(['desktop_unavailable','desktop_disconnected'].includes(p?.permissionCheckError))return 'computer_bridge_offline';
  if(!p||p.permissionCheckError)return 'computer_permission_check_unavailable';
  if(p.installed===false||p.nativeGUI===false)return 'computer_unavailable';
  if(p.appAccessibility===false||p.appScreenRecording===false)return 'computer_permission_required';
  if(p.nativeGUI!==true||p.appAccessibility!==true||p.appScreenRecording!==true)return 'computer_permission_check_unavailable';
  return null;
}
export async function probeComputerPermissions(host,signal,check=()=>{}){
  for(let attempt=1;attempt<=2;attempt++){
    if(signal?.aborted)throw new AgentError('cancelled',409);
    check();
    const started=performance.now();
    const p=await host.permissions(signal);
    if(signal?.aborted)throw new AgentError('cancelled',409);
    check();
    const issue=p?.permissionCheckError;
    const retry=attempt===1&&['desktop_timeout','desktop_busy','timeout'].includes(issue);
    if(issue)host.log?.('computer_permission_probe',{attempt,issue,retry,ms:Math.round(performance.now()-started)});
    if(!retry)return p;
    await delay(150,undefined,{signal}).catch(error=>{
      if(signal?.aborted)throw new AgentError('cancelled',409);
      throw error;
    });
  }
}
const inputActions=new Set(['type','key','global_key','system_shortcut','click_at','click_background_at','double_click','right_click','scroll_at','drag','set_value']);
function hasPositiveEvidence(p,name,action){
  if(!p||p.permissionCheckError||p.installed===false)return false;
  if(name==='computer_screenshot')return p.appScreenRecording===true;
  if(name==='computer_use')return p.appAccessibility===true&&p.appScreenRecording===true&&(!inputActions.has(action)||p.eventSynthesizing===true);
  return false;
}
export function missingComputerPermission(p,name,action){
  if(!p||p.permissionCheckError||p.installed===false)return null;
  if(name==='computer_screenshot')return p.appScreenRecording===false?'screen_recording':null;
  if(name==='computer_use'){
    if(p.appAccessibility===false)return 'accessibility';
    if(p.appScreenRecording===false)return 'screen_recording';
    if(inputActions.has(action)&&p.eventSynthesizing===false)return 'event_synthesizing';
  }
  return null;
}
export async function waitForComputerPermission({host,name,action,ctx,check=()=>{},timeoutMs=120000,pollMs=2000,now=Date.now,sleep=delay}){
  // In production the native Desktop bridge owns permission checks. Legacy
  // helper-only platforms do not claim knowledge of macOS application grants.
  if(!host?.permissionOwner)return;
  let pending=null,deadline=0;
  while(true){
    if(ctx.signal?.aborted)throw new AgentError('cancelled',409);
    check();
    const p=pending?await host.permissions(ctx.signal):await probeComputerPermissions(host,ctx.signal,check);
    if(ctx.signal?.aborted)throw new AgentError('cancelled',409);
    check();
    if(deadline&&now()>=deadline)throw new AgentError('computer_permission_wait_expired',409,'系统权限等待已结束，操作尚未执行。请在 Mac 完成授权后重新发起。');
    if(!p||p.permissionCheckError||p.installed===false){
      if(pending)throw new AgentError('computer_permission_check_unavailable',409,'权限状态无法重新验证，操作尚未执行。');
      return p; // keep the actual failure for the caller's readiness check
    }
    const missing=missingComputerPermission(p,name,action);
    if(!missing){
      if(pending){
        if(!hasPositiveEvidence(p,name,action))throw new AgentError('computer_permission_check_unavailable',409,'系统未确认所需权限，操作尚未执行。');
        ctx.permission?.('resolved',{permission:pending});
      }
      return p;
    }
    if(!deadline)deadline=now()+timeoutMs;
    if(missing!==pending){pending=missing;ctx.permission?.('required',{permission:missing,message:permissionMessages[missing],deadline});}
    if(now()>=deadline)throw new AgentError('computer_permission_wait_expired',409,'系统权限等待已结束，操作尚未执行。请在 Mac 完成授权后重新发起。');
    await sleep(Math.min(pollMs,Math.max(1,deadline-now())),undefined,{signal:ctx.signal});
  }
}
