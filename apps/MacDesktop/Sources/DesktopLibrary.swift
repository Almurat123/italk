import Foundation
import SwiftUI
import AppKit
import AgentRuntime
import MLXProvider
import Metal
import NeuralSpeech
import AssistantCore

// The phone catalog is not mutated: these additional artifacts are packaged only with Mac.
enum DesktopCatalog {
    private static func load(_ name:String)->[ModelArtifact] {
        Bundle.main.url(forResource:name,withExtension:"json")
            .flatMap{try? Data(contentsOf:$0)}
            .flatMap{try? AgentCoding.decoder().decode(ModelManifest.self,from:$0)}?.artifacts ?? []
    }
    struct Details:Decodable {
        let id:String
        let desktopCategory:String?
        let desktopEngine:String?
        let desktopFamily:String?
        let desktopQuant:String?
        let desktopRecipe:DesktopMediaRecipe?
    }
    private struct DetailManifest:Decodable { let artifacts:[Details] }
    static let expanded=load("desktop-expanded-model-manifest")
    static let media=load("desktop-media-model-manifest")
    static let gguf=load("desktop-gguf-model-manifest")
    static let details:[String:Details] = {
        var all:[String:Details]=[:]
        for name in ["desktop-expanded-model-manifest","desktop-media-model-manifest","desktop-gguf-model-manifest"] {
            guard let u=Bundle.main.url(forResource:name,withExtension:"json"),let data=try? Data(contentsOf:u),let m=try? JSONDecoder().decode(DetailManifest.self,from:data) else{continue}
            for a in m.artifacts {all[a.id]=a}
        }
        return all
    }()
    // Hide incompatible MLX media downloads from discovery; preserve any existing data.
    static let current = load("desktop-model-manifest")+expanded.filter{!["image","video"].contains(details[$0.id]?.desktopCategory ?? "")}+media+gguf
    static func engine(_ a:ModelArtifact)->String { details[a.id]?.desktopEngine ?? (a.role == .speechSynthesis ? "neural":"native") }
    static func backend(_ a:ModelArtifact)->String {engine(a)=="gguf" ? "gguf":"mlx"}
    static func mediaRecipe(_ a:ModelArtifact)->DesktopMediaRecipe? { details[a.id]?.desktopRecipe }
    static func category(_ a:ModelArtifact)->String {
        details[a.id]?.desktopCategory ?? (a.role == .visionModel ? "vision":a.role == .speechSynthesis ? "speech":"chat")
    }
    static func downloadOnly(_ a:ModelArtifact)->Bool { details[a.id]?.desktopEngine=="download" }
    static func quant(_ a:ModelArtifact)->String {
        if let q=details[a.id]?.desktopQuant{return q}
        if a.role == .speechSynthesis{return "ONNX"}
        return a.id.contains("4bit") || a.id.contains("4-bit") ? "4-bit":""
    }
    static func family(_ a:ModelArtifact)->String {
        if let f=details[a.id]?.desktopFamily{return f}
        if a.id.hasPrefix("nanbeige4.3"){return "Nanbeige4.3 3B"}
        if a.id.hasPrefix("deepseek-v4"){return "DeepSeek V4 Pro 蒸馏 9B"}
        if a.id.hasPrefix("mimo-v2.6"){return "MiMo V2.6 蒸馏 9B"}
        if a.id.hasPrefix("qwen3.8"){return "Qwen3.8 27B"}
        return a.displayName.replacingOccurrences(of:"（4-bit）",with:"").trimmingCharacters(in:.whitespaces)
    }
    static let legacy = ModelCatalog.all + load("desktop-legacy-model-manifest")
    static let artifacts: [ModelArtifact] = {
        var seen=Set<String>()
        return (current + ModelCatalog.vision + ModelCatalog.speech + expanded + legacy).filter{seen.insert($0.id).inserted}
    }()
    private static let currentIDs=Set(current.map(\.id))
    static func isCurrent(_ a:ModelArtifact)->Bool {
        a.role == .speechSynthesis || a.role == .visionModel || currentIDs.contains(a.id)
    }
    private static let byID=Dictionary(uniqueKeysWithValues:artifacts.map{($0.id,$0)})
    static func artifact(_ id: String) -> ModelArtifact? { byID[id] }
    struct RowMetadata {
        let family:String
        let category:String
        let quant:String
        let engine:String
        let bytes:Int64
        let sizeLabel:String
    }
    static let rowMetadata:[String:RowMetadata]=Dictionary(uniqueKeysWithValues:artifacts.map{a in
        let bytes=a.totalBytes
        return (a.id,RowMetadata(family:family(a),category:category(a),quant:quant(a),engine:engine(a),bytes:bytes,sizeLabel:ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file)))
    })
    static let sortedArtifacts=artifacts.sorted{a,b in
        let x=rowMetadata[a.id]!,y=rowMetadata[b.id]!
        if x.family != y.family{return x.family.localizedStandardCompare(y.family) == .orderedAscending}
        if x.bytes != y.bytes{return x.bytes<y.bytes}
        return a.id<b.id
    }
    static let discoverable=sortedArtifacts.filter(isCurrent)
    static let byCategory=Dictionary(grouping:discoverable,by:category)
    static var languages: [ModelArtifact] { artifacts.filter { category($0) == "chat" && !downloadOnly($0) } }
}

