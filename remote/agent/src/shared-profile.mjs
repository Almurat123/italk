import { readFileSync, writeFileSync, renameSync, rmSync } from 'node:fs';
import path from 'node:path';
import { randomUUID } from 'node:crypto';
import { AgentError } from './db.mjs';

// The owner can enable sync from an authenticated, already-paired phone.
// Only one phone can be enrolled at a time. This channel carries
// preferences, never system grants, roots, credentials, or executable packages.
const validKey = k => typeof k === 'string' && ( /^(skill|tool)\.[A-Za-z0-9_.-]{1,120}$/.test(k) || ['pref.speakResponses','pref.autoListen','pref.reasoning','memory.enabled','memory.learnAutomatically','memory.referenceChatHistory'].includes(k));
const fail = (code='invalid_arguments', status=400) => { throw new AgentError(code,status); };
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const fresh = () => ({phoneId:null,generation:randomUUID(),memoryAllowed:false,fields:{}});
const validMemory = m => m && typeof m==='object' && Array.isArray(m.items) && Array.isArray(m.tombstones) && m.items.length<=1500 && m.tombstones.length<=3000 && Buffer.byteLength(JSON.stringify(m))<=1_200_000 && m.items.every(x=>x&&uuid.test(x.id)&&typeof x.text==='string'&&x.text.length<=1000&&Number.isSafeInteger(x.revision)&&x.revision>0&&Number.isFinite(x.updatedAt)&&Number.isFinite(x.createdAt)) && m.tombstones.every(x=>x&&uuid.test(x.id)&&Number.isSafeInteger(x.revision)&&x.revision>0&&Number.isFinite(x.deletedAt));
export class SharedProfile {
  constructor(stateDir, isPaired, toolSelection) {
    this.file=path.join(stateDir,'shared-profile.json');this.isPaired=isPaired;this.tools=toolSelection;this.state=fresh();this.memory={};this.phoneMemory=false;this.intents=new Set();
    try {
      const s=JSON.parse(readFileSync(this.file,'utf8'));
      if(s.phoneId&&isPaired(s.phoneId)&&uuid.test(s.generation)&&typeof s.memoryAllowed==='boolean'&&s.fields&&Object.entries(s.fields).every(([k,v])=>validKey(k)&&typeof v.value==='boolean'&&Number.isSafeInteger(v.revision)&&v.revision>0))this.state=s;
    } catch {}
  }
  save(next) {
    const tmp=this.file+'.'+randomUUID()+'.tmp';
    try{writeFileSync(tmp,JSON.stringify(next),{mode:0o600,flag:'wx'});renameSync(tmp,this.file);}finally{rmSync(tmp,{force:true});}
    this.state=next;
  }
  enroll(phoneId,memoryAllowed,all=false) {
    if(phoneId!==null&&(typeof phoneId!=='string'||!this.isPaired(phoneId)))fail('profile_device_unavailable',403);
    if(typeof memoryAllowed!=='boolean'||typeof all!=='boolean')fail();
    const changed=phoneId!==this.state.phoneId;
    const next=!changed?{...this.state,memoryAllowed:phoneId!==null&&memoryAllowed}:{...fresh(),phoneId,memoryAllowed:phoneId!==null&&memoryAllowed};
    if(phoneId&&phoneId!==this.state.phoneId)for(const name of this.tools.names)next.fields['tool.'+name]={value:this.tools.enabled(name),revision:1};
    // A single explicit enable enables all supported domains atomically.
    // Retain existing generations when upgrading an already enrolled device.
    if(phoneId&&all){
      next.memoryAllowed=true;
      next.content={...next.content};
      for(const domain of ['skills','history']){
        if(!next.content[domain]?.allowed)next.content[domain]={allowed:true,generation:randomUUID()};
      }
    }
    this.save(next);
    if(!next.memoryAllowed||!phoneId||changed){this.memory={};this.phoneMemory=false;}
    return this.status('mac');
  }
  revoke(phoneId) {this.intents.delete(phoneId);if(this.state.phoneId===phoneId){this.save(fresh());this.memory={};this.phoneMemory=false;}}
  authorized(actor) {return !!this.state.phoneId&&this.isPaired(this.state.phoneId)&&(actor==='mac'||actor===this.state.phoneId);}
  setPhoneIntent(actor,wanted,activate=false) {
    if(typeof wanted!=='boolean'||typeof activate!=='boolean'||!this.isPaired(actor))fail();
    if(!wanted){
      // Stop the sync relationship, not the device pairing or either local store.
      this.revoke(actor);
      return this.status(actor);
    }
    if(activate){
      // Do not let a different paired phone silently replace the current
      // personal profile. A periodic refresh is not an enable action.
      if(this.authorized('mac')&&!this.authorized(actor))fail('profile_already_enrolled',409);
      if(!this.status(actor).allAllowed)this.enroll(actor,true,true);
    }
    if(!this.authorized(actor))return this.status(actor);
    this.phoneMemory=this.status(actor).allAllowed;
    if(!this.phoneMemory)this.memory={};
    return this.status(actor);
  }
  status(actor) {
    const pending=actor==='mac'?{pendingPhoneIds:[...this.intents].filter(id=>this.isPaired(id))}:{};
    if(!this.authorized(actor))return {enabled:false,allAllowed:false,memoryAllowed:false,memoryActive:false,fields:{},conflicts:[],...pending};
    return {enabled:true,allAllowed:this.state.memoryAllowed&&['skills','history'].every(d=>this.state.content?.[d]?.allowed===true),phoneId:this.state.phoneId,generation:this.state.generation,memoryAllowed:this.state.memoryAllowed,memoryActive:this.state.memoryAllowed&&this.phoneMemory,fields:this.state.fields,conflicts:[],...pending};
  }
  enabled(key,fallback=true) {return this.authorized('mac')?(this.state.fields[key]?.value??fallback):fallback;}
  localTool(name,on) {
    if(!this.authorized('mac'))return;
    const key='tool.'+name,prev=this.state.fields[key];
    if(prev?.value===on)return;
    this.save({...this.state,fields:{...this.state.fields,[key]:{value:on,revision:(prev?.revision??0)+1}}});
  }
  exchange(actor,body) {
    if(!this.authorized(actor))fail('profile_not_enrolled',403);
    if(!body||body.generation!==this.state.generation)fail('profile_generation_changed',409);
    const changes=body.changes??[];
    if(!Array.isArray(changes)||changes.length>1600||new Set(changes.map(c=>c?.key)).size!==changes.length||changes.some(c=>!c||!validKey(c.key)||typeof c.value!=='boolean'||!Number.isSafeInteger(c.base)||c.base<0))fail();
    const requested=body.memoryRequested===true;
    const role=actor==='mac'?'mac':'phone';
    if(body.memory!==undefined&&body.memory!==null&&(!this.state.memoryAllowed||!requested||!validMemory(body.memory)))fail('profile_memory_not_allowed',403);
    const next={...this.state,fields:{...this.state.fields}},conflicts=[];
    for(const c of changes){
      const prev=next.fields[c.key], rev=prev?.revision??0;
      if(prev?.value===c.value)continue;
      if(c.base!==rev){conflicts.push(c.key);continue;}
      next.fields[c.key]={value:c.value,revision:rev+1};
    }
    if(Object.keys(next.fields).length>2400)fail('profile_too_large',413);
    // Keep actual Mac Agent switches consistent even after a device unpairs.
    for(const [k,v] of Object.entries(next.fields))if(k.startsWith('tool.')&&this.tools.names.has(k.slice(5))&&this.tools.enabled(k.slice(5))!==v.value)this.tools.set(k.slice(5),v.value);
    if(changes.length)this.save(next);
    if(role==='phone')this.phoneMemory=requested&&this.state.memoryAllowed;
    if(!this.state.memoryAllowed||!this.phoneMemory)this.memory={};
    if(this.state.memoryAllowed&&this.phoneMemory&&requested&&body.memory)this.memory[role]=body.memory;
    return {...this.status(actor),conflicts,...(requested&&this.state.memoryAllowed&&this.phoneMemory&&this.memory[role==='mac'?'phone':'mac']?{peerMemory:this.memory[role==='mac'?'phone':'mac']}:{})};
  }
}
