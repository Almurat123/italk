import {readFileSync,writeFileSync,renameSync,rmSync} from 'node:fs';
import {spawn} from 'node:child_process';
import path from 'node:path';

// This is an opt-in, AC-only idle availability lease, independent of task
// leases. It does not wake a sleeping/closed Mac or change system settings.
export class PersonalNode {
  constructor(stateDir,{platform=process.platform,launch=spawn,pid=process.pid}={}) {
    Object.assign(this,{file:path.join(stateDir,'personal-node.json'),platform,launch,pid});
    this.enabled=false;this.child=null;this.assertionRunning=false;this.closed=false;
    try{this.enabled=JSON.parse(readFileSync(this.file,'utf8')).enabled===true}catch{}
  }
  status(){return {enabled:this.enabled, supported:this.platform==='darwin', assertionRunning:this.assertionRunning,powerPolicy:'ac_only'};}
  set(enabled){
    if(typeof enabled!=='boolean')throw new TypeError('enabled must be boolean');
    const temp=this.file+'.tmp';
    try{writeFileSync(temp,JSON.stringify({enabled}),{mode:0o600});renameSync(temp,this.file)}finally{rmSync(temp,{force:true})}
    this.enabled=enabled;this.reconcile();return this.status();
  }
  reconcile(){
    if(this.closed||!this.enabled||this.platform!=='darwin'){
      const child=this.child;this.child=null;this.assertionRunning=false;child?.kill();return;
    }
    if(this.child)return;
    let child;
    try{child=this.launch('/usr/bin/caffeinate',['-s','-w',String(this.pid)],{stdio:'ignore'})}catch{return}
    this.child=child;
    child.on('spawn',()=>{if(this.child===child)this.assertionRunning=true});
    const ended=()=>{if(this.child===child){this.child=null;this.assertionRunning=false}};
    child.on('error',ended);child.on('exit',ended);child.unref();
  }
  close(){this.closed=true;this.reconcile()}
}