private final class DesktopDownloadProgressGate: @unchecked Sendable {
    private let lock=NSLock()
    private var last:TimeInterval=0
    private var stream=""
    func allows(_ event:DownloadState)->Bool{
        lock.lock();defer{lock.unlock()}
        guard case .downloading(let file,let fraction,let source)=event else{stream="";last=0;return true}
        let key=file+"|"+source,now=ProcessInfo.processInfo.systemUptime
        guard key != stream || now-last>=0.25 || fraction>=1 else{return false}
        stream=key;last=now;return true
    }
}

@MainActor final class DesktopLibrary: ObservableObject {
    enum Status: Equatable {
        case missing(Int64), downloading(Double, String, Double?), verifying, installed, failed(String, Int64)
    }
    let root: URL
    let disk: ModelStore?
    @Published private(set) var states: [String: Status] = [:]
    @Published private(set) var fits:[String:String]=[:]
    @Published private(set) var ggufReady=false
    @Published private(set) var diffusionReady=false
    private var refreshInFlight=false
    private var didScan=false
    @Published private(set) var visionID: String?
    @Published private(set) var speechID: String
    @Published var voiceID: String
    @Published private(set) var issue: String?
    @Published private(set) var mediaBusy=false
    @Published private(set) var linkedDirectories:[String:String]=[:]
    @Published private(set) var discoveredModels:[LocalModelDiscovery.Match]=[]
    @Published private(set) var discoveringModels=false
    /// Explicitly selected directories only. True means automatically associate verified models.
    @Published private(set) var discoveryDirectories:[String:Bool]=[:]
    private var automaticAssociationAttempts=Set<String>()
    @Published var domesticOnly:Bool=true {didSet{defaults.set(domesticOnly,forKey:"italk.desktop.domesticOnly")}}
    private let defaults: UserDefaults
    private var jobs: [String: Task<Void, Never>] = [:]
    private var samples: [String: (Double, TimeInterval, Double?)] = [:]
    private var providers: [String: any ModelProvider] = [:]
    private var voiceProvider: SherpaOnnxSpeaker?
    private var bundledVoiceChecked=false
    private var bundledVoiceAvailable=false
    var onChanged: (() -> Void)?

