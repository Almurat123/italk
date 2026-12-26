// IT-1222-SOLO (apps/iOS/PhoneControl.swift). Reproduce only the pinned
// device library from Mobile Dive's Tools/prepare.sh. No account or model SDK.
import { execFileSync as exec } from 'node:child_process';
import { createHash } from 'node:crypto';
import fs from 'node:fs';
import { resolve } from 'node:path';
const rev = 'ca2f037f194a13f944d14a04ac4c5ce47e7e67c9';
const digest = '98c733f48e4f572c15641ed484fcbe3ff6213a1bd892fb6100338af8bcfca3e2';
const root = resolve(import.meta.dirname, '..');
const cache = resolve(root, 'build/dd-codex/SourcePackages/artifacts/mobile-dive-' + rev.slice(0,9));
fs.mkdirSync(cache,{recursive:true});
process.chdir(cache);
function run(command,...args) { exec(command,args,{stdio:'inherit'}); }
if (!fs.existsSync('source.tar.gz')) {
  run('curl','--proto','=https','--proto-redir','=https','-fsSL','--max-time','180',
    'https://codeload.github.com/PallavAg/mobile-dive/tar.gz/'+rev,'-o','source.tar.gz');
}
if (createHash('sha256').update(fs.readFileSync('source.tar.gz')).digest('hex') !== digest) throw Error('Mobile Dive source mismatch');
run('tar','-xzf','source.tar.gz','--strip-components=1');
fs.cpSync('iOS/Vendor','engine',{recursive:true});
const crate = 'engine/RoamRun/RoamRunDevice';
const read = path => fs.readFileSync(path,'utf8');
const write = (path,body) => {
  if (!fs.existsSync(path) || read(path)!==body) fs.writeFileSync(path,body);
};
write(crate+'/Cargo.toml',read('iOS/Vendor/RoamRun/RoamRunDevice/Cargo.toml')
  .replace('[dependencies]', '[dependencies]\nictl-ax = { path = "../../Context" }\nsha2 = "0.10"')
  .replace(/^(idevice = \{ version.*?features = \[)/m,'$1"cryptexd", "mobile_image_mounter", '));
fs.copyFileSync('iOS/Vendor/Context/DiveFlight.lock',crate+'/Cargo.lock');
const modules = ['Names','Context','Screen','Pair','Image','Reach'];
for (const n of modules) fs.copyFileSync('iOS/Native/'+n+'.rs',crate+'/src/'+n+'.rs');
write(crate+'/src/Context.rs',read('iOS/Native/Context.rs')+'\n'+read(root+'/apps/PhoneKit/Snapshot.rs'));
// Include visibility and control state in the pinned walk, but no text input contents.
const tree='engine/Context/src/tree.rs';
write(tree, read('iOS/Vendor/Context/src/tree.rs').replace('WALK: [i64; 8] = [',
  'WALK: [i64; 12] = [ENABLED as i64, VISIBLE as i64, IS_REMOTE as i64, SELECTED as i64,')
  // Unlike a tree dump, an input target needs affirmative evidence of both.
  .replace('enabled: true, visible: true,', 'enabled: false, visible: false,')
  .replace('pub focused: bool,','pub focused: bool,\n    pub verified_blank: bool,')
  .replace('attr::VALUE => e.value = text(Some(v)),','attr::VALUE => e.verified_blank = matches!(v, Obj::Str(s) if s.is_empty()),'));
write('engine/Context/src/session.rs',read('iOS/Vendor/Context/src/session.rs').replace(
  'async fn walk_report_attrs(', 'pub async fn walk_report_attrs('));
write(crate+'/src/lib.rs',read('iOS/Vendor/RoamRun/RoamRunDevice/src/lib.rs')+'\n'+
  modules.map(n=>'#[path="'+n+'.rs"] mod flight_'+n.toLowerCase()+';').join('\n')+'\n');
fs.mkdirSync('include',{recursive:true});
for (const n of ['Context','Pair','Image','Reach']) fs.copyFileSync('iOS/Native/'+n+'.h','include/'+n+'.h');
fs.copyFileSync(crate+'/include/roamrun_device.h','include/roamrun_device.h');
write('include/Context.h', read('iOS/Native/Context.h')+'\nchar *italk_controls(FlightContext *, int64_t);\n');
fs.mkdirSync('swift',{recursive:true});
for(const n of ['SelfPair','RecoveryTunnel','FlightFault','FlightAssets','FlightPort','FlightOpening']) {
  // Apache-2.0 upstream files are staged locally with iTalk naming and C module imports.
  write('swift/'+n+'.swift','// Adapted for iTalk from Mobile Dive, Apache-2.0\nimport PhoneNative\n'+
    read('iOS/App/'+n+'.swift').replaceAll('Mobile Dive','iTalk').replaceAll('io.github.pallavag.skydive.live','com.italk.assistant'));
}
write('swift/Notices.txt', ['NOTICE','LICENSE','iOS/App/THIRD-PARTY-LICENSES.txt','iOS/App/RoamRun-LICENSE.txt','iOS/App/iphone-control-LICENSE.txt','iOS/App/Context-LICENSE.txt'].map(read).join('\n'));
write('include/module.modulemap','module PhoneNative {\n header "roamrun_device.h"\n header "Pair.h"\n header "Image.h"\n header "Reach.h"\n header "Context.h"\n export *\n}\n');
process.env.PATH = process.env.HOME+'/.cargo/bin:'+process.env.PATH;
process.env.CARGO_TARGET_DIR = cache+'/runtime';
process.env.IPHONEOS_DEPLOYMENT_TARGET = '26.0';
process.chdir(crate);
run('cargo','build','--locked','--release','--target','aarch64-apple-ios');
