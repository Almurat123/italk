#!/usr/bin/env node
// Builds the signed, preconfigured agent distribution (native bridge, no models) with its checksum. Run on the release Mac.
//   node scripts/package-mac-companion.mjs            → server/public/mac/italk-agent.tgz (+ .sha256, version.json)
import { execFileSync, spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdirSync, mkdtempSync, readFileSync, writeFileSync, cpSync, rmSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const agent = path.join(root, 'remote', 'agent');
const out = path.join(root, 'server', 'public', 'mac');
const version = readFileSync(path.join(agent, 'src', 'version.mjs'), 'utf8').match(/'([^']+)'/)[1];

const stage = mkdtempSync(path.join(tmpdir(), 'italk-pack-'));
try {
  for (const entry of ['package.json', 'bin', 'src', 'skills']) cpSync(path.join(agent, entry), path.join(stage, entry), { recursive: true });
  // Use the signed helper from the same verified Desktop release, not an
  // unsigned source-tree binary or an unprepared runtime download.
  const release=path.join(root,'build','dd-codex','desktop-release','iTalk Desktop.app','Contents','Resources','agent','bin','italk-iroh-bridge');
  const binary=process.env.ITALK_NATIVE_BRIDGE_ARM64 || release;
  if(process.platform!=='darwin'||!existsSync(binary))throw Error('Build the signed Desktop release first (Apple Silicon native bridge required).');
  for(const [arch,file] of [['arm64',binary],['x64',process.env.ITALK_NATIVE_BRIDGE_X64]]){
    if(!file)continue;
    execFileSync('/usr/bin/codesign',['--verify','--strict',file],{stdio:'inherit'});
    // codesign displays metadata on stderr; require the actual release identity.
    const desc=spawnSync('/usr/bin/codesign',['-dv','--verbose=2',file],{encoding:'utf8'});
    if(desc.status!==0||!/^Authority=Apple Development:/m.test(desc.stderr))throw Error('native bridge must use the release signing identity');
    const archs=execFileSync('/usr/bin/lipo',['-archs',file],{encoding:'utf8'}).trim().split(/\s+/);
    if(!archs.includes(arch==='arm64'?'arm64':'x86_64'))throw Error('native bridge architecture mismatch');
    cpSync(file,path.join(stage,'bin','italk-iroh-bridge-'+arch));
  }
  // Use the locked production dependency tree; the agent imports its protocol
  // and relay libraries at startup, including when Relay is disabled.
  cpSync(path.join(agent,'package-lock.json'),path.join(stage,'package-lock.json'));
  execFileSync('npm',['ci','--omit=dev','--ignore-scripts','--no-audit','--no-fund'],{cwd:stage,stdio:'inherit'});
  writeFileSync(path.join(stage, 'VERSION'), version + '\n');
  mkdirSync(out, { recursive: true });
  const file = path.join(out, 'italk-agent.tgz');
  execFileSync('tar', ['-czf', file, '--no-xattrs', '-C', stage, '.'], { env: { ...process.env, COPYFILE_DISABLE: '1' } });
  const sha = createHash('sha256').update(readFileSync(file)).digest('hex');
  writeFileSync(`${file}.sha256`, `${sha}\n`);
  writeFileSync(path.join(out, 'version.json'), JSON.stringify({ version, sha256: sha, nativeBridgeArchitectures:process.env.ITALK_NATIVE_BRIDGE_X64?['arm64','x64']:['arm64'], builtAt: new Date().toISOString() }, null, 2) + '\n');
  console.log(`packaged ${file}  ${(readFileSync(file).length / 1024).toFixed(0)} KB  v${version}  sha256 ${sha.slice(0, 12)}…`);
} finally { rmSync(stage, { recursive: true, force: true }); }