    init(root: URL, defaults: UserDefaults = desktopNativePreferences()) {
        self.root = root; self.defaults = defaults
        domesticOnly=defaults.object(forKey:"italk.desktop.domesticOnly") as? Bool ?? true
        discoveryDirectories=defaults.dictionary(forKey:"italk.desktop.discoveryDirectories") as? [String:Bool] ?? [:]
        disk = try? ModelStore(root: root)
        visionID = defaults.string(forKey:"italk.desktop.visionModel")
        speechID = defaults.string(forKey:"italk.desktop.speechModel") ?? "vits-melo-tts-zh-en"
        voiceID = defaults.string(forKey:"italk.desktop.voiceID") ?? "melo-zh-en"
        if disk == nil { issue = "无法打开本机模型目录" }
        refreshCompatibility()
    }
    var artifacts: [ModelArtifact] { DesktopCatalog.artifacts }
    var discoverable:[ModelArtifact]{ DesktopCatalog.discoverable }
    var managed:[ModelArtifact]{DesktopCatalog.sortedArtifacts.filter{status($0.id) != .missing(0)}}
    func status(_ id: String) -> Status { states[id] ?? .missing(0) }
    func installed(_ id: String) -> Bool { status(id) == .installed }
    var choices: [DesktopModelChoice] {
        let dialog=DesktopCatalog.artifacts.filter { a in
            installed(a.id) && !DesktopCatalog.downloadOnly(a) && ["chat","vision"].contains(DesktopCatalog.category(a)) && (DesktopCatalog.engine(a) != "gguf" || ggufReady)
        }.map { DesktopModelChoice(backend:DesktopCatalog.backend($0),name:$0.id) }
        let media=diffusionReady ? DesktopCatalog.artifacts.filter{installed($0.id) && DesktopCatalog.mediaRecipe($0) != nil}.map{
            DesktopModelChoice(backend:DesktopCatalog.category($0)=="video" ? "localVideo":"localImage",name:$0.id)
        } : []
        return dialog+media
    }
    func supportsLocalVision(_ id:String)->Bool{
        guard let a=DesktopCatalog.artifact(id),installed(id),DesktopCatalog.engine(a)=="native" else{return false}
        if a.role == .visionModel{return true}
        let dir=linkedDirectories[id].map{URL(fileURLWithPath:$0,isDirectory:true)} ?? root.appendingPathComponent("models").appendingPathComponent(a.id)
        let path=dir.appendingPathComponent("config.json")
        let config=(try? Data(contentsOf:path)).flatMap{try? JSONSerialization.jsonObject(with:$0) as? [String:Any]}
        return config?["vision_config"] != nil
    }
    /// The desktop and paired phone must agree on one independent vision model.
    /// Preserve an explicit choice; when no choice exists, prefer the installed 8B VLM.
    var effectiveScreenVisionID:String? {
        if let visionID{return supportsLocalVision(visionID) ? visionID:nil}
        let preferred="qwen3-vl-8b-instruct-4bit"
        if supportsLocalVision(preferred){return preferred}
        return artifacts.first{ $0.role == .visionModel && supportsLocalVision($0.id) }?.id
    }

