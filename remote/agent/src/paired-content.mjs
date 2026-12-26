import { randomUUID, createHash } from 'node:crypto';
import { AgentError } from './db.mjs';

const domains = new Set(['skills','history']);
const fail = (code='invalid_arguments',status=400) => { throw new AgentError(code,status); };
const validID = (domain,id) => typeof id==='string' && (domain==='skills' ? /^market-[0-9a-f]{24}$/.test(id) : /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(id));
const limit = domain => 12_000_000;
const hash = data => createHash('sha256').update(data).digest('hex');

// The relay is local to the paired computer. It stores opaque validated
// snapshots; records are not model tools and are never put into task logs.
// CAS prevents concurrent edits or stale deletes silently overwriting content.
export class PairedContent {
  constructor(db,profile) {
    this.db=db; this.profile=profile; this.requests=new Map();
    db.exec(`CREATE TABLE IF NOT EXISTS paired_content(
      generation TEXT NOT NULL, domain TEXT NOT NULL, id TEXT NOT NULL,
      revision INTEGER NOT NULL, digest TEXT, payload BLOB, updated_at INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY(generation,domain,id));`);
    if(!db.prepare('PRAGMA table_info(paired_content)').all().some(c=>c.name==='updated_at'))
      db.exec('ALTER TABLE paired_content ADD COLUMN updated_at INTEGER NOT NULL DEFAULT 0');
    this.prune();
  }
  prune() {
    const current=Object.values(this.profile.state.content??{}).filter(x=>x?.allowed).map(x=>x.generation);
    for(const r of this.db.prepare('SELECT DISTINCT generation FROM paired_content').all())if(!current.includes(r.generation))this.db.prepare('DELETE FROM paired_content WHERE generation=?').run(r.generation);
  }
  configure(domain,allowed) {
    if(!domains.has(domain)||typeof allowed!=='boolean'||!this.profile.authorized('mac'))fail('profile_not_enrolled',403);
    const old=this.profile.state.content?.[domain];
    if(old?.allowed!==allowed){
      this.profile.save({...this.profile.state,content:{...this.profile.state.content,[domain]:{allowed,generation:randomUUID()}}});
      this.requests.delete(domain);this.prune();
    }
    return this.status('mac',domain);
  }
  request(actor,domain,wanted) {
    if(!domains.has(domain)||typeof wanted!=='boolean'||!this.profile.authorized(actor)||actor==='mac')fail('profile_not_enrolled',403);
    this.requests.set(domain,{phoneId:actor,generation:this.profile.state.generation,wanted});
    return this.status(actor,domain);
  }
  status(actor,domain) {
    if(!domains.has(domain)||!this.profile.authorized(actor))return {allowed:false,active:false};
    const c=this.profile.state.content?.[domain],r=this.requests.get(domain);
    return {allowed:c?.allowed===true,active:c?.allowed===true&&r?.wanted===true&&r.phoneId===this.profile.state.phoneId&&r.generation===this.profile.state.generation,generation:c?.generation};
  }
  require(actor,domain,generation) {
    const s=this.status(actor,domain);
    if(!s.active||s.generation!==generation)fail('content_sync_not_enabled',403);
    return s.generation;
  }
  list(actor,domain,generation) {
    const g=this.require(actor,domain,generation);
    return {records:this.db.prepare('SELECT id,revision,digest FROM paired_content WHERE generation=? AND domain=? ORDER BY updated_at DESC,id').all(g,domain)};
  }
  get(actor,domain,generation,id) {
    const g=this.require(actor,domain,generation);
    if(!validID(domain,id))fail();
    const row=this.db.prepare('SELECT revision,digest,payload FROM paired_content WHERE generation=? AND domain=? AND id=?').get(g,domain,id);
    if(!row)fail('content_not_found',404);
    return {id,revision:row.revision,digest:row.digest,payload:row.payload==null?null:Buffer.from(row.payload).toString('base64')};
  }
  put(actor,domain,body) {
    const g=this.require(actor,domain,body?.generation);
    const {id,base,payload}=body??{};
    if(!validID(domain,id)||!Number.isSafeInteger(base)||base<0||!(payload===null||typeof payload==='string'))fail();
    const prior=this.db.prepare('SELECT revision,digest FROM paired_content WHERE generation=? AND domain=? AND id=?').get(g,domain,id);
    if(payload!==null && (payload.length>Math.ceil(limit(domain)/3)*4||payload.length%4!==0||!/^[A-Za-z0-9+/]*={0,2}$/.test(payload)))fail('content_too_large',413);
    const bytes=payload===null?null:Buffer.from(payload,'base64');
    if(bytes && bytes.length>limit(domain))fail('content_too_large',413);
    const digest=bytes?hash(bytes):null;
    if(prior&&prior.digest===digest)return {id,revision:prior.revision,digest};
    if((prior?.revision??0)!==base)fail('content_revision_conflict',409);
    if(!prior&&this.db.prepare('SELECT count(*) AS n FROM paired_content WHERE generation=? AND domain=?').get(g,domain).n>=5000)fail('content_limit',413);
    const total=this.db.prepare('SELECT COALESCE(sum(length(payload)),0) AS n FROM paired_content WHERE generation=? AND domain=? AND id<>?').get(g,domain,id).n;
    if(total+(bytes?.length??0)>256_000_000)fail('content_limit',413);
    const revision=base+1;
    this.db.prepare('INSERT INTO paired_content(generation,domain,id,revision,digest,payload,updated_at) VALUES(?,?,?,?,?,?,?) ON CONFLICT(generation,domain,id) DO UPDATE SET revision=excluded.revision,digest=excluded.digest,payload=excluded.payload,updated_at=excluded.updated_at').run(g,domain,id,revision,digest,bytes,Date.now());
    return {id,revision,digest};
  }
  dispatch(actor,domain,op,body={}) {
    switch(op){
      case 'status':return this.status(actor,domain);
      case 'request':return this.request(actor,domain,body.wanted);
      case 'configure':if(actor!=='mac')fail('content_forbidden',403);return this.configure(domain,body.allowed);
      case 'list':return this.list(actor,domain,body.generation);
      case 'get':return this.get(actor,domain,body.generation,body.id);
      case 'put':return this.put(actor,domain,body);
      default:fail();
    }
  }
}
