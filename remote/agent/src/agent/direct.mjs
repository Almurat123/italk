import { MacTools, TOOL_SPECS } from '../tools.mjs';
import { AgentError } from '../db.mjs';
import { FileCheckpoints } from './file-checkpoints.mjs';
import { createHash } from 'node:crypto';
import { directApproval, DIRECT_READ_ACTIONS } from './direct-approval-policy.mjs';
import { projectReadProgram } from '../policy.mjs';
import { waitForComputerPermission } from '../permission-coordinator.mjs';

// A newly granted full mode may resume every read-only computer observation,
// including window-scoped content reads. Mutating/input actions are never
// retroactively authorized; they must pass the live semantic check again.
const modeRefreshReads=new Set(DIRECT_READ_ACTIONS);
export const DIRECT_ACTIONS = new Set(['write_file', 'edit_file', 'run_command', 'open_url', 'search_text', 'web_fetch', 'computer_inspect', 'computer_screenshot','computer_use','browser_use']);
// Direct GUI requests have a dedicated, scope-bound host. These known
// scripting fallbacks are not valid substitutes for its permissions/handles.
// This routing guard is not a general shell sandbox.
export function isGUICommand(command){
  return typeof command==='string' && /\b(?:osascript|cliclick|screencapture|peekaboo|cua-driver|agent-browser|xdotool|ydotool|pyautogui|Quartz|CGEventPost|AXUIElement)\b/i.test(command);
}
export class DirectToolBackend {
  id = 'direct';
  name = 'Direct device tools';
  kind = 'direct';
  // A crash after starting a side effect is never replayed automatically.
  resumable = false;
  constructor({ db, web, opener, computerUse,browserUse,toolEnabled=()=>true,fullPermissionEnabled=()=>false,personalAccessEnabled=()=>false }) { Object.assign(this,{db,web,opener,computerUse,browserUse,toolEnabled,fullPermissionEnabled,personalAccessEnabled}); }
  async probe() { return { available: true, models: [] }; }
  grantIsCurrent(ctx){
    return this.fullPermissionEnabled(ctx.task.phoneId,ctx.task.approvalModeGrant);
  }
  decision(ctx,name,args,plan){
    // IT1225-EXEC (AgentRuntime/Runner.swift). Never downgrade a stale
    // command grant to an unrelated prompt, or inherit a replacement grant.
    if(name==='run_command'&&(ctx.task.approvalModeGrantExpired||
       (ctx.task.approvalModeGrant&&!this.personalAccessEnabled(ctx.task.phoneId,ctx.task.approvalModeGrant))))
      throw new AgentError('approval_mode_changed',409);
    if(name==='computer_use'&&(ctx.task.approvalModeGrantExpired||(ctx.task.approvalModeGrant&&!this.grantIsCurrent(ctx))))throw new AgentError('approval_mode_changed',409,'Computer authorization changed or expired before execution. No input was dispatched.');
    if(name==='computer_screenshot'&&ctx.task.approvalModeGrant&&!this.grantIsCurrent(ctx))throw new AgentError('approval_mode_changed',409);
    return directApproval({name,args,plan,mode:ctx.task.mode,full:this.grantIsCurrent(ctx),
      personal:this.personalAccessEnabled(ctx.task.phoneId,ctx.task.approvalModeGrant)});
  }
  assertReady(ctx,name,decision){
    if(ctx.signal.aborted)throw new AgentError('cancelled',409);
    if(!this.toolEnabled(name))throw new AgentError('tool_disabled',403);
    if(decision?.grant&&!this.grantIsCurrent(ctx))throw new AgentError('approval_mode_changed',409);
    if(name==='run_command'&&decision?.grant&&!this.personalAccessEnabled(ctx.task.phoneId,ctx.task.approvalModeGrant))
      throw new AgentError('approval_mode_changed',409);
  }
  auditAutomatic(ctx,name,plan,decision){
    ctx.audit({tool:name,risk:plan.risk,outcome:decision.source,digest:createHash('sha256').update(JSON.stringify(plan.detail)).digest('hex').slice(0,12)});
    ctx.status('当前授权范围已核验，无需重复确认');
  }
  async authorize(ctx,name,args,plan,decision=this.decision(ctx,name,args,plan)){
    if(decision.kind==='deny')throw new AgentError('tool_not_allowed',403,decision.reason);
    if(decision.kind==='confirm'){
      if(name==='computer_use'&&ctx.task.approvalModeGrant&&!this.grantIsCurrent(ctx))throw new AgentError('approval_mode_changed',409);
      const recheckReadMode=name==='computer_use'&&modeRefreshReads.has(args.action)&&ctx.task.approvalModeGeneration&&plan.target
        ?(generation,grant)=>!ctx.signal.aborted&&this.toolEnabled(name)&&
          generation===ctx.task.approvalModeGeneration&&generation===plan.target.epoch&&
          this.computerUse.target(ctx.task.phoneId)===plan.target&&
          this.fullPermissionEnabled(ctx.task.phoneId,grant)&&
          directApproval({name,args,plan,mode:ctx.task.mode,full:true}).kind==='auto'
        :null;
      const reasons={manual_mode:'Manual approval mode is active.',foreground_takeover:'This action may change your current foreground window; explicit one-time permission is required.',global_input:'This shortcut can affect applications beyond the current window.',possible_unsaved_changes:'This operation may close a window or discard unsaved work.',unclassified_effect:'The action could have effects beyond ordinary navigation.',unverified_shortcut:'This shortcut is outside the current keyboard grant.'};
      const reason=decision.reason;
      const summary=name==='computer_use'&&reasons[reason]?`${plan.summary} — ${reasons[reason]}`:plan.summary;
      const detail=name==='computer_use'&&reasons[reason]?{...plan.detail,confirmationReason:reason}:plan.detail;
      const answer=await ctx.approve({tool:name,summary,risk:plan.risk,detail,scopes:['once'],recheckReadMode});
      if(!answer.approved)throw new AgentError(answer.outcome==='declined'?'user_declined':'approval_expired',403);
      if(answer.modeGrant){
        ctx.task.approvalModeGrant=answer.modeGrant;
        decision=this.decision(ctx,name,args,plan);
        if(decision.kind!=='auto'||!decision.grant)throw new AgentError('approval_mode_changed',409);
      }
      if(name==='computer_use'&&ctx.task.approvalModeGrant&&!this.grantIsCurrent(ctx))throw new AgentError('approval_mode_changed',409);
    }
    this.assertReady(ctx,name,decision);
    if(decision.kind==='auto')this.auditAutomatic(ctx,name,plan,decision);
    return decision;
  }
  async run(ctx) {
    let request;
    try { request = JSON.parse(ctx.task.prompt); } catch { throw new AgentError('invalid_arguments', 400); }
    let { name, arguments: args } = request ?? {};
    if (!DIRECT_ACTIONS.has(name) || !args || typeof args !== 'object' || Array.isArray(args)) throw new AgentError('invalid_arguments', 400);
    if(!this.toolEnabled(name))throw new AgentError('tool_disabled',403);
    // Older clients/models may still request the retired single-app inspector.
    // All-app sharing is not missing sharing. Discover eligible windows using
    // the native GUI route, without choosing an app or granting any new scope.
    if(name==='computer_inspect'&&this.computerUse?.target(ctx.task.phoneId)?.app==='*'){
      if(Object.keys(args).length)throw new AgentError('invalid_arguments',400);
      if(!this.toolEnabled('computer_use'))throw new AgentError('tool_disabled',403);
      name='computer_use';args={action:'list_windows'};
    }
    if(name==='run_command'&&isGUICommand(args.command))throw new AgentError('use_native_computer_tools',403,'Use computer_use or browser_use; do not substitute shell automation.');
    if(name==='browser_use'){
      if(!this.browserUse)throw new AgentError('browser_unavailable',400);
      const plan=this.browserUse.plan(args,ctx.task.phoneId);
      ctx.toolCall({id:'direct',name,summary:plan.summary,risk:plan.risk});
      const decision=await this.authorize(ctx,name,args,plan);
      const result=await this.browserUse.run(plan,ctx.signal,decision.grant?()=>this.grantIsCurrent(ctx)&&this.toolEnabled(name):undefined);
      if(ctx.signal.aborted)throw new AgentError('cancelled',409);
      if(result.screenshot)ctx.saveScreenshot(result.screenshot);
      ctx.toolResult({id:'direct',ok:true,output:result.output,preview:result.preview,...(result.screenshot?{attachment:{kind:'screenshot',mime:'image/jpeg',bytes:result.screenshot.length}}:{})});
      return;
    }
    if(name==='computer_use'){
      if(!this.computerUse)throw new AgentError('computer_unavailable',400);
      const target=this.computerUse.target(ctx.task.phoneId);
      if(!target)throw new AgentError('computer_share_required',403);
      // IT-1222-CU-PROBE (permission-coordinator.mjs). Validate the same sample
      // that resolved the wait. gui() still checks fresh evidence after approval.
      const permissions=await waitForComputerPermission({host:this.computerUse,name,action:args.action,ctx,check:()=>{this.assertReady(ctx,name);if(this.computerUse.target(ctx.task.phoneId)!==target)throw new AgentError('tool_target_changed',409);}});
      if(this.computerUse.permissionOwner)this.computerUse.validateGUIReadiness(permissions,ctx.task.phoneId);
      else await this.computerUse.requireGUI(ctx.signal,ctx.task.phoneId);
      let plan;
      try{plan=this.computerUse.planGUI(args,ctx.task.phoneId);}catch(error){
        // Local desktop submissions are validated inside the task instead of
        // the phone's HTTP preflight. Preserve the same bounded repair hint.
        if(error instanceof AgentError&&error.code==='invalid_arguments'&&typeof error.detail==='string')error.message=error.detail;
        throw error;
      }
      ctx.toolCall({id:'direct',name,summary:plan.summary,risk:plan.risk});
      // Persist the phase, not a reusable authorization or window handle.
      // A restarted process must never execute this old input automatically.
      ctx.checkpoint({direct:'computer_use',phase:'before_dispatch'});
      const decision=await this.authorize(ctx,name,args,plan);
      const recheck=decision.grant?()=>this.grantIsCurrent(ctx)&&this.toolEnabled(name):undefined;
      ctx.checkpoint({direct:'computer_use',phase:'dispatching'});
      let result;
      if(decision.kind==='native_check'){
        // IT-1222-CU-WEB-GRANT (direct-approval-policy.mjs). Only limited
        // keyboard grants need native classification. No web input replay.
        if(args.action!=='key')throw new AgentError('invalid_arguments',400);
        try{
          result=await this.computerUse.gui(plan,ctx.signal,recheck,{navigationOnly:true});
          this.auditAutomatic(ctx,name,plan,decision);
        }catch(error){
          // Only a definite, pre-dispatch refusal can enter the approval
          // path. Timeouts and unknown effects must never be replayed.
          if(error.code!=='interaction_confirmation_required')throw error;
          this.assertReady(ctx,name,decision);
          ctx.checkpoint({direct:'computer_use',phase:'before_dispatch'});
          await this.authorize(ctx,name,args,plan,{kind:'confirm',reason:'unverified_shortcut'});
          ctx.checkpoint({direct:'computer_use',phase:'dispatching'});
          result=await this.computerUse.gui(plan,ctx.signal,recheck);
        }
      }else{
        result=await this.computerUse.gui(plan,ctx.signal,recheck);
      }
      if(ctx.signal.aborted)throw new AgentError('cancelled',409);
      if(result.screenshot)ctx.saveScreenshot(result.screenshot);
      ctx.toolResult({id:'direct',ok:true,output:result.output,preview:result.preview,...(result.screenshot?{attachment:{kind:'screenshot',mime:'image/jpeg',bytes:result.screenshot.length}}:{})});
      return;
    }
    if(name==='computer_screenshot'){
      if(!this.computerUse)throw new AgentError('computer_unavailable',400);
      const plan=this.computerUse.planScreenshot(args);
      await waitForComputerPermission({host:this.computerUse,name,ctx,check:()=>this.assertReady(ctx,name)});
      ctx.toolCall({id:'direct',name,summary:plan.summary,risk:plan.risk});
      const consent=await this.authorize(ctx,name,args,plan);
      const checkCapture=()=>{
        this.assertReady(ctx,name,consent);
        if(consent.grant&&!this.personalAccessEnabled(ctx.task.phoneId,ctx.task.approvalModeGrant))throw new AgentError('approval_mode_changed',409);
      };
      checkCapture();
      const bytes=await this.computerUse.screenshot(ctx.signal);
      checkCapture();
      ctx.saveScreenshot(bytes);
      ctx.toolResult({id:'direct',ok:true,output:'Screenshot captured. The originating client must consume the private attachment to understand its contents.',preview:'Mac 主显示器截图已生成',attachment:{kind:'screenshot',mime:'image/jpeg',bytes:bytes.length}});
      return;
    }
    if(name==='computer_inspect'){
      if(!this.computerUse)throw new AgentError('computer_unavailable',400);
      const plan=this.computerUse.plan(args,ctx.task.phoneId);
      ctx.toolCall({id:'direct',name,summary:plan.summary,risk:plan.risk});
      const decision=await this.authorize(ctx,name,args,plan);
      const result=await this.computerUse.inspect(plan,ctx.signal,decision.grant?()=>this.grantIsCurrent(ctx)&&this.toolEnabled(name):undefined);
      ctx.toolResult({id:'direct',ok:true,output:result.output,preview:result.preview});
      return;
    }
    const spec = TOOL_SPECS.find(t => t.name === name);
    if (Object.keys(args).some(k => !(k in spec.parameters.properties)) || (spec.parameters.required ?? []).some(k => !(k in args))) throw new AgentError('invalid_arguments', 400);
    const checkpoints = new FileCheckpoints({ db: this.db, taskId: ctx.task.id, phoneId: ctx.task.phoneId, sessionId: ctx.task.id, policy: ctx.policy });
    const tools = new MacTools({ policy: ctx.policy, mode: ctx.task.mode, cwd: ctx.task.cwd ?? ctx.policy.roots[0], web: this.web, opener: this.opener, checkpoints,toolEnabled:this.toolEnabled });
    const planRequest = () => {
      const plan = tools.plan(name, args);
      if(name==='run_command' && plan.access==='auto' && plan.readOnly && plan.sandboxed &&
          ctx.task.mode==='ask' && !args.unsandboxed && this.personalAccessEnabled(ctx.task.phoneId,ctx.task.approvalModeGrant)){
        plan.projectRead = projectReadProgram(args.command,ctx.policy,tools.cwd);
      }
      return plan;
    };
    const plan = planRequest();
    const id = 'direct';
    ctx.toolCall({ id, name, summary: plan.summary, risk: plan.risk });
    let decision;
    try{decision=await this.authorize(ctx,name,args,plan);}
    catch(error){ctx.toolResult({id,ok:false,preview:error.code??'Denied'});throw error;}
    const checked = planRequest();
    if (checked.access === 'deny' || checked.projectRead !== plan.projectRead || JSON.stringify(checked.detail) !== JSON.stringify(plan.detail) ||
        (decision.kind==='auto'&&this.decision(ctx,name,args,checked).kind!=='auto')) throw new AgentError('tool_target_changed', 409);
    ctx.checkpoint({ direct: 'started', name });
    this.assertReady(ctx,name,decision);
    const result = await tools.run(name, args, { signal: ctx.signal, plan });
    if(name==='run_command'&&decision.grant)this.assertReady(ctx,name,decision);
    ctx.toolResult({ id, ok: result.ok === true, output: result.output, preview: result.preview });
    if (result.ok !== true) throw new AgentError('tool_failed', 400, result.preview);
    ctx.checkpoint({ direct: 'completed', name });
  }
}
