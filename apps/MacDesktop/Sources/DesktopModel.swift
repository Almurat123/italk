import SwiftUI
import AppKit
import ServiceManagement
import AgentRuntime
import AssistantCore
import MLXProvider
import UniformTypeIdentifiers
import ImageIO

struct DesktopModelChoice: Identifiable, Hashable {
    let backend:String
    let name:String
    var id:String {backend+"|"+name}
    var local:Bool {backend=="ollama" || backend=="mlx" || backend=="gguf" || isLocalMedia}
    var title:String { (backend=="mlx" || backend=="gguf" || isLocalMedia) ? DesktopCatalog.artifact(name)?.displayName ?? name : name }
}
struct DesktopMessage: Codable, Identifiable {
    var id=UUID()
    var role:String
    var text:String
    var reasoning:String=""
    var traces:[String]=[]
    var taskID:String?
    var lastSeq:Int=0
    var state:String="completed"
    var nativeComponents:[UIComponent]? = nil
    var tone:String? = nil
    var images:[ModelImage]? = nil
    var generatedFile:String? = nil
    var mediaStatus:String? = nil
    var createdAt:Date? = Date()
    var modelId:String? = nil
    var inputMode:String? = nil
    var presentation:PairedRunPresentation? = nil
    var mirrored:Bool? = nil
    var runtimeTrace:AgentTrace? { presentation?.trace.flatMap { try? JSONDecoder().decode(AgentTrace.self,from:$0) } }

    mutating func project(_ e:AgentEvent) {
        var trace=runtimeTrace ?? AgentTrace(startedAt:e.timestamp)
        var cards=presentation?.components ?? []
        trace.elapsed=max(trace.elapsed,e.timestamp.timeIntervalSince(trace.startedAt))
        switch(e.type,e.payload){
        case(.runCreated,_),(.runResumed,_):trace.state = .running;trace.finishedAt=nil
        case(.modelStarted,_):
            if trace.draftText != nil{trace.discardDraft()}
            trace.finishReasoning();trace.beginWork();text=""
        case(.modelDraftDelta,.textDelta(let d)):trace.appendDraft(d,at:e.timestamp)
        case(.modelDelta,.textDelta(let d)):trace.acceptAnswer(at:e.timestamp);text+=d
        case(.reasoningDelta,.textDelta(let d)):
            guard !d.isEmpty else{return};trace.beginWork()
            let prefix=e.runId.uuidString+"-"+e.stepId
            if let i=trace.items.lastIndex(where:{if case .reasoning(let r)=$0{return r.id.hasPrefix(prefix) && !r.finished};return false}),case .reasoning(var r)=trace.items[i]{
                r.text+=d;trace.items[i] = .reasoning(r)
            }else{trace.items.append(.reasoning(.init(id:prefix+"-\(e.sequence)",text:d)))}
        case(.modelCompleted,_):
            trace.finishReasoning()
        case(.toolProgress,.activity(let a)):
            trace.beginToolActivity(a.callId)
            var step=AgentStep(id:a.callId,kind:AgentStep.Kind(rawValue:a.kind.rawValue) ?? .tool,state:AgentStep.State(rawValue:a.state.rawValue) ?? .running,title:a.title,detail:a.detail,summary:a.summary,facts:a.facts.compactMap{$0.count==2 ? .init($0[0],$0[1]):nil},sources:a.sources.enumerated().map{.init(n:$0.element.number ?? $0.offset+1,title:$0.element.title,url:$0.element.url,snippet:$0.element.snippet)},recovery:AgentStep.Recovery(rawValue:a.recovery.rawValue) ?? .none,permission:a.permission,symbol:a.symbol,startedAt:e.timestamp,foregroundDeferred:a.foregroundDeferred, hostJobID: a.hostJobID)
            if let i=trace.items.firstIndex(where:{$0.id=="s-"+a.callId}),case .step(let old)=trace.items[i]{
                step.startedAt=old.startedAt
                if step.detail.isEmpty{step.detail=old.detail};if step.sources.isEmpty{step.sources=old.sources}
                if step.state != .running && step.state != .awaitingApproval{step.finishedAt=e.timestamp}
                trace.items[i] = .step(step)
            }else{trace.items.append(.step(step))}
            if let job=a.hostJobID,step.state != .running && step.state != .awaitingApproval {
                for i in trace.items.indices {
                    if case .step(var earlier)=trace.items[i],earlier.id != step.id,earlier.hostJobID==job,earlier.isHostJobPending {
                        earlier.state=step.state;earlier.summary=step.summary;earlier.foregroundDeferred=step.foregroundDeferred;earlier.finishedAt=e.timestamp
                        trace.items[i] = .step(earlier)
                    }
                }
            }
        case(.uiCreated,.component(let c)),(.uiUpdated,.component(let c)):
            if let i=cards.firstIndex(where:{$0.id==c.id}){cards[i]=c}else{cards.append(c)}
        case(.uiCompleted,.componentRef(let id)):
            if let i=cards.firstIndex(where:{$0.id==id}){cards[i].actions=[]}
        case(.uiRemoved,.componentRef(let id)):cards.removeAll{$0.id==id}
        case(.runState,.state(_, .completed, let reason)):
            if let reason,reason.hasPrefix("goal:"){trace.goalStatus=String(reason.dropFirst(5))}
        case(.runCompleted,_):trace.state = .finished;trace.finishedAt=e.timestamp;trace.draftText=nil
        case(.runFailed,_):trace.state = .failed;trace.finishedAt=e.timestamp
        case(.runCancelled,_):trace.state = .cancelled;trace.finishedAt=e.timestamp;trace.discardDraft()
        case(.runSuspended,_):trace.state = .paused;trace.finishedAt=e.timestamp
        default:break
        }
        nativeComponents=cards
        if let bytes=try? PairedContentCodec.encode(trace){presentation = .init(trace:bytes,components:cards,runId:e.runId,sequence:e.sequence)}
    }
}
struct DesktopThread: Codable, Identifiable {
    var id=UUID()
    var title:String="新对话"
    var messages:[DesktopMessage]=[]
    var date=Date()
    var pinned:Bool? = nil
    var archived:Bool? = nil
    var workspacePath:String? = nil
    var createdAt:Date? = Date()
}
struct PhoneDevice: Identifiable, Hashable {
    let id:String
    let name:String
}
struct AgentSkill: Identifiable, Equatable {
    let name:String
    let detail:String
    var id:String{name}
}
struct DesktopAgentToolInfo:Identifiable,Equatable{
    let name:String
    let detail:String
    let enabled:Bool
    let kind:String
    var id:String{name}
}
struct AgentApproval: Identifiable, Equatable {
    let id:String
    let taskID:String
    let summary:String
    let tool:String
    let detail:String
}
struct AgentQuestion: Identifiable {
    let id:String
    let text:String
    let choices:[String]
}
private func desktopNativeStorageDirectory() -> URL {
    return FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/iTalk Desktop Native", isDirectory: true)
}

func desktopNativePreferences() -> UserDefaults {
    return .standard
}

@MainActor final class DesktopStore: ObservableObject {
    @Published var sharedProfile: PairedProfileState?
    @Published var sharedProfileStatus = "未开启"
    @Published private(set) var profileConfiguring = false
    @Published var memoryItems: [MemoryItem] = []
    @Published var memorySettings = MemorySettings()
    @Published var speakResponses = true { didSet { preferences.set(speakResponses,forKey:"italk.desktop.speakResponses") } }
    @Published var autoListen = true { didSet { preferences.set(autoListen,forKey:"italk.desktop.autoListen") } }
    @Published var sharedReasoning = false { didSet { preferences.set(sharedReasoning,forKey:"italk.desktop.sharedReasoning") } }
    let sharedMemoryStore: MemoryStore?
    private var profileCursor = PairedProfileCursor()
    private var profileBusy = false

