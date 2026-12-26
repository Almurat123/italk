import { readFileSync, writeFileSync, renameSync, rmSync } from 'node:fs';
import path from 'node:path';
import { randomUUID } from 'node:crypto';

// Owner-private control socket writes this file. Model and paired-device
// requests can only read the effective policy, never modify it.
export class ToolSelection {
  constructor(stateDir, names) {
    this.file=path.join(stateDir,'desktop-tools.json');
    this.names=new Set(names);
    this.disabled=new Set();
    try {
      const value=JSON.parse(readFileSync(this.file,'utf8'));
      if(!Array.isArray(value)||value.some(n=>typeof n!=='string'))throw new Error('invalid policy');
      this.disabled=new Set(value.filter(n=>this.names.has(n)));
    }catch(error){
      if(error.code!=='ENOENT')this.disabled=new Set(this.names);
    }
  }
  enabled(name){return !this.disabled.has(name);}
  set(name,on){
    if(!this.names.has(name)||typeof on!=='boolean')throw new Error('invalid tool selection');
    const next=new Set(this.disabled);
    if(on)next.delete(name);else next.add(name);
    const tmp=this.file+'.'+randomUUID()+'.tmp';
    try{writeFileSync(tmp,JSON.stringify([...next].sort()),{mode:0o600,flag:'wx'});renameSync(tmp,this.file);}
    finally{rmSync(tmp,{force:true});}
    this.disabled=next;
  }
}