    var voices: [(String,String)] {
        speechID == "vits-zh-ll" ? [("vits-ll-0","晓雯"),("vits-ll-1","清欢"),("vits-ll-2","知秋"),("vits-ll-3","明远"),("vits-ll-4","语墨")] : [("melo-zh-en","清朗双语")]
    }
    func chooseVoice(_ id: String) {
        guard voices.contains(where: {$0.0 == id}) else { return }
        voiceID = id; defaults.set(id,forKey:"italk.desktop.voiceID")
    }
    func choose(_ artifact: ModelArtifact) {
        guard installed(artifact.id),!DesktopCatalog.downloadOnly(artifact) else { return }
        if artifact.role == .visionModel { visionID=artifact.id; defaults.set(artifact.id,forKey:"italk.desktop.visionModel");onChanged?() }
        if artifact.role == .speechSynthesis {
            speechID=artifact.id; defaults.set(artifact.id,forKey:"italk.desktop.speechModel")
            voiceProvider=nil; chooseVoice(voices[0].0)
        }
    }
    func refresh(force:Bool=false) async {
        guard let disk,!refreshInFlight else{return}
        refreshCompatibility()
        guard force || !didScan else{return}
        refreshInFlight=true
        defer{refreshInFlight=false}
        if !bundledVoiceChecked {
            if let a=ModelCatalog.speech.first(where:{$0.id=="vits-melo-tts-zh-en"}),let dir=Bundle.main.resourceURL?.appendingPathComponent("DefaultVoice",isDirectory:true) {
                bundledVoiceAvailable=await Task.detached(priority:.utility){
                    a.files.allSatisfy{file in
                        let u=dir.appendingPathComponent(file.name)
                        return (try? u.resourceValues(forKeys:[.fileSizeKey]).fileSize).map{Int64($0)==file.bytes} == true && (try? ModelStore.sha256(of:u))==file.sha256
                    }
                }.value
            }
            bundledVoiceChecked=true
        }
        let before=states
        var scanned:[String:Status]=[:]
        for a in artifacts where jobs[a.id] == nil {
            if Task.isCancelled{return}
            if a.id=="vits-melo-tts-zh-en" && bundledVoiceAvailable{scanned[a.id] = .installed;continue}
            if await disk.isInstalled(a),await disk.validateInstalled(a){scanned[a.id] = .installed}
            else {
                let partial=await disk.partialBytes(for:a)
                if case .failed=before[a.id]{continue}
                scanned[a.id] = .missing(partial)
            }
        }
        guard !Task.isCancelled else{return}
        // Publish once and never overwrite a download/import that changed during the scan.
        var next=states
        for (id,value) in scanned where jobs[id]==nil && states[id]==before[id]{
            next[id]=value
        }
        if next != states{states=next}
        linkedDirectories=Dictionary(uniqueKeysWithValues:await disk.installed().compactMap{m in m.externalDirectory.map{(m.id,$0)}})
        didScan=true
        onChanged?()
    }
    // Rendering must never query disk capacity, initialize Metal, or check engine files.
    // Compatibility uses a single in-memory device snapshot; actual download/load keeps its fresh safety checks.
    func refreshCompatibility(){
        let p=ProcessInfo.processInfo,physical=Int64(p.physicalMemory)
        let thermal:ThermalLevel=switch p.thermalState{case .nominal:.nominal;case .fair:.fair;case .serious:.serious;default:.critical}
        let profile=DeviceProfile(physicalMemory:physical,availableMemory:Int64(Double(physical)*0.88),freeDisk:0,thermal:thermal,lowPowerMode:p.isLowPowerModeEnabled,metalAvailable:Self.hasMetal)
        let gguf=DesktopGGUFEngine.available,diffusion=DesktopMediaJob.engineAvailable
        let next=Dictionary(uniqueKeysWithValues:artifacts.map{a in (a.id,Self.fitLabel(a,profile:profile,gguf:gguf,diffusion:diffusion))})
        if ggufReady != gguf{ggufReady=gguf}
        if diffusionReady != diffusion{diffusionReady=diffusion}
        if fits != next{fits=next}
    }
    private static let hasMetal=MTLCreateSystemDefaultDevice() != nil
    static func profile() -> DeviceProfile {
        let p = ProcessInfo.processInfo
        let physical = Int64(p.physicalMemory)
        let free = (try? FileManager.default.homeDirectoryForCurrentUser.resourceValues(forKeys:[.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? 0
        let thermal: ThermalLevel = switch p.thermalState {case .nominal:.nominal;case .fair:.fair;case .serious:.serious;default:.critical}
        // Physical-memory budget for desktop planning; not a claim about measured free RAM.
        return DeviceProfile(physicalMemory:physical,availableMemory:Int64(Double(physical)*0.88),freeDisk:free,thermal:thermal,lowPowerMode:p.isLowPowerModeEnabled,metalAvailable:hasMetal)
    }
    func fit(_ a:ModelArtifact)->String{fits[a.id] ?? "检查兼容性…"}
    private static func fitLabel(_ a:ModelArtifact,profile:DeviceProfile,gguf:Bool,diffusion:Bool)->String{
        if DesktopCatalog.mediaRecipe(a) != nil {
            if !diffusion{return "生成引擎不可用"}
            return a.totalBytes > profile.physicalMemory*3/4 ? "Metal · 高内存需求":"Metal · 本机生成"
        }
        if DesktopCatalog.downloadOnly(a){return "权重下载 · 引擎待适配"}
        if DesktopCatalog.engine(a)=="gguf" && !gguf{return "需要 llama.cpp 引擎"}
        if a.role == .speechSynthesis{return "本机 CPU · 流式音频"}
        switch ResourceAdvisor.canRun(a,profile){
        case .refuse:return "当前设备内存不足"
        case .degraded:return "内存占用较高"
        case .ok:return a.residentBytes > profile.physicalMemory/2 ? "内存占用较高":"适合当前设备"
        }
    }
    func download(_ a: ModelArtifact) {
        guard let disk, jobs[a.id] == nil, !installed(a.id) else { return }
        if case .refuse(let reason)=ResourceAdvisor.canDownload(a,Self.profile()) { states[a.id] = .failed(reason,0); return }
        states[a.id] = .downloading(0,"正在检查下载源",nil)
        jobs[a.id]=Task { [weak self] in
            guard let self else {return}
            let policy=ModelSourcePolicy(preferMainlandChina:true)
            var eligible=a
            if self.domesticOnly{eligible.sources=eligible.sources.filter{$0.region == .mainlandChina}}
            let sources: [ModelSource]
            if DesktopCatalog.mediaRecipe(a) != nil || DesktopCatalog.engine(a)=="gguf" {
                // A source's smallest file can be unavailable even when its other
                // components exist. Retain all permitted candidates for per-file fallback.
                sources=eligible.sources.sorted{lhs,rhs in
                    func rank(_ s:ModelSource)->Int{s.id=="modelscope" ? 0:s.region == .mainlandChina ? 1:2}
                    return rank(lhs)<rank(rhs)
                }
            }else{
                let ordered=SourcePlanner.order(eligible,policy:policy)
                let probes=await SourceProber.probe(ordered,artifact:eligible,session:.shared)
                sources=SourcePlanner.order(eligible,policy:policy,probes:probes)
            }
            let names=Dictionary(uniqueKeysWithValues:sources.map{($0.id,$0.displayName)})
            do {
                try Task.checkCancellation()
                let gate=DesktopDownloadProgressGate()
                try await disk.install(a,sources:sources,onState:{ [weak self] event in
                    guard gate.allows(event) else{return}
                    Task { @MainActor in self?.apply(event,a:a,names:names) }
                })
                self.states[a.id] = .installed
            } catch is CancellationError { self.states[a.id] = .missing(await disk.partialBytes(for:a)) }
            catch { self.states[a.id] = .failed(Self.downloadError(error),await disk.partialBytes(for:a)) }
            self.jobs[a.id]=nil;self.samples[a.id]=nil
            self.onChanged?()
        }
    }
    private static func downloadError(_ error:Error)->String {
        guard let e=error as? ModelStoreError else{return "连接中断，可继续下载"}
        switch e {
        case .insufficientStorage: return "可用存储空间不足"
        case .allSourcesFailed: return "下载源暂时不可用，可重试"
        case .integrityFailure,.sizeMismatch: return "文件校验未通过，可重试"
        case .noSources: return "暂无可用下载源"
        default:return "下载未完成，可重试"
        }
    }
    func discardPartial(_ a:ModelArtifact) {
        guard jobs[a.id]==nil,!installed(a.id) else{return}
        let dir=root.appendingPathComponent("partial",isDirectory:true).appendingPathComponent(a.id+"-"+a.version,isDirectory:true)
        do{
            if FileManager.default.fileExists(atPath:dir.path){try FileManager.default.removeItem(at:dir)}
            states[a.id] = .missing(0);onChanged?()
        }catch{issue=error.localizedDescription}
    }
    private func apply(_ e: DownloadState,a:ModelArtifact,names:[String:String]) {
        guard jobs[a.id] != nil else {return}
        switch e {
        case .downloading(_,let fraction,let source):
            let now=ProcessInfo.processInfo.systemUptime, bytes=fraction*Double(a.totalBytes)
            var speed=samples[a.id]?.2
            if let prior=samples[a.id] {
                if now-prior.1>=0.7 { let instant=max(0,(bytes-prior.0)/(now-prior.1));speed=prior.2.map{$0*0.7+instant*0.3} ?? instant;samples[a.id]=(bytes,now,speed) }
            } else {samples[a.id]=(bytes,now,nil)}
            let value=Status.downloading(max(0,min(1,fraction)),names[source] ?? source,speed)
            if states[a.id] != value{states[a.id]=value}
        case .switchingSource(_,let reason): states[a.id] = .downloading(0,"切换下载源 · "+reason,nil)
        case .verifying: states[a.id] = .verifying
        default: break
        }
    }
    func pause(_ id:String) { jobs[id]?.cancel() }
    func remove(_ a:ModelArtifact) async {
        guard let disk,jobs[a.id]==nil,!isBundled(a.id),!mediaBusy else{return}
        if let p=providers.removeValue(forKey:a.id){await p.unload()}
        if speechID==a.id { if let s=voiceProvider{await s.unload()};voiceProvider=nil }
        do {try await disk.remove(a.id); linkedDirectories[a.id]=nil;states[a.id] = .missing(0);onChanged?()}
        catch {issue=error.localizedDescription}
    }
    func isBundled(_ id:String)->Bool { id=="vits-melo-tts-zh-en" && bundledVoiceAvailable }
    func openFolder(){NSWorkspace.shared.open(root)}
    func addDiscoveryDirectory(automaticallyAssociate:Bool) {
        guard !discoveringModels else{return}
        let panel=NSOpenPanel();panel.canChooseFiles=false;panel.canChooseDirectories=true
        panel.prompt=automaticallyAssociate ? "允许自动关联":"允许自动发现"
        panel.message=automaticallyAssociate ? "仅在所选模型目录内识别并校验完整模型，关联原始文件，不复制权重。":"仅扫描所选模型目录，导入或关联仍由你决定。"
        guard panel.runModal() == .OK,let url=panel.url else{return}
        let path=url.resolvingSymlinksInPath().standardizedFileURL.path
        let home=FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path
        let library=root.resolvingSymlinksInPath().path
        guard path != "/",path != home,!home.hasPrefix(path+"/"),path != library,!library.hasPrefix(path+"/"),!path.hasPrefix(library+"/") else{
            issue="请选择具体的模型下载目录，而不是整个磁盘、个人目录或 iTalk 模型库。";return
        }
        discoveryDirectories[path]=automaticallyAssociate
        defaults.set(discoveryDirectories,forKey:"italk.desktop.discoveryDirectories")
        automaticAssociationAttempts.removeAll()
        discoverExternalModels(chooseFolder:false)
    }
    func forgetDiscoveryDirectory(_ path:String) {
        discoveryDirectories[path]=nil
        defaults.set(discoveryDirectories,forKey:"italk.desktop.discoveryDirectories")
        discoveredModels.removeAll{$0.folder.path==path || $0.folder.path.hasPrefix(path+"/")}
        automaticAssociationAttempts.removeAll()
    }
    func discoverExternalModels(chooseFolder:Bool,autoImport:Bool=false) {
        guard !discoveringModels else{return}
        let selections:[URL]
        let automaticRoots:[String]
        if chooseFolder {
            let panel=NSOpenPanel();panel.canChooseFiles=true;panel.canChooseDirectories=true;panel.prompt="识别模型"
            guard panel.runModal() == .OK,let url=panel.url else{return};selections=[url];automaticRoots=[]
        } else {
            let selection=root.appendingPathComponent("Downloads",isDirectory:true)
            do{try FileManager.default.createDirectory(at:selection,withIntermediateDirectories:true)}catch{issue=error.localizedDescription;return}
            selections=[selection]+(autoImport ? []:discoveryDirectories.keys.sorted().map{URL(fileURLWithPath:$0,isDirectory:true)})
            automaticRoots=autoImport ? []:discoveryDirectories.filter{$0.value}.map(\.key)
        }
        discoveringModels=true;issue=nil
        let candidates=artifacts.filter{!installed($0.id) && jobs[$0.id]==nil && !DesktopCatalog.downloadOnly($0)}
        Task {
            let matches=await Task.detached(priority:.utility){selections.flatMap{LocalModelDiscovery.scan($0,artifacts:candidates)}}.value
            // Preserve results from a one-off manual scan when refreshing remembered roots.
            let retained=chooseFolder || autoImport ? []:discoveredModels.filter{m in !selections.contains{m.folder.path==$0.path || m.folder.path.hasPrefix($0.path+"/")}}
            var seen=Set<String>()
            discoveredModels=(matches+retained).filter{!installed($0.artifact.id) && jobs[$0.artifact.id]==nil && seen.insert($0.id).inserted}
            discoveringModels=false
            if autoImport && !chooseFolder {
                // Explicit bulk import from iTalk's own downloads only.
                // Each candidate still passes full integrity verification.
                for match in discoveredModels{importDiscovered(match,associate:false)}
            }
            if !automaticRoots.isEmpty {
                for match in matches where automaticRoots.contains(where:{p in discoveryDirectories[p]==true && (match.folder.path==p || match.folder.path.hasPrefix(p+"/"))}) {
                    guard !installed(match.artifact.id),jobs[match.artifact.id]==nil,!mediaBusy,automaticAssociationAttempts.insert(match.id).inserted else{continue}
                    importDiscovered(match,associate:true)
                }
            }
            if discoveredModels.isEmpty && chooseFolder{issue="未发现与内置清单匹配的完整模型。未知架构或不同版本暂不能导入。"}
        }
    }
    func importDiscovered(_ match:LocalModelDiscovery.Match,associate:Bool) {
        let a=match.artifact
        guard let disk,jobs[a.id]==nil,!installed(a.id),!mediaBusy else{return}
        states[a.id] = .verifying;issue=nil
        jobs[a.id]=Task {
            do {
                if associate{try await disk.associatePackage(a,from:match.folder)}
                else{try await disk.importPackage(a,from:match.folder)}
                if let m=await disk.installed().first(where:{$0.id==a.id}){linkedDirectories[a.id]=m.externalDirectory}
                states[a.id] = .installed
                discoveredModels.removeAll{$0.artifact.id==a.id}
            }catch{states[a.id] = .failed("导入失败：文件不完整、版本不符或目录不可用。",await disk.partialBytes(for:a));issue="导入未完成：\(error)"}
            jobs[a.id]=nil;onChanged?()
        }
    }
    func importVerified(_ a:ModelArtifact) {
        guard let disk,jobs[a.id]==nil,!installed(a.id) else{return}
        let panel=NSOpenPanel();panel.canChooseFiles=false;panel.canChooseDirectories=true;panel.prompt="导入已下载模型"
        guard panel.runModal() == .OK,let folder=panel.url else{return}
        states[a.id] = .verifying
        jobs[a.id]=Task {
            do {try await disk.importPackage(a,from:folder);states[a.id] = .installed}
            catch {states[a.id] = .failed("文件不匹配："+error.localizedDescription,await disk.partialBytes(for:a))}
            jobs[a.id]=nil;onChanged?()
        }
    }
    func beginMedia(_ a:ModelArtifact) async throws -> URL {
        guard !mediaBusy,DesktopCatalog.mediaRecipe(a) != nil,let disk,installed(a.id),let dir=await disk.directory(for:a.id) else{throw AgentConnectionError.protocolError("请先完成模型安装。")}
        mediaBusy=true;onChanged?()
        do {
            if linkedDirectories[a.id] != nil {guard try await disk.verify(a) else{throw ModelStoreError.importUnsupported}}
        }catch{mediaBusy=false;onChanged?();throw error}
        // Release the resident chat model before the separate Metal process starts.
        for (_,p) in providers{await p.unload()}
        providers.removeAll()
        return dir
    }
    func endMedia(){mediaBusy=false;onChanged?()}
    /// A separately selected local vision model is a temporary auxiliary
    /// provider. Never evict or switch a live chat model to load it.
    func screenVisionProvider() async throws -> (any ModelProvider)? {
        guard !mediaBusy,let id=effectiveScreenVisionID,let disk,var artifact=DesktopCatalog.artifact(id),
              installed(id),supportsLocalVision(id),let directory=await disk.directory(for:id) else{return nil}
        if linkedDirectories[id] != nil {guard try await disk.verify(artifact) else{throw ModelStoreError.importUnsupported}}
        var profile=Self.profile()
        let resident=providers.values.reduce(Int64(0)) { total,provider in
            total + max(0,provider.descriptor.capabilities.estimatedResidentBytes)
        }
        profile.availableMemory=max(0,profile.availableMemory-resident)
        guard profile.metalAvailable else{return nil}
        switch ResourceAdvisor.canRun(artifact,profile) {
        case .refuse(let reason):throw AgentConnectionError.protocolError(reason)
        case .ok(let context),.degraded(let context,_):artifact.contextTokens=context
        }
        let provider=MLXModelProvider(artifact:artifact,directory:directory,vision:true)
        do{try await provider.prepare{_ in};return provider}
        catch{await provider.unload();throw error}
    }
    func speechCorrectionCandidate(_ text:String,preferredModelID:String?) async -> String? {
        // Reuse resident local weights even when the conversation uses a
        // cloud model. Never cold-load a large model on the final ASR path.
        guard !Task.isCancelled,!mediaBusy,
              let p=preferredModelID.flatMap({providers[$0]}) ?? providers.values.first,
              !p.descriptor.capabilities.sendsContentOffDevice else{return nil}
        if let mlx=p as? MLXModelProvider,await mlx.activeGenerations != 0{return nil}
        guard !Task.isCancelled else{return nil}
        let request=GenerationRequest(messages:[.init(role:.system,text:SpeechCorrection.modelInstructions),.init(role:.user,text:text)],maxTokens:min(384,max(32,text.count*2)),temperature:0,reasoning:false)
        var result="",complete=false
        do {
            for try await event in p.generate(request) {
                try Task.checkCancellation()
                switch event {
                case .textDelta(let delta):result+=delta;if result.count>480{return nil}
                case .toolCall, .toolRejected:return nil
                case .completed(let reason):complete=reason == .stop
                default:break
                }
            }
        }catch{return nil}
        return complete ? result:nil
    }
    func provider(for id:String) async throws -> any ModelProvider {
        guard !mediaBusy else{throw AgentConnectionError.protocolError("正在执行本机生成任务。")}
        guard let disk, var a=DesktopCatalog.artifact(id), !DesktopCatalog.downloadOnly(a), installed(id),let dir=await disk.directory(for:id) else {throw AgentConnectionError.protocolError("请先下载并选择模型。")}
        if let p=providers[id] {
            if DesktopCatalog.engine(a)=="gguf" {
                if linkedDirectories[id] != nil {guard try await disk.verify(a) else{throw ModelStoreError.importUnsupported}}
                do{try await p.prepare{_ in};return p}catch{await p.unload();providers[id]=nil}
            }else{return p}
        }
        if linkedDirectories[id] != nil {guard try await disk.verify(a) else{throw ModelStoreError.importUnsupported}}
        // One resident chat model at a time. No hidden second model or cloud fallback.
        for (_,p) in providers {await p.unload()}
        providers.removeAll()
        let profile=Self.profile()
        guard profile.metalAvailable else {throw AgentConnectionError.protocolError("此设备没有可用的 Metal GPU。")}
        switch ResourceAdvisor.canRun(a,profile) {
        case .refuse(let reason):throw AgentConnectionError.protocolError(reason)
        case .ok(let n),.degraded(let n,_):a.contextTokens=n
        }
        if DesktopCatalog.engine(a)=="gguf"{
            let p=try await DesktopGGUFProvider.launch(artifact:a,directory:dir)
            providers[id]=p;return p
        }
        let config=(try? Data(contentsOf:dir.appendingPathComponent("config.json"))).flatMap{try? JSONSerialization.jsonObject(with:$0) as? [String:Any]}
        let vision=config?["vision_config"] != nil || a.role == .visionModel
        let p=MLXModelProvider(artifact:a,directory:dir,vision:vision)
        providers[id]=p
        return p
    }
    func speechRoute() async -> (SherpaOnnxSpeaker,String)? {
        guard let disk,installed(speechID) else{return nil}
        let directory:URL?
        if isBundled(speechID){directory=Bundle.main.resourceURL?.appendingPathComponent("DefaultVoice",isDirectory:true)}
        else{directory=await disk.directory(for:speechID)}
        guard let dir=directory else{return nil}
        if linkedDirectories[speechID] != nil {
            guard let a=DesktopCatalog.artifact(speechID),(try? await disk.verify(a))==true else{return nil}
        }
        if voiceProvider==nil {
            let multi=speechID=="vits-zh-ll"
            let map=Dictionary(uniqueKeysWithValues:voices.enumerated().map{($0.element.0,$0.offset)})
            voiceProvider=SherpaOnnxSpeaker(engineId:speechID,modelDirectory:dir,sampleRate:multi ? 16000:44100,numThreads:4,voiceMap:map)
        }
        guard let speaker=voiceProvider else{return nil}
        return (speaker,voices.contains(where:{$0.0==voiceID}) ? voiceID:voices[0].0)
    }
}