    func configureSharedProfile(_ phoneID: String?) async {
        guard !profileConfiguring else { return }
        profileConfiguring = true
        defer { profileConfiguring = false }
        while profileBusy || contentSyncBusy || liveHistoryBusy {
            do { try await Task.sleep(for:.milliseconds(100)) } catch { return }
        }
        profileBusy = true; defer { profileBusy = false }
        do {
            let row = try await AgentSocket.request(["op":"shared_profile_enroll","phoneId":phoneID as Any? ?? NSNull(),"memoryAllowed":phoneID != nil,"all":phoneID != nil])
            sharedProfile = try JSONDecoder().decode(PairedProfileState.self,from:JSONSerialization.data(withJSONObject:row))
            packageSyncAllowed = phoneID != nil
            historySyncAllowed = phoneID != nil
            packageSyncStatus = phoneID == nil ? "未开启" : "等待手机同步"
            historySyncStatus = packageSyncStatus
            sharedProfileStatus = phoneID == nil ? "未开启" : "全部同步已授权"
        } catch { sharedProfileStatus = error.localizedDescription }
    }
    func refreshMemory() async {
        guard let store=sharedMemoryStore else { return }
        memoryItems = await store.all(); memorySettings = await store.settings()
    }
    func setMemorySettings(_ next:MemorySettings) async {
        do { try await sharedMemoryStore?.setSettings(next); await refreshMemory() }
        catch { self.error=error.localizedDescription }
    }
    func addMemory(_ text:String) async {
        do { _ = try await sharedMemoryStore?.add(text:text,kind:.fact,source:.user,sensitive:true,respectSwitch:false); await refreshMemory() }
        catch { self.error=error.localizedDescription }
    }
    func deleteMemory(_ id:UUID) async {
        do { try await sharedMemoryStore?.delete(id); await refreshMemory() }
        catch { self.error=error.localizedDescription }
    }
    func syncSharedProfile() async {
        guard !profileBusy, !profileConfiguring else { return }
        profileBusy=true; defer { profileBusy=false }
        do {
            let row=try await AgentSocket.request(["op":"shared_profile_status"])
            let state=try JSONDecoder().decode(PairedProfileState.self,from:JSONSerialization.data(withJSONObject:row))
            sharedProfile=state
            guard state.enabled,let generation=state.generation else { sharedProfileStatus="未开启"; return }
            await refreshMemory()
            skillLibrary.reload()
            let (tools,catalog)=skillInventory()
            let nativeNames=Set(tools.specs.map(\.name))
            let installedIDs=Set(skillLibrary.installed.map(\.id))
            let agentNames=Set(state.fields.keys.filter{$0.hasPrefix("tool.")}.map{String($0.dropFirst(5))}).subtracting(nativeNames)
            func values() -> [String:Bool] {
                var out:[String:Bool]=[:]
                let skillIDs=Set(catalog.skills.map(\.id)).union(skillLibrary.disabledBuiltIns).union(installedIDs)
                for id in skillIDs {
                    out["skill."+id] = skillLibrary.installed.first(where:{$0.id==id})?.enabled ?? !skillLibrary.disabledBuiltIns.contains(id)
                }
                for id in nativeNames.union(skillLibrary.disabledTools) {
                    out["tool."+id] = !skillLibrary.disabledTools.contains(id)
                }
                // Agent-only switches are written immediately by the Agent's owner socket.
                for id in agentNames { if let v=state.fields["tool."+id] {out["tool."+id]=v.value} }
                out["pref.speakResponses"]=speakResponses
                out["pref.autoListen"]=autoListen
                out["pref.reasoning"]=sharedReasoning
                out["memory.enabled"]=memorySettings.enabled
                out["memory.learnAutomatically"]=memorySettings.learnAutomatically
                out["memory.referenceChatHistory"]=memorySettings.referenceChatHistory
                return out
            }
            let local=values()
            var snapshot:PairedMemorySnapshot?
            if state.memoryActive,let store=sharedMemoryStore {
                let m=await store.export()
                snapshot = .init(items:m.items.filter{ !SecretScanner.looksSecret($0.text) },tombstones:m.tombstones)
            }
            var changes=profileCursor.changes(local:local,remote:state)
            changes.removeAll { $0.key.hasPrefix("tool.") && agentNames.contains(String($0.key.dropFirst(5))) }
            let request=PairedProfileExchange(generation:generation,changes:changes,memoryRequested:state.memoryAllowed,memory:snapshot)
            let body=try JSONSerialization.jsonObject(with:JSONEncoder().encode(request))
            let response=try await AgentSocket.request(["op":"shared_profile_exchange","body":body])
            let result=try JSONDecoder().decode(PairedProfileState.self,from:JSONSerialization.data(withJSONObject:response))
            let current=values()
            var mem=memorySettings
            for (key,record) in result.fields {
                guard current[key] == local[key] || local[key] == nil, current[key] != record.value else {continue}
                if key.hasPrefix("skill.") {
                    let id=String(key.dropFirst(6))
                    if let m=skillLibrary.installed.first(where:{$0.id==id}) {try skillLibrary.setEnabled(m,record.value)}
                    else {skillLibrary.setBuiltIn(id,record.value)}
                } else if key.hasPrefix("tool.") {
                    let id=String(key.dropFirst(5))
                    if nativeNames.contains(id) {skillLibrary.setTool(id,record.value)}
                } else {switch key {
                case "pref.speakResponses":speakResponses=record.value
                case "pref.autoListen":autoListen=record.value
                case "pref.reasoning":sharedReasoning=record.value
                case "memory.enabled":mem.enabled=record.value
                case "memory.learnAutomatically":mem.learnAutomatically=record.value
                case "memory.referenceChatHistory":mem.referenceChatHistory=record.value
                default:break
                }}
            }
            if let store=sharedMemoryStore {
                if let m=result.peerMemory,result.memoryActive {
                    try await store.merge(items:m.items.filter{$0.text.count <= MemoryStore.maxLength && !SecretScanner.looksSecret($0.text)},tombstones:m.tombstones)
                    _ = try await store.resolveSlotConflicts()
                }
                if mem != memorySettings {try await store.setSettings(mem)}
                await refreshMemory()
            }
            for (runner,_) in nativeRuns.values {
                await runner.setDisabledSkills(skillLibrary.disabledBuiltIns.union(skillLibrary.installed.filter{ !$0.enabled }.map(\.id)))
                // Keep the run’s original read-only restriction; live switches only add restrictions.
                await runner.restrictTools(skillLibrary.disabledTools)
            }
            profileCursor.accept(result)
            preferences.set(try JSONEncoder().encode(profileCursor),forKey:"italk.desktop.profileCursor")
            sharedProfile=result
            sharedProfileStatus=result.conflicts.isEmpty ? (result.memoryActive ? "设置与记忆已同步":"设置已同步") : "同时修改：已采用最新版本"
            try? await refreshAgentTools()
        } catch {sharedProfileStatus="同步未完成："+error.localizedDescription}
    }

    @Published var packageSyncAllowed=false
    @Published var historySyncAllowed=false
    @Published var packageSyncStatus="未开启"
    @Published var historySyncStatus="未开启"
    private lazy var packageSync=PairedContentSync(key:"italk.desktop.packageCursor",defaults:preferences)
    private lazy var historySync=PairedContentSync(key:"italk.desktop.historyCursor",defaults:preferences)
    private var contentSyncBusy=false
    func configureContentSync(_ domain:String,_ allowed:Bool) async {
        do {
            let result=try await contentRequest(domain,"configure",.object(["allowed":.bool(allowed)]))
            let status=try JSONDecoder().decode(PairedContentStatus.self,from:result)
            if domain=="skills"{packageSyncAllowed=status.allowed;packageSyncStatus=status.allowed ? "等待手机开启":"未开启"}
            else{historySyncAllowed=status.allowed;historySyncStatus=status.allowed ? "等待手机开启":"未开启"}
        } catch {if domain=="skills"{packageSyncStatus=error.localizedDescription}else{historySyncStatus=error.localizedDescription}}
    }
    private func contentRequest(_ domain:String,_ action:String,_ body:JSONValue) async throws -> Data {
        let object=try JSONSerialization.jsonObject(with:JSONEncoder().encode(body))
        let row=try await AgentSocket.request(["op":"paired_content","domain":domain,"action":action,"body":object])
        return try JSONSerialization.data(withJSONObject:row)
    }
    private var liveHistoryBusy=false
    private var historyDirty=Set<String>()
    private var historyAudit=Set<String>()
    private var historyAuditAt=Date.distantPast
    private var historyGeneration:String?
    private var historyRetry=Set<String>()
    private var historyRetryAt=Date.distantPast
    private func markHistory(_ id:UUID){historyDirty.insert(id.uuidString.lowercased())}

    func syncPairedContent() async {
        guard !contentSyncBusy,!profileConfiguring else{return}
        contentSyncBusy=true;defer{contentSyncBusy=false}
        do {
            let status=try JSONDecoder().decode(PairedContentStatus.self,from:await contentRequest("skills","status",.object([:])))
            packageSyncAllowed=status.allowed
            guard status.active else {packageSyncStatus=status.allowed ? "等待手机连接":"未开启";return}
            guard !active,runningTasks==0 else{packageSyncStatus="任务结束后同步";return}
            let transport:PairedContentSync.Transport = { [weak self] action,body in
                guard let self else{throw CancellationError()}
                return try await self.contentRequest("skills",action,body)
            }
            packageSyncStatus=try await packageSync.run(status:status,local:skillLibrary.pairedSnapshot(),transport:transport){ [weak self] id,data,expected in
                guard let self,!self.active,self.runningTasks==0 else{throw PairedContentError.changed}
                try await self.skillLibrary.applyPairedArchive(id:id,data:data,expected:expected)
            }
            skillLibrary.reload()
        } catch {packageSyncStatus="同步未完成："+error.localizedDescription}
    }

