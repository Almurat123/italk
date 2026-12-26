import { readFileSync } from 'node:fs';

// Release-owned configuration, not a remote/model-controlled setting. An empty
// manifest is deliberate until a provider is contracted and its network,
// privacy, region, terms and iTalk wire protocol are independently verified.
export function validateManagedRelay(value) {
  if (value?.schema !== 1 || !value.service) return null;
  const { origin, provider, region, protocol } = value.service;
  if (region !== 'CN' || protocol !== 'italk-relay-v1' || typeof provider !== 'string' || !provider.trim() || provider.length > 80 || typeof origin !== 'string' || origin.length > 300) return null;
  try {
    const url = new URL(origin);
    if (url.protocol !== 'https:' || url.username || url.password || url.search || url.hash || url.pathname !== '/') return null;
    return { origin: url.origin, provider: provider.trim(), region, protocol };
  } catch { return null; }
}

export function loadManagedRelay() {
  try { return validateManagedRelay(JSON.parse(readFileSync(new URL('./managed-relay.json', import.meta.url), 'utf8'))); }
  catch { return null; }
}
