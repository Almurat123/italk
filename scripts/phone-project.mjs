// IT-1222-SOLO (apps/iOS/PhoneControl.swift). Produce a device-only variant
// from the current project. Never mutate the user's Xcode project or profiles.
import fs from 'node:fs';
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { resolve } from 'node:path';
process.chdir(resolve(import.meta.dirname,'..'));
if (process.argv.length !== 2) throw Error('iTalk embeds its own route. No variant argument is supported.');
const base = 'iTalk.xcodeproj', out = 'iTalkPhone.xcodeproj';
const dir = 'build/dd-codex/SourcePackages/artifacts/mobile-dive-ca2f037f1';
function read(path) { return JSON.parse(execFileSync('plutil',['-convert','json','-o','-',path])); }
function save(path,data) {
  fs.writeFileSync(path,execFileSync('plutil',['-convert','xml1','-o','-','-'],{input:JSON.stringify(data),maxBuffer:4000000}));
}
const p=read(base+'/project.pbxproj'), objects=p.objects;
const root=objects[p.rootObject], targetID=root.targets.find(t=>objects[t].name==='iTalk'), host=objects[targetID];
function put(name,value) {
  const key=createHash('sha256').update('IT-1222-SOLO:'+name).digest('hex').slice(0,24).toUpperCase();
  objects[key]=value;return key;
}
function file(path,type='sourcecode.swift') {
  const fileRef=put(path,{isa:'PBXFileReference',lastKnownFileType:type,path,sourceTree:'SOURCE_ROOT'});
  objects[root.mainGroup].children.push(fileRef);
  return put('build:'+path,{isa:'PBXBuildFile',fileRef});
}
const phase=isa=>host.buildPhases.map(x=>objects[x]).find(x=>x.isa===isa);
phase('PBXResourcesBuildPhase').files.push(file(dir+'/swift/Notices.txt','text'));
const info=read('config/iTalk-Info.plist');
info.NSBonjourServices=[...new Set([...(info.NSBonjourServices||[]),'_remotepairing-pairable-host._tcp','_remotepairing._tcp'])];
info.BGTaskSchedulerPermittedIdentifiers.push('$(PRODUCT_BUNDLE_IDENTIFIER).pairing.*');
info.UIBackgroundModes.push('screen-capture');
info.NSLocalNetworkUsageDescription='配对这台 iPhone、连接本机开发服务，或与已配对的电脑通信。';
save(dir+'/Solo.plist',info);
const ent=read('config/iTalk.entitlements');
const routeEnt=read(dir+'/iOS/Flight.entitlements');
save(dir+'/Solo.entitlements',{...ent,...routeEnt});
for (const key of objects[host.buildConfigurationList].buildConfigurations) {
  const cfg=objects[key], s=cfg.buildSettings;
  s.IPHONEOS_DEPLOYMENT_TARGET='27.0';
  s.INFOPLIST_FILE=dir+'/Solo.plist'; s.CODE_SIGN_ENTITLEMENTS=dir+'/Solo.entitlements';
  s['OTHER_SWIFT_FLAGS[sdk=iphoneos*]']='$(inherited) -DITALK_SOLO -I "$(SRCROOT)/'+dir+'/include"';
  s['OTHER_LDFLAGS[sdk=iphoneos*]']='$(inherited) "$(SRCROOT)/'+dir+'/include/libPhoneKit.a" "$(SRCROOT)/'+dir+'/runtime/aarch64-apple-ios/release/libroamrun_device.a" -framework NetworkExtension -framework SystemConfiguration -framework Security -liconv -lz';
}
{
  const name='iTalkRoute';
  save(dir+'/Route.plist',{CFBundleIdentifier:'$(PRODUCT_BUNDLE_IDENTIFIER)',CFBundleName:name,CFBundleDisplayName:'iTalk 本机连接',
    CFBundleShortVersionString:'$(MARKETING_VERSION)',CFBundleVersion:'$(CURRENT_PROJECT_VERSION)',
    CFBundleExecutable:'$(EXECUTABLE_NAME)',CFBundlePackageType:'XPC!',CFBundleInfoDictionaryVersion:'6.0',
    NSExtension:{NSExtensionPointIdentifier:'com.apple.networkextension.packet-tunnel',NSExtensionPrincipalClass:'$(PRODUCT_MODULE_NAME).PacketTunnelProvider'}});
  const product=put('route-product',{isa:'PBXFileReference',explicitFileType:'wrapper.app-extension',path:name+'.appex',sourceTree:'BUILT_PRODUCTS_DIR'});
  objects[root.productRefGroup].children.push(product);
  const buildConfigurations=['Debug','Release'].map(config=>put('route-'+config,{isa:'XCBuildConfiguration',name:config,buildSettings:{
    PRODUCT_NAME:name,PRODUCT_BUNDLE_IDENTIFIER:'com.italk.assistant.route',SDKROOT:'iphoneos',SUPPORTED_PLATFORMS:'iphoneos',
    IPHONEOS_DEPLOYMENT_TARGET:'27.0',SWIFT_VERSION:'5.0',SWIFT_STRICT_CONCURRENCY:'minimal',SWIFT_ACTIVE_COMPILATION_CONDITIONS:'DIVE_FLIGHT',
    TARGETED_DEVICE_FAMILY:'1',CODE_SIGN_ENTITLEMENTS:dir+'/iOS/Flight.entitlements',INFOPLIST_FILE:dir+'/Route.plist',
    APPLICATION_EXTENSION_API_ONLY:'YES',SKIP_INSTALL:'YES',GENERATE_INFOPLIST_FILE:'NO'}}));
  const buildConfigurationList=put('route-configs',{isa:'XCConfigurationList',buildConfigurations,defaultConfigurationName:'Debug',defaultConfigurationIsVisible:'0'});
  const sources=put('route-sources',{isa:'PBXSourcesBuildPhase',buildActionMask:'2147483647',runOnlyForDeploymentPostprocessing:'0',
    files:['RecoveryRoute','PacketTunnelProvider'].map(f=>file(dir+'/iOS/Route/'+f+'.swift'))});
  const route=put('route',{isa:'PBXNativeTarget',name,productName:name,productType:'com.apple.product-type.app-extension',
    productReference:product,buildConfigurationList,buildPhases:[sources],dependencies:[],buildRules:[]});
  root.targets.push(route);
  const proxy=put('route-proxy',{isa:'PBXContainerItemProxy',containerPortal:p.rootObject,proxyType:'1',remoteGlobalIDString:route,remoteInfo:name});
  host.dependencies.push(put('route-dep',{isa:'PBXTargetDependency',target:route,targetProxy:proxy}));
  const embeddedFile=put('route-embed',{isa:'PBXBuildFile',fileRef:product,settings:{ATTRIBUTES:['RemoveHeadersOnCopy']}});
  host.buildPhases.map(x=>objects[x]).find(x=>x.isa==='PBXCopyFilesBuildPhase'&&x.dstSubfolderSpec==='13').files.push(embeddedFile);
}
fs.mkdirSync(out+'/xcshareddata/xcschemes',{recursive:true});
save(out+'/project.pbxproj',p);
const scheme='/xcshareddata/xcschemes/iTalk.xcscheme';
fs.writeFileSync(out+scheme,fs.readFileSync(base+scheme,'utf8').replaceAll('container:'+base,'container:'+out));
const resolved='/project.xcworkspace/xcshareddata/swiftpm/Package.resolved';
fs.mkdirSync(out+'/project.xcworkspace/xcshareddata/swiftpm',{recursive:true});
fs.copyFileSync(base+resolved,out+resolved);