    func syncLiveHistory() async {
        guard !liveHistoryBusy,!profileConfiguring,online,sharedProfile?.enabled==true else{return}
        liveHistoryBusy=true;defer{liveHistoryBusy=false}
        var dirty=Set<String>()
        do {
            let status=try JSONDecoder().decode(PairedContentStatus.self,from:await contentRequest("history","status",.object([:])))
            historySyncAllowed=status.allowed
            guard status.active else{historySyncStatus=status.allowed ? "等待手机连接":"未开启";return}
            if historyGeneration != status.generation {
                historyGeneration=status.generation;historyAuditAt = .distantPast;historyAudit.removeAll();historyRetry.removeAll()
            }
            dirty=historyDirty;historyDirty.removeAll()
            let now=Date()
            if now.timeIntervalSince(historyRetryAt)>=2 {
                dirty.formUnion(historyRetry);historyRetry.removeAll();historyRetryAt=now
            }
            if historyAudit.isEmpty && now.timeIntervalSince(historyAuditAt)>=30 {
                historyAudit=Set(threads.map{$0.id.uuidString.lowercased()})
                historyAudit.formUnion(historySync.trackedIDs);historyAuditAt=now
            }
            let audit=dirty.isEmpty ? Set(historyAudit.sorted().prefix(8)) : []
            let transport:PairedContentSync.Transport = { [weak self] action,body in
                guard let self,!self.profileConfiguring else{throw CancellationError()}
                return try await self.contentRequest("history",action,body)
            }
            let result=try await historySync.runIncremental(status:status,dirty:dirty,audit:audit,transport:transport,read:{ [weak self] key in
                guard let self,let cid=UUID(uuidString:key) else{throw PairedContentError.invalid}
                return try self.pairedHistoryRecord(cid)
            },apply:{ [weak self] key,data,expected in
                guard let self,let cid=UUID(uuidString:key) else{throw PairedContentError.invalid}
                return try self.applyPairedHistory(cid,data:data,expected:expected)
            })
            historyAudit.subtract(audit);historyRetry.formUnion(result.retry.intersection(dirty.union(audit)))
            historySyncStatus=result.status
        } catch {
            historyDirty.formUnion(dirty);historySyncStatus="实时同步暂不可用："+error.localizedDescription
        }
    }
    private func pairedHistoryRecord(_ id:UUID) throws -> Data? {
        guard let t=threads.first(where:{$0.id==id}) else{return nil}
        guard !t.messages.contains(where:{$0.generatedFile != nil}) else{throw PairedContentError.changed}
        let created=t.createdAt ?? t.messages.first?.createdAt ?? t.date
        let items=try t.messages.map { m -> PairedChatMessage in
            guard ["user","assistant"].contains(m.role) else{throw PairedContentError.invalid}
            let images=try (m.images ?? []).map { img -> PairedChatImage in
                let url=URL(fileURLWithPath:img.filePath).standardizedFileURL
                let root=storage.appendingPathComponent("Attachments",isDirectory:true).standardizedFileURL
                guard url.path.hasPrefix(root.path+"/"),url.resolvingSymlinksInPath().path==url.path,
                      let size=try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize,size<=4_000_000 else{throw PairedContentError.invalid}
                return .init(id:img.attachmentId,bytes:try Data(contentsOf:url),width:img.pixelWidth,height:img.pixelHeight)
            }
            return .init(id:m.id,role:m.role,text:m.text,status:m.state=="completed" ? "final":(["queued","running","waiting_approval","waiting_input","paused"].contains(m.state) ? "pending":m.state),createdAt:m.createdAt ?? created,modelId:m.modelId,inputMode:m.inputMode,images:images,presentation:m.presentation)
        }
        let thread=PairedChatThread(id:t.id,title:t.title,createdAt:created,updatedAt:t.date,pinned:t.pinned==true,archived:t.archived==true,messages:items)
        try thread.validate(allowPending:true)
        let data=try PairedContentCodec.encode(thread)
        guard data.count<=12_000_000 else{throw PairedContentError.tooLarge};return data
    }
    private func applyPairedHistory(_ id:UUID,data:Data?,expected:String?) throws -> String? {
        guard submitThread != id,
              !threads.contains(where:{$0.id==id && $0.messages.contains(where:{$0.taskID != nil && ["queued","running","waiting_approval","waiting_input","paused"].contains($0.state)})}),
              try pairedHistoryRecord(id).map(PairedContentCodec.digest)==expected else{throw PairedContentError.changed}
        if let data {
            guard data.count<=12_000_000 else{throw PairedContentError.tooLarge}
            let t=try JSONDecoder().decode(PairedChatThread.self,from:data)
            guard t.id==id else{throw PairedContentError.invalid};try t.validate(allowPending:true)
            let existing=threads.first(where:{$0.id==id})
            let root=storage.appendingPathComponent("Attachments",isDirectory:true)
            try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            var messages:[DesktopMessage]=[]
            for m in t.messages {
                let images=try m.images.map { img -> ModelImage in
                    let png=img.bytes.starts(with:[137,80,78,71,13,10,26,10])
                    let url=root.appendingPathComponent(img.id.uuidString+(png ? ".png":".jpg"))
                    if FileManager.default.fileExists(atPath:url.path) {
                        guard url.resolvingSymlinksInPath().path==url.path,
                              PairedContentCodec.digest(try Data(contentsOf:url))==PairedContentCodec.digest(img.bytes) else{throw PairedContentError.invalid}
                    }else{try img.bytes.write(to:url,options:.atomic);try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)}
                    return ModelImage(attachmentId:img.id,filePath:url.path,pixelWidth:img.width,pixelHeight:img.height)
                }
                var row=existing?.messages.first(where:{$0.id==m.id}) ?? DesktopMessage(id:m.id,role:m.role,text:m.text)
                if row.text != m.text || row.presentation != m.presentation || row.state != (m.status=="pending" ? "running":m.status=="final" ? "completed":m.status){row.lastSeq+=1}
                row.role=m.role;row.text=m.text;row.state=m.status=="final" ? "completed":m.status=="pending" ? "running":m.status
                row.createdAt=m.createdAt;row.modelId=m.modelId;row.inputMode=m.inputMode;row.images=images.isEmpty ? nil:images
                row.presentation=m.presentation;row.mirrored=true
                row.nativeComponents=m.presentation?.components
                // Do not copy remote task IDs, execution grants or machine-local paths.
                messages.append(row)
            }
            let thread=DesktopThread(id:id,title:t.title,messages:messages,date:t.updatedAt,pinned:t.pinned,archived:t.archived,workspacePath:existing?.workspacePath,createdAt:t.createdAt)
            if let index=threads.firstIndex(where:{$0.id==id}){threads[index]=thread}else{
                threads.append(thread)
                // Follow a newly arrived active conversation only when the Mac
                // has no open conversation or unsent draft.
                if selected==nil,draft.isEmpty,draftImages.isEmpty,!active,t.messages.last?.status=="pending"{select(thread)}
            }
        }else{threads.removeAll{$0.id==id};if selected==id{newThread()}}
        save()
        return try pairedHistoryRecord(id).map(PairedContentCodec.digest)
    }

    @Published var threads:[DesktopThread]=[]
    @Published var selected:UUID?
    @Published var draft=""
    @Published var draftImages:[ModelImage]=[]
    @Published var mediaOptions=DesktopMediaOptions()
    @Published var search=""
    @Published var workspace:URL?
    @Published var models:[DesktopModelChoice]=[]
    @Published var model:DesktopModelChoice?
    @Published var online=false
    @Published var checking=true
    @Published var protocolReady=false
    @Published var name="这台 Mac"
    @Published var runningTasks=0
    @Published var devices:[PhoneDevice]=[]
    @Published var skills:[AgentSkill]=[]
    @Published var agentToolInventory:[DesktopAgentToolInfo]=[]
    @Published var approvals:[AgentApproval]=[]
    @Published var question:AgentQuestion?
    @Published var questionDraft=""
    @Published var permission="ask"
    // IT-1222-HANDOFF (RemoteAgent/Client.swift). A control socket error
    // cannot turn the last displayed mode into either a downgrade or a grant.
    @Published private(set) var approvalDisplay = ComputerApprovalDisplay()
    var fullComputerPermissions: Bool { approvalDisplay.showsFull }
    @Published private(set) var approvalModeChanging=false
    @Published private(set) var approvalModeError:String?
    private var approvalModeSyncBusy=false
    private var approvalModeChangeRevision=0
    private func readComputerApprovalMode() async throws -> PairedComputerApprovalMode {
        let row=try await AgentSocket.request(["op":"computer_approval_mode_status"])
        return try JSONDecoder().decode(PairedComputerApprovalMode.self,from:JSONSerialization.data(withJSONObject:row))
    }
    func syncComputerApprovalMode() async {
        guard !approvalModeChanging,!approvalModeSyncBusy else{return}
        approvalModeSyncBusy=true;defer{approvalModeSyncBusy=false}
        let revision=approvalModeChangeRevision
        do{
            let state=try await readComputerApprovalMode()
            guard revision==approvalModeChangeRevision,!approvalModeChanging else{return}
            var next = approvalDisplay
            next.receive(state)
            if approvalDisplay != next { approvalDisplay = next }
            if approvalModeError != nil { approvalModeError = nil }
        }catch{
            guard revision==approvalModeChangeRevision,!approvalModeChanging else{return}
            if !approvalDisplay.stale { approvalDisplay.disconnected() }
        }
    }
    func selectComputerApprovalMode(_ full:Bool){
        guard !approvalModeChanging, let base = approvalDisplay.current,
              base.available, let generation = base.generation, full != base.fullPermissions || (full && base.personalAccess != true) else {return}
        permission="ask"
        approvalModeChanging=true;approvalModeError=nil;approvalModeChangeRevision+=1
        Task{[weak self] in
            guard let self else{return}
            defer{self.approvalModeChanging=false}
            do{
                let row=try await AgentSocket.request(["op":"computer_approval_mode_set","fullPermissions":full,"generation":generation,"revision":base.revision,"remember":full,"personalAccess":full])
                let state=try JSONDecoder().decode(PairedComputerApprovalMode.self,from:JSONSerialization.data(withJSONObject:row))
                self.approvalDisplay.receive(state)
            }catch{
                self.approvalDisplay.disconnected()
                self.approvalModeError="权限切换未确认，请检查连接和应用共享状态后重试。"
            }
        }
    }
    @Published var error:String?
    @Published var installing=false
    @Published var pairing=false
    @Published var pairingLink:String?
    @Published var pairFingerprint:String?
    @Published var phoneName:String?
    @Published var pairStatus=""
    @Published var showPair=false
    @Published var settingsRequest=0
    @Published var pairInSettings=false
    @Published var settingsPage:DesktopSettingsPage = .account
    @Published var showModelPicker=false
    @Published var showArchived=false
    @Published var focusSearch=0
    @Published var backendStatus:[String:String]=[:]
    @Published var reasoningEffort="none"
    @Published var showServiceNotice=false
    @Published var showInspector=false
    @Published var submitting=false
    @Published var remoteModelBusy=false
    lazy var nativeBridge=DesktopNativeModelBridge(store:self)
    private var nativeBridgeTask:Task<Void,Never>?
    private var pairingSocket:AgentSocket?
    private var pairGeneration=UUID()
    private let storage:URL
    private let preferences:UserDefaults
    let library:DesktopLibrary
    let cloud:DesktopCloudLibrary
    let skillLibrary:DesktopSkillLibrary
    @Published var nativeSkills:[AgentSkill]=[]
    @Published var nativeCapabilities:Set<Capability>=[.datetime,.calculator,.web,.device,.language]
    private var remoteChoices:[DesktopModelChoice]=[]
    private var nativeTasks:[UUID:Task<Void,Never>]=[:]
    private var nativeRuns:[UUID:(AgentRunner,UUID)]=[:]
    private var polling=false
    private var refreshBusy=false
    private var submitThread:UUID?
    private var savedDrafts:[UUID:String]=[:]
    private var newDraft=""
    private var savedDraftImages:[UUID:[ModelImage]]=[:]
    private var newImages:[ModelImage]=[]
    private var mediaJob:DesktopMediaJob?
    private let cloudMedia=DesktopCloudMedia()

    private func cacheDraft(){if let selected{savedDrafts[selected]=draft;savedDraftImages[selected]=draftImages}else{newDraft=draft;newImages=draftImages}}
    var thread:DesktopThread? { threads.first(where:{$0.id==selected}) }
    var currentTask:DesktopMessage? { thread?.messages.last(where:{$0.taskID != nil && ["queued","running"].contains($0.state)}) }
    var active:Bool { remoteModelBusy || submitting || currentTask != nil || !nativeTasks.isEmpty || library.mediaBusy }
    func voiceCorrectionCandidate(_ text:String) async -> String? {
        guard !active else{return nil}
        let preferred = model.flatMap { ["mlx","gguf"].contains($0.backend) ? $0.name:nil }
        return await library.speechCorrectionCandidate(text,preferredModelID:preferred)
    }
    func modelTitle(_ m:DesktopModelChoice)->String{if m.isCloudMedia{return cloud.mediaTitle(m)};return m.backend=="byok" ? cloud.entry(m.name)?.label ?? "云端模型":m.title}
    var modelReady:Bool { guard let model else{return false};if model.isCloudMedia{return cloud.mediaChoices.contains(model)};if model.isLocalMedia{return library.choices.contains(model)};if model.backend=="byok"{return cloud.entry(model.name) != nil};if model.backend=="mlx" || model.backend=="gguf"{return library.installed(model.name)};return online && protocolReady }
    var canSend:Bool { thread?.messages.last.map{!["queued","running"].contains($0.state) || $0.taskID != nil} != false && draft.count<=30_000 && modelReady && !active && (!draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || (!draftImages.isEmpty && model?.isMedia != true)) && (draftImages.isEmpty || (supportsImages && draftImages.count<=maxImages)) }
    var workspaceTitle:String {workspace?.lastPathComponent ?? "无工作区"}
    func settings(_ page:DesktopSettingsPage = .account) {settingsPage=page;settingsRequest+=1}
    // Remote connectivity belongs to the running application, not a window.
    // Closing the chat or Settings window must not tear down the native bridge.
    @Published var personalNodeEnabled=false
    @Published var personalNodeAssertion=false
    @Published var personalNodePrivateNetwork=false
    @Published var relayURL: String?
    @Published var relayCustomURL: String?
    @Published var relayManagedAvailable=false
    @Published var irohEnabled=false
    @Published var irohReady=false
    @Published var irohRelayOnline=false
    @Published var irohChanging=false
    func setIroh(_ enabled:Bool) async {
        guard !irohChanging else{return};irohChanging=true;defer{irohChanging=false}
        do{let result=try await AgentSocket.request(["op":"iroh_set","enabled":enabled]);guard result["type"] as? String=="iroh",let value=result["enabled"] as? Bool else{throw AgentConnectionError.protocolError("免费连接服务不可用")};irohEnabled=value;personalNodeError=nil;await refresh()}
        catch{personalNodeError=error.localizedDescription}
    }
    @Published var relayManagedEnabled=false
    @Published var relayManagedProvider: String?
    @Published var relayOnline=false
    @Published var relayChanging=false
    func setRelay(_ url:String) async {
        guard !relayChanging else{return};relayChanging=true;defer{relayChanging=false}
        do{let result=try await AgentSocket.request(["op":"relay_set","url":url.trimmingCharacters(in:.whitespacesAndNewlines)])
            guard result["type"] as? String == "relay" else{throw AgentConnectionError.protocolError("Relay 地址无效或服务不可用")};personalNodeError=nil;await refresh()
        }catch{personalNodeError=error.localizedDescription}
    }
    func setManagedRelay(_ enabled:Bool) async {
        guard !relayChanging else{return};relayChanging=true;defer{relayChanging=false}
        do{let result=try await AgentSocket.request(["op":"relay_managed_set","enabled":enabled])
            guard result["type"] as? String == "relay" else{throw AgentConnectionError.protocolError("托管连接服务不可用")};personalNodeError=nil;await refresh()
        }catch{personalNodeError=error.localizedDescription}
    }
    @Published var personalNodeNativeAttached=false
    @Published var personalNodeChanging=false
    @Published var personalNodeError:String?
    @Published var personalNodeLoginStatus="未检查"
    @Published var personalNodeLoginEnabled=false
    func refreshPersonalNodeLogin(){
        let service=SMAppService.mainApp
        personalNodeLoginEnabled=service.status == .enabled
        switch service.status {
        case .enabled:personalNodeLoginStatus="登录后自动启动"
        case .requiresApproval:personalNodeLoginStatus="等待系统登录项确认"
        case .notRegistered:personalNodeLoginStatus="未开启"
        case .notFound:personalNodeLoginStatus="系统未找到应用"
        @unknown default:personalNodeLoginStatus="未知状态"
        }
    }
    func setPersonalNodeLogin(_ enabled:Bool){
        do{if enabled{try SMAppService.mainApp.register()}else{try SMAppService.mainApp.unregister()};personalNodeError=nil}
        catch{personalNodeError=error.localizedDescription}
        refreshPersonalNodeLogin()
    }
    func setPersonalNode(_ enabled:Bool) async {
        guard !personalNodeChanging else{return};personalNodeChanging=true;defer{personalNodeChanging=false}
        do{
            let result=try await AgentSocket.request(["op":"personal_node_set","enabled":enabled])
            guard result["type"] as? String=="personal_node",let actual=result["enabled"] as? Bool else{throw AgentConnectionError.protocolError("持续在线协议未就绪")}
            personalNodeEnabled=actual;personalNodeAssertion=result["assertionRunning"] as? Bool ?? false;personalNodeError=nil
            await refresh()
        }catch{personalNodeError=error.localizedDescription}
    }
    func ensureNativeBridge(){
        guard nativeBridgeTask==nil else{return}
        let bridge=nativeBridge
        nativeBridgeTask=Task{await bridge.serve()}
    }
    func select(_ thread:DesktopThread) {
        cacheDraft();selected=thread.id;draft=savedDrafts[thread.id] ?? "";draftImages=savedDraftImages[thread.id] ?? [];error=nil;question=nil
        workspace=thread.workspacePath.map{URL(fileURLWithPath:$0)}
    }
    func changeThread(_ id:UUID, title:String?=nil, pin:Bool?=nil, archive:Bool?=nil) {
        guard let i=threads.firstIndex(where:{$0.id==id}) else{return}
        if let title, !title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {threads[i].title=String(title.trimmingCharacters(in:.whitespacesAndNewlines).prefix(120))}
        if let pin {threads[i].pinned=pin}
        if let archive {threads[i].archived=archive;if archive && selected==id{newThread()}}
        markHistory(id);save()
    }
    @Published private(set) var historyUndoCount=0
    private var historyUndoThreads:[DesktopThread]=[]
    func deleteThread(_ id:UUID) {_ = manageThreads([id],delete:true)}
    @discardableResult
    func manageThreads(_ ids:Set<UUID>,pin:Bool?=nil,archive:Bool?=nil,delete:Bool=false)->Bool{
        let records=threads.filter{ids.contains($0.id)}
        guard !records.isEmpty else{return false}
        if delete || archive==true{
            guard !records.contains(where:{t in
                submitThread==t.id || t.messages.contains(where:{["queued","running","waiting_approval","waiting_input","paused"].contains($0.state)})
            }) else{error="所选对话中有任务尚未结束，请先停止或等待完成。";return false}
        }
        if delete{
            historyUndoThreads=records;historyUndoCount=records.count
            threads.removeAll{ids.contains($0.id)}
        }else{
            for i in threads.indices where ids.contains(threads[i].id){
                if let pin{threads[i].pinned=pin}
                if let archive{threads[i].archived=archive}
            }
        }
        if (delete || archive==true),let selected,ids.contains(selected){newThread()}
        for record in records{markHistory(record.id)}
        error=nil;save();return true
    }
    func undoHistoryDeletion(){
        let existing=Set(threads.map(\.id))
        let restored=historyUndoThreads.filter{!existing.contains($0.id)}
        threads.append(contentsOf:restored)
        for record in restored{markHistory(record.id)}
        historyUndoThreads=[];historyUndoCount=0;save()
    }
    func chooseModel(_ m:DesktopModelChoice){
        guard models.contains(m),!active else{return}
        applyModel(m)
        preferences.set(m.id,forKey:"italk.desktop.model")
    }
    private func applyModel(_ m:DesktopModelChoice){
        model=m;configureMedia(m)
        reasoningEffort=m.backend=="byok" ? cloud.selectedEffort(m.name,stored:preferences.string(forKey:"italk.desktop.effort."+m.id)):"none"
    }
    var availableEfforts:[String]{guard let m=model,m.backend=="byok" else{return []};return cloud.effortLevels(m.name)}
    var reasoningMode:String{guard let m=model,m.backend=="byok" else{return "unknown"};return cloud.reasoningConfig(m.name).mode}
    var fixedThinking:Bool{reasoningMode=="always"}
    func setEffort(_ effort:String){guard let m=model,!active,availableEfforts.contains(effort) else{return};reasoningEffort=effort;sharedReasoning=effort != "none";preferences.set(effort,forKey:"italk.desktop.effort."+m.id)}
    func clearWorkspace(){workspace=nil;preferences.removeObject(forKey:"italk.native.workspace");saveWorkspace()}
    private func saveWorkspace(){if let selected,let i=threads.firstIndex(where:{$0.id==selected}){threads[i].workspacePath=workspace?.path;save()}}

    init(storage:URL=desktopNativeStorageDirectory(), preferences:UserDefaults = desktopNativePreferences()) {
        self.storage=storage;self.preferences=preferences
        self.sharedMemoryStore=try? MemoryStore(url:storage.appendingPathComponent("memory.json"))
        self.speakResponses=preferences.object(forKey:"italk.desktop.speakResponses") as? Bool ?? true
        self.autoListen=preferences.object(forKey:"italk.desktop.autoListen") as? Bool ?? true
        self.sharedReasoning=preferences.bool(forKey:"italk.desktop.sharedReasoning")
        self.profileCursor=preferences.data(forKey:"italk.desktop.profileCursor").flatMap{try? JSONDecoder().decode(PairedProfileCursor.self,from:$0)} ?? PairedProfileCursor()
        self.library=DesktopLibrary(root:storage.appendingPathComponent("ModelLibrary",isDirectory:true),defaults:preferences)
        self.cloud=DesktopCloudLibrary(defaults:preferences)
        self.skillLibrary=DesktopSkillLibrary(defaults:preferences)
        if let saved=preferences.array(forKey:"italk.desktop.nativeCapabilities") as? [String]{nativeCapabilities=Set(saved.compactMap(Capability.init(rawValue:)))}
        library.onChanged={ [weak self] in self?.updateChoices() }
        cloud.onChanged={ [weak self] in self?.updateChoices() }
        if let data=try? Data(contentsOf:storage.appendingPathComponent("threads.json")),let saved=try? JSONDecoder().decode([DesktopThread].self,from:data) {threads=saved.map{ t in var t=t;for i in t.messages.indices where t.messages[i].taskID?.hasPrefix("native:")==true && ["queued","running"].contains(t.messages[i].state){t.messages[i].state=t.messages[i].mediaStatus == nil ? "paused" : "cancelled"};return t}}
        if let path=preferences.string(forKey:"italk.native.workspace"), FileManager.default.fileExists(atPath:path){workspace=URL(fileURLWithPath:path)}
    }
    func openStorage(){try? FileManager.default.createDirectory(at:storage,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700]);NSWorkspace.shared.open(storage)}
    func openAgentLog(){let url=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/iTalk Agent/agent.log");if FileManager.default.fileExists(atPath:url.path){NSWorkspace.shared.open(url)}else{error="尚未找到 Agent 日志。"}}
    func save() {
        do {try FileManager.default.createDirectory(at:storage,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700]);let file=storage.appendingPathComponent("threads.json");try JSONEncoder().encode(threads).write(to:file,options:.atomic);try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)} catch {self.error="无法保存本地对话。"}
    }
    func newThread(){cacheDraft();selected=nil;draft=newDraft;draftImages=newImages;question=nil;error=nil;workspace=nil}
    func chooseWorkspace() {
        let panel=NSOpenPanel();panel.canChooseDirectories=true;panel.canChooseFiles=false;panel.allowsMultipleSelection=false;panel.prompt="选择工作区"
        if panel.runModal() == .OK,let url=panel.url {workspace=url;preferences.set(url.path,forKey:"italk.native.workspace");saveWorkspace()}
    }
    func setNativeCapability(_ cap:Capability,enabled:Bool){
        if enabled{nativeCapabilities.insert(cap)}else{nativeCapabilities.remove(cap)}
        preferences.set(nativeCapabilities.map(\.rawValue),forKey:"italk.desktop.nativeCapabilities")
    }
    func skillInventory()->(ToolRegistry,SkillCatalog){
        DesktopNativeRuntime.inventory(root:storage,enabled:nativeCapabilities,library:skillLibrary,includeDisabled:true)
    }
    func refreshAgentTools() async throws{
        let row=try await AgentSocket.request(["op":"agent_tools"])
        try applyAgentTools(row)
    }
    func setAgentTool(_ name:String,enabled:Bool) async throws{
        guard !active,runningTasks==0 else{throw AgentConnectionError.protocolError("请先结束正在运行的任务。")}
        let row=try await AgentSocket.request(["op":"agent_tool_set","name":name,"enabled":enabled])
        try applyAgentTools(row)
    }
    private func applyAgentTools(_ row:[String:Any])throws{
        guard row["type"] as? String=="agent_tools",let tools=row["tools"] as? [[String:Any]] else{throw AgentConnectionError.protocolError("电脑工具管理协议尚未就绪。")}
        agentToolInventory=tools.compactMap{r in
            guard let name=r["name"] as? String,let enabled=r["enabled"] as? Bool else{return nil}
            return DesktopAgentToolInfo(name:name,detail:r["description"] as? String ?? "",enabled:enabled,kind:r["kind"] as? String ?? "mac")
        }.sorted{$0.name<$1.name}
    }
    private func updateChoices(){
        let next=library.choices+cloud.choices+cloud.mediaChoices+remoteChoices
        if models != next{models=next}
        nativeBridge.changed()
        if let m=model,!models.contains(m){model=nil;reasoningEffort="none"}
        if model==nil,let initial=models.first(where:{$0.id==preferences.string(forKey:"italk.desktop.model")}) ?? models.first(where:{$0.backend=="mlx" || $0.backend=="gguf"}){applyModel(initial)}
        if let m=model,m.backend=="byok",!active{
            let normalized=cloud.selectedEffort(m.name,stored:preferences.string(forKey:"italk.desktop.effort."+m.id))
            if reasoningEffort != normalized{reasoningEffort=normalized}
        }
    }
    func refresh() async {
        guard !refreshBusy else{return};refreshBusy=true
        defer {if checking{checking=false};refreshBusy=false}
        do {
            let s=try await AgentSocket.request(["op":"status"])
            if !online{online=true}
            if let node=s["personalNode"] as? [String:Any] {
                personalNodeEnabled=node["enabled"] as? Bool ?? false
                personalNodeAssertion=node["assertionRunning"] as? Bool ?? false
            }
            personalNodePrivateNetwork=s["privateNetwork"] as? Bool ?? false
            let relay=s["relay"] as? [String:Any];relayURL=relay?["url"] as? String;relayOnline=relay?["online"] as? Bool ?? false
            relayCustomURL=relay?["mode"] == nil ? relayURL : relay?["customURL"] as? String
            relayManagedAvailable=relay?["managedAvailable"] as? Bool ?? false
            let iroh=s["iroh"] as? [String:Any];irohEnabled=iroh?["enabled"] as? Bool ?? false;irohReady=iroh?["ready"] as? Bool ?? false;irohRelayOnline=iroh?["relayOnline"] as? Bool ?? false
            relayManagedEnabled=relay?["managedEnabled"] as? Bool ?? false
            relayManagedProvider=relay?["managedProvider"] as? String
            personalNodeNativeAttached=s["nativeAttached"] as? Bool ?? false
            refreshPersonalNodeLogin()
            let ready=(s["desktopProtocol"] as? Int ?? 0)>=1
            if protocolReady != ready{protocolReady=ready}
            let nextName=(s["agent"] as? [String:Any])?["name"] as? String ?? "这台 Mac"
            if name != nextName{name=nextName}
            let taskCount=s["tasksRunning"] as? Int ?? 0
            if runningTasks != taskCount{runningTasks=taskCount}
            let nextBackendStatus:[String:String]=Dictionary(uniqueKeysWithValues:(s["backends"] as? [[String:Any]] ?? []).compactMap{ row in
                guard let id=row["id"] as? String else{return nil};return (id,row["available"] as? Bool==true ? "available":row["detail"] as? String ?? "unavailable")
            })
            if backendStatus != nextBackendStatus{backendStatus=nextBackendStatus}
            let choices=(s["backends"] as? [[String:Any]] ?? []).flatMap { row -> [DesktopModelChoice] in
                guard row["available"] as? Bool==true,let b=row["id"] as? String,["italk","ollama"].contains(b) else{return []}
                return (row["models"] as? [String] ?? []).map{DesktopModelChoice(backend:b,name:$0)}
            }.sorted{ $0.local != $1.local ? $0.local : $0.name<$1.name }
            if remoteChoices != choices{remoteChoices=choices;updateChoices()}
            if let d=try? await AgentSocket.request(["op":"devices"]) {let nextDevices:[PhoneDevice]=(d["devices"] as? [[String:Any]] ?? []).compactMap{ row in
                guard row["revokedAt"]==nil || row["revokedAt"] is NSNull,let id=row["id"] as? String else{return nil}
                return PhoneDevice(id:id,name:row["name"] as? String ?? "iPhone")
            };if devices != nextDevices{devices=nextDevices}}
            if let d=try? await AgentSocket.request(["op":"skills"]) {let nextSkills:[AgentSkill]=(d["skills"] as? [[String:Any]] ?? []).compactMap{ row in guard let n=row["name"] as? String else{return nil};return AgentSkill(name:n,detail:row["description"] as? String ?? "")};if skills != nextSkills{skills=nextSkills}}
            await refreshApprovals()
        } catch {if online{online=false};if protocolReady{protocolReady=false};if !remoteChoices.isEmpty{remoteChoices=[];updateChoices()}}
    }
    func refreshApprovals() async {
        if let d=try? await AgentSocket.request(["op":"approvals"]) {
            let next:[AgentApproval]=(d["approvals"] as? [[String:Any]] ?? []).compactMap {r in
                guard let id=r["id"] as? String,let tid=r["taskId"] as? String else{return nil}
                let detail=(r["detail"] as? [String:Any]).flatMap{try? JSONSerialization.data(withJSONObject:$0,options:[.sortedKeys,.prettyPrinted])}.flatMap{String(data:$0,encoding:.utf8)} ?? ""
                return AgentApproval(id:id,taskID:tid,summary:r["summary"] as? String ?? "操作授权",tool:r["tool"] as? String ?? "",detail:detail)
            }
            if approvals != next{approvals=next}
        }
    }
    func install() async {
        guard !installing else{return};installing=true;error=nil
        defer{installing=false}
        if online {
            do {
                let s=try await AgentSocket.request(["op":"status"])
                guard s["tasksRunning"] as? Int==0 else{error="有任务正在运行，请完成后再更新连接服务。";return}
                let t=try await AgentSocket.request(["op":"tasks"])
                guard !(t["tasks"] as? [[String:Any]] ?? []).contains(where:{["queued","running"].contains($0["state"] as? String ?? "")}) else{error="有任务尚未完成，暂不更新。";return}
            }catch{self.error=error.localizedDescription;return}
        }
        do {try await AgentService.installOrUpdate(); for _ in 0..<15 {try? await Task.sleep(for:.milliseconds(500));await refresh();if online&&protocolReady{break}};if !online || !protocolReady{error="服务尚未就绪，请检查后重试。"}}
        catch{self.error=error.localizedDescription}
    }
    func submit(voice:Bool=false,onCreated:((UUID)->Void)? = nil) async {
        guard canSend,let choice=model else{return}
        guard !voice || !choice.isMedia else{error="语音会话请选择对话模型。";return}
        let trimmed=draft.trimmingCharacters(in:.whitespacesAndNewlines)
        let text=trimmed.isEmpty ? "请描述这张图片。":trimmed
        let images=draftImages
        if choice.isCloudMedia {
            let alert=NSAlert();alert.messageText="向服务商提交生成任务？"
            alert.informativeText="提示词及参考图片将直接发送给 "+(cloud.parseProvider(choice.name)?.0.name ?? "所选服务商")+"，可能产生费用。停止本机等待不一定取消服务商任务。"
            alert.addButton(withTitle:"生成");alert.addButton(withTitle:"取消")
            guard alert.runModal() == .alertFirstButtonReturn else{return}
        }
        if choice.isLocalMedia,let a=DesktopCatalog.artifact(choice.name),a.totalBytes > Int64(ProcessInfo.processInfo.physicalMemory)*3/4 {
            let alert=NSAlert();alert.messageText="此模型内存需求较高";alert.informativeText="权重与运行缓存可能超过当前 Mac 的可用内存。确认仍要进行本机生成？"
            alert.addButton(withTitle:"继续");alert.addButton(withTitle:"取消")
            guard alert.runModal() == .alertFirstButtonReturn else{return}
        }
        var target=selected
        if target==nil || !threads.contains(where:{$0.id==target}) {let t=DesktopThread(title:String(text.prefix(38)),workspacePath:workspace?.path);threads.insert(t,at:0);target=t.id;selected=t.id}
        guard let id=target,let idx=threads.firstIndex(where:{$0.id==id}) else{return}
        if choice.isMedia {
            submitMedia(choice:choice,threadID:id,text:text,images:images,onCreated:onCreated)
            return
        }
        if ["mlx","gguf","byok"].contains(choice.backend) {
            submitNative(choice:choice,threadID:id,text:text,images:images,voice:voice,onCreated:onCreated)
            return
        }
        submitting=true;submitThread=id;error=nil
        defer{submitting=false;submitThread=nil}
        let history=threads[idx].messages.filter{!$0.text.isEmpty && $0.state=="completed"}.suffix(40).map{["role":$0.role,"text":String($0.text.prefix(30_000))]}
        var body:[String:Any]=["backend":choice.backend,"model":choice.name,"prompt":text,"history":history,"permissionMode":permission,"title":String(text.prefix(80))]
        if let workspace {body["cwd"]=workspace.path}
        if reasoningEffort != "none" {body["reasoningEffort"]=reasoningEffort}
        do {
            let result=try await AgentSocket.request(["op":"desktop_create","key":UUID().uuidString,"body":body])
            guard let task=result["task"] as? [String:Any],let taskID=task["id"] as? String else{throw AgentConnectionError.protocolError("任务未成功创建。")}
            guard let i=threads.firstIndex(where:{$0.id==id}) else{return}
            threads[i].messages.append(DesktopMessage(role:"user",text:text))
            let response=DesktopMessage(role:"assistant",text:"",taskID:taskID,state:"queued")
            threads[i].messages.append(response)
            threads[i].date=Date()
            savedDrafts[id]=nil;newDraft="";if selected==id && draft.trimmingCharacters(in:.whitespacesAndNewlines)==text {draft=""}
            markHistory(id);save();onCreated?(response.id);await poll()
        } catch {self.error=error.localizedDescription}
    }
    var supportsImages:Bool {
        guard let m=model else{return false}
        if m.isCloudMedia,let (_,id)=cloud.parseProvider(m.name){
            return m.isVideo ? DesktopVideoModelCatalog.all.first{$0.id==id}?.supportsImageToVideo == true : DesktopImageModelCatalog.all.first{$0.id==id}?.supportsEditing == true
        }
        return m.backend=="mlx" && library.supportsLocalVision(m.name)
    }
    var maxImages:Int{model?.isVideo==true ? 2:3}
    func chooseImages(){
        guard !active,supportsImages else{error="请选择支持图像理解或参考图生成的模型。";return}
        let panel=NSOpenPanel();panel.canChooseFiles=true;panel.canChooseDirectories=false;panel.allowsMultipleSelection=true;panel.allowedContentTypes=[.image];panel.prompt="添加图片"
        guard panel.runModal() == .OK else{return}
        for url in panel.urls.prefix(max(0,maxImages-draftImages.count)){
            do{
                let size=(try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize) ?? 0
                guard size>0,size<=50*1024*1024,
                      let source=CGImageSourceCreateWithURL(url as CFURL,nil),
                      let image=CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:1536] as CFDictionary)
                else{throw AgentConnectionError.protocolError("无法读取图片或图片文件过大。")}
                let bitmap=NSBitmapImageRep(cgImage:image)
                var data:Data?
                for quality in [0.85,0.65,0.45,0.25]{
                    if let value=bitmap.representation(using:.jpeg,properties:[.compressionFactor:quality]),value.count<=900_000{data=value;break}
                }
                guard let data else{throw AgentConnectionError.protocolError("图片压缩后仍超过大小限制。")}
                let id=UUID()
                let dir=storage.appendingPathComponent("Attachments",isDirectory:true)
                try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                let dest=dir.appendingPathComponent(id.uuidString+".jpg")
                try data.write(to:dest,options:.atomic)
                try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:dest.path)
                draftImages.append(ModelImage(attachmentId:id,filePath:dest.path,pixelWidth:image.width,pixelHeight:image.height))
            }catch{self.error=error.localizedDescription}
        }
    }
    func removeDraftImage(_ id:UUID){draftImages.removeAll{$0.attachmentId==id}}
    var ratios:[String]{
        guard let m=model,m.isCloudMedia,let (_,id)=cloud.parseProvider(m.name) else{return []}
        return m.isVideo ? DesktopVideoModelCatalog.all.first{$0.id==id}?.supportedAspectRatios ?? [] : DesktopImageModelCatalog.all.first{$0.id==id}?.supportedAspectRatios ?? []
    }
    var selectedVideo:DesktopVideoModelDescriptor?{
        guard let m=model,m.backend=="cloudVideo",let (_,id)=cloud.parseProvider(m.name) else{return nil}
        return DesktopVideoModelCatalog.all.first{$0.id==id}
    }
    private func configureMedia(_ m:DesktopModelChoice){
        if let v=selectedVideo{mediaOptions=DesktopMediaOptions(ratio:v.supportedAspectRatios.first ?? "16:9",resolution:v.defaultResolution,duration:v.defaultDuration,audio:v.supportsAudio)}
        else{mediaOptions=DesktopMediaOptions()}
    }
    func mediaURL(_ path:String)->URL?{
        let u=URL(fileURLWithPath:path).standardizedFileURL
        guard u.path.hasPrefix(storage.appendingPathComponent("GeneratedMedia",isDirectory:true).standardizedFileURL.path+"/"),FileManager.default.fileExists(atPath:u.path) else{return nil}
        return u
    }
    private func submitMedia(choice:DesktopModelChoice,threadID:UUID,text:String,images:[ModelImage],onCreated:((UUID)->Void)?){
        guard nativeTasks.isEmpty,let index=threads.firstIndex(where:{$0.id==threadID}) else{return}
        let mid=UUID(),options=mediaOptions
        threads[index].messages.append(DesktopMessage(role:"user",text:text,images:images.isEmpty ? nil:images))
        threads[index].messages.append(DesktopMessage(id:mid,role:"assistant",text:"",taskID:"native:"+mid.uuidString,state:"running",mediaStatus:"正在准备生成…"))
        threads[index].date=Date();savedDrafts[threadID]=nil;savedDraftImages[threadID]=nil;newDraft="";newImages=[]
        if selected==threadID{draft="";draftImages=[]}
        error=nil;save()
        nativeTasks[mid]=Task{[weak self] in
            guard let self else{return}
            defer{self.nativeTasks[mid]=nil;self.mediaJob=nil;self.save()}
            do{
                let result:URL
                if choice.isLocalMedia {
                    guard let artifact=DesktopCatalog.artifact(choice.name) else{throw AgentConnectionError.protocolError("模型不存在")}
                    let job=DesktopMediaJob();self.mediaJob=job
                    let monitor=Task{
                        while !Task.isCancelled{
                            self.editNative(mid){$0.mediaStatus=job.status;$0.lastSeq+=1}
                            try? await Task.sleep(for:.milliseconds(500))
                        }
                    }
                    defer{monitor.cancel()}
                    await job.start(artifact:artifact,library:self.library,prompt:text)
                    try Task.checkCancellation()
                    guard let url=job.result else{throw AgentConnectionError.protocolError(job.status)}
                    result=url
                }else{
                    guard let (provider,id)=self.cloud.parseProvider(choice.name),self.cloud.mediaChoices.contains(choice) else{throw AgentConnectionError.protocolError("服务商未配置")}
                    let key=try self.cloud.providerKey(provider)
                    let refs=try images.map{try Data(contentsOf:URL(fileURLWithPath:$0.filePath))}
                    let dir=self.storage.appendingPathComponent("GeneratedMedia",isDirectory:true).appendingPathComponent(mid.uuidString,isDirectory:true)
                    try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                    if choice.isVideo,let model=DesktopVideoModelCatalog.all.first(where:{$0.id==id && $0.service==provider}){
                        result=try await self.cloudMedia.video(model:model,key:key,prompt:text,options:options,refs:refs,destination:dir.appendingPathComponent("video.mp4")){status in
                            self.editNative(mid){$0.mediaStatus=status;$0.lastSeq+=1}
                        }
                    }else if let model=DesktopImageModelCatalog.all.first(where:{$0.id==id && $0.service==provider}){
                        self.editNative(mid){$0.mediaStatus="正在生成图片…"}
                        result=try await self.cloudMedia.image(model:model,key:key,prompt:text,ratio:options.ratio,refs:refs,destination:dir.appendingPathComponent("image.png"))
                    }else{throw AgentConnectionError.protocolError("媒体模型不存在")}
                }
                try Task.checkCancellation()
                self.editNative(mid){$0.generatedFile=result.path;$0.mediaStatus="生成完成";$0.state="completed";$0.lastSeq+=1}
            }catch is CancellationError{self.editNative(mid){$0.state="cancelled";$0.mediaStatus=choice.isCloudMedia ? "已停止本机等待，服务商任务可能仍在运行。":"已取消"}}
            catch{self.editNative(mid){$0.state="failed";$0.mediaStatus=error.localizedDescription};self.error=error.localizedDescription}
        }
        onCreated?(mid)
    }
    private func editNative(_ id:UUID,_ edit:(inout DesktopMessage)->Void){
        guard let ti=threads.firstIndex(where:{$0.messages.contains(where:{$0.id==id})}),let mi=threads[ti].messages.firstIndex(where:{$0.id==id}) else{return}
        edit(&threads[ti].messages[mi]);markHistory(threads[ti].id)
    }
    private func submitNative(choice:DesktopModelChoice,threadID:UUID,text:String,images:[ModelImage],voice:Bool,onCreated:((UUID)->Void)?){
        guard nativeTasks.isEmpty,let index=threads.firstIndex(where:{$0.id==threadID}) else{return}
        let history=threads[index].messages.filter{!$0.text.isEmpty && $0.state=="completed"}.suffix(40).compactMap{m -> ModelMessage? in
            guard let role=ModelMessage.Role(rawValue:m.role) else{return nil}
            return ModelMessage(role:role,text:m.text)
        }
        let mid=UUID()
        threads[index].messages.append(DesktopMessage(role:"user",text:text,images:images.isEmpty ? nil:images))
        threads[index].messages.append(DesktopMessage(id:mid,role:"assistant",text:"",taskID:"native:"+mid.uuidString,state:"queued"))
        threads[index].date=Date();savedDrafts[threadID]=nil;newDraft=""
        if selected==threadID{draft="";draftImages=[]};savedDraftImages[threadID]=nil;newImages=[]
        error=nil;markHistory(threadID);save()
        let scope=choice.backend=="byok" ? cloud.usageScope(choice.name):nil
        let effort=reasoningEffort
        let thinking=effort != "none" || sharedReasoning,caps=memorySettings.enabled && sharedProfile?.memoryActive == true ? nativeCapabilities.union([.memory]) : nativeCapabilities,readOnly=permission=="readOnly"
        nativeTasks[mid]=Task{ [weak self] in
            guard let self else{return}
            defer{
                if let (_,rid)=self.nativeRuns[mid]{DesktopComputerUseFeedback.shared.endLocalSession(id:rid.uuidString)}
                self.nativeTasks[mid]=nil;self.nativeRuns[mid]=nil;self.save()
            }
            do{
                let provider:any ModelProvider
                if choice.backend=="byok"{provider=try self.cloud.provider(choice.name,effort:effort)}
                else{provider=try await self.library.provider(for:choice.name)}
                try Task.checkCancellation()
                if !images.isEmpty && (!provider.descriptor.capabilities.visionInput || provider.descriptor.capabilities.sendsContentOffDevice){throw AgentConnectionError.protocolError("请选择支持本地图像理解的模型。")}
                let (runner,skills)=try await DesktopNativeRuntime.make(provider:provider,root:self.storage,enabled:caps,readOnly:readOnly,library:self.skillLibrary,memory:self.sharedMemoryStore,approvalPolicy:{[weak self] in
                    try await MainActor.run {
                        guard let self,self.permission=="ask",!self.approvalModeChanging,self.approvalModeError==nil else{throw ToolFailure("权限切换尚未确认，未提交电脑操作。",retryable:false,code:"approval_mode_changed")}
                        guard let current = self.approvalDisplay.current else {
                            throw ToolFailure("电脑权限待重新确认，未提交操作。", retryable:false, code:"approval_mode_unavailable")
                        }
                        return current.available && current.fullPermissions
                    }
                },auxiliaryVision:{ [weak modelLibrary=self.library] in
                    try await modelLibrary?.screenVisionProvider()
                })
                self.nativeSkills=skills
                // Before a new turn, park any orphaned computer generation
                // in this conversation using only the original host receipts.
                for stale in await runner.activeRuns() where stale.conversationId==threadID {
                    if await runner.recoverInterruptedComputerRun(stale.runId),
                       let recovered=await runner.snapshot(stale.runId),
                       let tag=stale.tag.flatMap(UUID.init(uuidString:)) {
                        self.editNative(tag){m in m.state="paused";m.text=recovered.finalText ?? m.text}
                    }
                }
                let events=AgentPresentationBuffer.stream(await runner.bus.subscribeLossless(conversationId:threadID),interval:.milliseconds(40))
                let rid=try await runner.start(conversationId:threadID,context:Array(history)+[ModelMessage(role:.user,text:text,images:images)],source:voice ? "voice":"text",tag:mid.uuidString,selectedProvider:provider,selectedReasoning:thinking)
                self.nativeRuns[mid]=(runner,rid)
                if Task.isCancelled{await runner.cancel(rid);throw CancellationError()}
                self.editNative(mid){$0.state="running"}
                for await e in events where e.runId==rid{
                    if Task.isCancelled {await runner.cancel(rid);throw CancellationError()}
                    self.editNative(mid){m in
                        m.lastSeq=e.sequence
                        switch(e.type,e.payload){
                        case(.companionSegment,.segment(let segment)):m.tone=segment.label
                        default:m.project(e)
                        }
                    }
                    if [.runCompleted,.runFailed,.runCancelled].contains(e.type){break}
                }
                try Task.checkCancellation()
                let snapshot=await runner.snapshot(rid)
                if let snapshot, choice.backend=="byok"{self.cloud.recordUsage(snapshot.usage,model:choice.name,scope:scope)}
                self.editNative(mid){m in
                    if let final=snapshot?.finalText{m.text=final}
                    m.state=snapshot?.state == .completed ? "completed":snapshot?.state == .cancelled ? "cancelled":"failed"
                    if let reason=snapshot?.failure{m.traces.append(reason)}
                }
            }catch is CancellationError{self.editNative(mid){$0.state="cancelled"}}
            catch{self.editNative(mid){$0.state="failed";$0.traces.append(error.localizedDescription)};self.error=error.localizedDescription}
        }
        onCreated?(mid)
    }
    func nativeAction(messageID:UUID,component:UIComponent,action:UIAction,payload:JSONValue = .null) async{
        guard let (runner,run)=nativeRuns[messageID],run==component.runId,action.requires <= .userTap else{return}
        do{try await runner.submit(UIActionResponse(runId:run,componentId:component.id,componentRevision:component.revision,actionId:action.id,idempotencyKey:UUID().uuidString,payload:payload))}
        catch{self.error=error.localizedDescription}
    }
    func poll() async {
        guard online,protocolReady,!polling else{return};polling=true;defer{polling=false}
        let work=threads.flatMap{$0.messages}.filter{$0.taskID != nil && !($0.taskID?.hasPrefix("native:") ?? false) && ["queued","running"].contains($0.state)}
        var changed=false
        for m in work {
            guard let id=m.taskID else{continue}
            do {
                let result=try await AgentSocket.request(["op":"desktop_events","id":id,"after":m.lastSeq])
                guard let ti=threads.firstIndex(where:{$0.messages.contains(where:{$0.id==m.id})}),let mi=threads[ti].messages.firstIndex(where:{$0.id==m.id}) else{continue}
                var value=threads[ti].messages[mi]
                for e in result["events"] as? [[String:Any]] ?? [] {
                    guard let seq=e["seq"] as? Int,seq>value.lastSeq else{continue}
                    let d=e["data"] as? [String:Any] ?? [:]
                    switch e["type"] as? String {
                    case "text":value.text += d["text"] as? String ?? ""
                    case "reasoning":value.reasoning += d["text"] as? String ?? ""
                    case "tool_call":value.traces.append(d["summary"] as? String ?? d["name"] as? String ?? "运行工具")
                    case "tool_result":value.traces.append(d["preview"] as? String ?? "工具执行完成")
                    case "status":if let s=d["message"] as? String{value.traces.append(s)}
                    case "approval_requested":await refreshApprovals()
                    case "question_requested":if let q=d["questionId"] as? String{question=AgentQuestion(id:q,text:d["question"] as? String ?? "",choices:d["choices"] as? [String] ?? [])}
                    case "question_answered":question=nil
                    case "failed":value.traces.append(d["message"] as? String ?? "任务失败")
                    default:break
                    }
                    value.lastSeq=seq
                }
                if let task=result["task"] as? [String:Any], let last=task["lastSeq"] as? Int, value.lastSeq>=last {value.state=task["state"] as? String ?? value.state}
                if value.lastSeq != m.lastSeq || value.state != m.state {threads[ti].messages[mi]=value;markHistory(threads[ti].id);changed=true}
            }catch{self.error=error.localizedDescription}
        }
        if changed{save()}
    }
    func stop(messageID:UUID? = nil) async {
        let message=messageID.map{target in threads.lazy.flatMap{$0.messages}.first(where:{$0.id==target && ["queued","running"].contains($0.state)})} ?? currentTask
        guard let id=message?.taskID else{return}
        if id.hasPrefix("native:"),let mid=message?.id {
            mediaJob?.cancel()
            nativeTasks[mid]?.cancel()
            if let (runner,run)=nativeRuns[mid]{await runner.cancel(run)}
            return
        }
        do{_ = try await AgentSocket.request(["op":"desktop_cancel","id":id]);await poll()}catch{self.error=error.localizedDescription}
    }
    func resolve(_ a:AgentApproval,allow:Bool) async {
        do{
            let result=try await AgentSocket.request(["op":"resolve","id":a.id,"decision":allow ? "approve":"decline","scope":"once"])
            await refreshApprovals()
            guard let approval=result["approval"] as? [String:Any],approval["id"] as? String==a.id,approval["state"] as? String == (allow ? "approved":"declined") else {
                self.error="审批已在另一端处理或失效，请查看最新状态。";return
            }
        }catch{self.error=error.localizedDescription}
    }
    func answer(_ text:String) async {
        guard let q=question,!text.isEmpty else{return}
        do{_ = try await AgentSocket.request(["op":"desktop_question","id":q.id,"answer":text]);question=nil;questionDraft=""}catch{self.error=error.localizedDescription}
    }
    func openPair(inSettings:Bool=false){guard !showPair else{return};pairInSettings=inSettings;showPair=true;Task{await refresh()}}
    func beginPair() {
        cancelPair();pairing=true;pairStatus="正在生成二维码…"
        let generation=UUID();pairGeneration=generation
        DispatchQueue.global(qos:.userInitiated).async {
            do {
                let socket=try AgentSocket(timeout:315)
                DispatchQueue.main.async {if self.pairGeneration==generation{self.pairingSocket=socket}else{socket.interrupt()}}
                try socket.send(["op":"pair"])
                while true {
                    let data=try socket.next()
                    let event=try JSONSerialization.jsonObject(with:data) as? [String:Any] ?? [:]
                    let type=event["type"] as? String ?? ""
                    DispatchQueue.main.async {if self.pairGeneration==generation{self.receivePair(event)}}
                    if ["paired","expired","error"].contains(type){break}
                }
            } catch {DispatchQueue.main.async{if self.pairGeneration==generation{self.pairing=false;self.pairStatus=error.localizedDescription;self.pairingSocket=nil}}}
        }
    }
    private func receivePair(_ event:[String:Any]) {
        switch event["type"] as? String {
        case "qr":pairingLink=event["uri"] as? String;pairStatus="使用手机 iTalk 扫码连接"
        case "confirm":pairFingerprint=event["fingerprint"] as? String;phoneName=event["phoneName"] as? String;pairingLink=nil;pairStatus="核对安全码"
        case "paired":cancelPair();pairStatus="连接成功";Task{await refresh()}
        case "expired":cancelPair();pairStatus="二维码已过期，请重新生成。"
        case "error":cancelPair();pairStatus=event["code"] as? String ?? "配对失败"
        default:break
        }
    }
    func confirmPair(_ approve:Bool) {
        guard pairFingerprint != nil,let socket=pairingSocket else{return}
        pairFingerprint=nil
        do {try socket.send(["op":"answer","approve":approve]);if !approve{cancelPair()}else{pairStatus="正在建立连接…"}}catch{cancelPair();pairStatus=error.localizedDescription}
    }
    func cancelPair(){pairGeneration=UUID();pairingSocket?.interrupt();pairingSocket=nil;pairing=false;pairingLink=nil;pairFingerprint=nil;phoneName=nil;pairStatus=""}
    func revoke(_ d:PhoneDevice) async {do{_ = try await AgentSocket.request(["op":"revoke","id":d.id]);await refresh()}catch{self.error=error.localizedDescription}}
}
