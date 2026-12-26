// One policy for direct tasks. A grant is minted only by the authenticated
// host UI, never by arguments from a model. Unknown operations fail closed.
export const DIRECT_READ_ACTIONS=Object.freeze(['list_apps','list_windows','observe','observe_window','find_controls','capture','system_status','list_displays','list_installed_apps','list_volumes','audio_status']);
const reads=new Set(DIRECT_READ_ACTIONS);
const reversible=new Set(['open_app','focus_element','set_value','scroll','scroll_at','scroll_background','scroll_to_visible','scroll_background_at']);
const windowNavigation=new Set(['minimize','zoom']);
const systemReversible=new Set(['set_volume','set_mute']);
const windowInput=new Set(['click','click_background','set_value_background','click_at','click_background_at','double_click','right_click','drag','type']);
const confirm=reason=>({kind:'confirm',reason});

export function directApproval({name,args={},plan,mode,full=false,personal=false}){
  if(plan.access==='deny')return {kind:'deny',reason:plan.reason};
  // IT-1222-CU-SCOPE (server.mjs). Only a live, explicitly extended personal
  // pairing can cover display capture. Full mode alone cannot mint this grant.
  if(name==='computer_screenshot'&&full&&personal&&mode!=='readOnly')
    return {kind:'auto',source:'personal_display',grant:true};
  if(name==='computer_use'){
    if(args.app!==undefined&&plan.detail?.app!==undefined&&args.app!==plan.detail.app)return {kind:'deny',reason:'target_mismatch'};
    args={...args,...plan.detail};
    if(mode==='readOnly'&&!reads.has(args.action))return {kind:'deny',reason:'read-only task'};
    if(!full)return confirm('manual_mode');
    if(personal&&(['focus_app','hide_app','quit_app','dismiss_controller','open_settings','system_shortcut','global_key'].includes(args.action)||
       (args.action==='window_action'&&['raise','close'].includes(args.operation))))
      return {kind:'auto',source:'personal_gui',grant:true};
    // Full-mode sharing is not permission to take the user's foreground.
    if(args.action==='global_key')return confirm('global_input');
    if(['focus_app','hide_app','dismiss_controller','open_settings','system_shortcut'].includes(args.action)||(args.action==='window_action'&&args.operation==='raise'))return confirm('foreground_takeover');
    if(reads.has(args.action))return {kind:'auto',source:'full_read',grant:true};
    const app=plan.detail?.app;
    if(typeof app==='string'&&app!=='*'&&(!args.app||args.app===app)){
      if(reversible.has(args.action)||(args.action==='window_action'&&windowNavigation.has(args.operation)))
        return {kind:'auto',source:'full_navigation',grant:true};
      if(windowInput.has(args.action)||(args.action==='key'&&personal))
        return {kind:'auto',source:'full_window_input',grant:true};
      // A limited share does not grant arbitrary application shortcuts.
      if(args.action==='key')return {kind:'native_check',source:'full_semantic_input',grant:true};
    }
    if(app==='*'&&systemReversible.has(args.action))
      return {kind:'auto',source:'full_system_reversible',grant:true};
    return confirm(args.action==='global_key'?'global_input':args.action==='quit_app'||args.operation==='close'?'possible_unsaved_changes':'unclassified_effect');
  }
  if(name==='browser_use'){
    if(mode==='readOnly'&&!['observe','capture'].includes(args.action))
      return {kind:'deny',reason:'read-only task'};
    if(full&&plan.session&&['observe','capture','scroll','close'].includes(args.action))
      return {kind:'auto',source:'full_isolated_browser_session',grant:true};
  }
  if(name==='computer_inspect'&&full&&plan.target&&plan.detail?.app!=='*')
    return {kind:'auto',source:'full_read',grant:true};
  if(name==='search_text'&&plan.risk==='read'&&plan.access==='auto')
    return {kind:'auto',source:'shared_root_read',grant:false};
  // IT1225-EXEC (AgentRuntime/Runner.swift). Reuse the Mac's read-only
  // classification and root policy. A grant alone never authorizes a shell.
  if(name==='run_command'&&full&&personal&&mode==='ask'&&
     plan.access==='auto'&&plan.risk==='read'&&plan.readOnly===true&&plan.sandboxed===true&&
     plan.detail?.command===args.command&&typeof args.command==='string'&&plan.projectRead&&
     (args.unsandboxed===undefined||args.unsandboxed===false))
    return {kind:'auto',source:'personal_sandboxed_read',grant:true};
  return {kind:'confirm'};
}
