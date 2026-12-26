import { AgentError } from './db.mjs';

// Display-only leases. They do not authorize any computer tool, extend a
// share, retain a snapshot, or change approval mode. Each lease belongs to the
// authenticated caller and the exact locally selected sharing epoch.
export class ComputerActivitySessions {
  constructor({ target, enabled, publish, now = Date.now, ttl = 45_000 }) {
    Object.assign(this, { target, enabled, publish, now, ttl });
    this.sessions = new Map();
    this.ended = new Map();
    this.last = '';
  }
  update(owner, body) {
    if (!body || typeof body.active !== 'boolean' || typeof body.session !== 'string' || !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(body.session) || Object.keys(body).some(k => !['session','active'].includes(k))) throw new AgentError('invalid_arguments',400,'A computer activity session requires session UUID and active boolean.');
    const key = owner + ':' + body.session.toLowerCase();
    this.prune();
    if (!body.active) {
      this.sessions.delete(key);
      // A delayed heartbeat must not recreate a finished/cancelled session.
      this.ended.set(key, this.now() + 120_000);
      while (this.ended.size > 512) this.ended.delete(this.ended.keys().next().value);
      this.prune();
      return { active: false };
    }
    if (this.ended.has(key)) return { active: false };
    if (!this.enabled()) throw new AgentError('tool_disabled',403);
    const target = this.target(owner);
    if (!target) throw new AgentError('computer_share_required',403);
    const previous = this.sessions.get(key);
    if (previous && previous.target !== target) return { active: false };
    if (!previous && (this.sessions.size >= 32 || [...this.sessions.values()].filter(s=>s.owner===owner).length >= 8)) throw new AgentError('too_many_tasks',429);
    this.sessions.set(key,{owner,target,expires:this.now()+this.ttl});
    this.prune();
    return { active: true };
  }
  prune() {
    const t = this.now();
    for (const [key,session] of this.sessions) {
      if (session.expires <= t || !this.enabled() || this.target(session.owner) !== session.target) {
        this.sessions.delete(key);
        this.ended.set(key,t+120_000);
      }
    }
    for (const [key,until] of this.ended) if (until<=t) this.ended.delete(key);
    const ids = [...this.sessions.keys()].sort();
    const signature = ids.join(',');
    if (signature !== this.last) { this.last = signature; this.publish(ids); }
  }
  clear() {
    this.sessions.clear(); this.ended.clear(); this.prune();
  }
}
