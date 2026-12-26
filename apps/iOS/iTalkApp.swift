import SwiftUI
import UserNotifications
import AssistantCore
import AgentRuntime


@main struct iTalkApp: App {
    @State private var model = AppModel()
    @State private var localModels: LocalModelCenter
    @State private var library = ConversationLibrary(historyEnabled: false)
    @State private var neuralVoice: NeuralVoiceCenter
    @State private var neuralOutput: NeuralSpeechOutput?
    @AppStorage(NeuralVoiceCenter.speedKey) private var speechSpeed = 1.0
    @State private var activity = AgentActivityController()
    // Claude contracts (see WORK_COORDINATION.md): one object per UI-facing domain.
    @State private var modelCenter: ModelCenter
    @State private var skillRegistry = SkillRegistryCenter()
    @State private var accountCenter = AccountCenter()
    @State private var remoteDevices = RemoteDeviceCenter()
    @State private var memoryCenter = MemoryCenter()
    @State private var speechProbeFinished = false

    init() {
        let local = LocalModelCenter(), voices = NeuralVoiceCenter()
        _localModels = State(initialValue: local)
        _neuralVoice = State(initialValue: voices)
        _modelCenter = State(initialValue: ModelCenter(local: local, voices: voices))
    }

    /// Claude hook: one skill/tool registry, permission authority and runner for every model and conversation.
    @MainActor private func connectAgentPlatform() {
        let platform = AgentPlatform.shared
        let lib = library
        memoryCenter.bind(platform: platform)
        let models = localModels
        platform.webConsent = { [weak model] in model?.grants.contains(.research) == true }
        platform.webCredential = { [weak models, weak model] route in
            guard model?.grants.contains(.research) == true, model?.grants.contains(.cloudAI) == true else { return nil }
            return await models?.searchCredential(route)
        }
        models.pairedVisionDevices=remoteDevices
        platform.configure(memory: memoryCenter.hooks(),
            attachmentURL: { id in await lib.attachmentFile(id) },
            searchConversations: { q in await lib.search(q).map { ($0.conversation.id, $0.conversation.title, $0.snippet) } },
            preferredImageModelId: { await MainActor.run { models.selectedImageModelId } },
            preferredVideoModelId: { await MainActor.run { models.selectedVideoModelId } },
            latestAttachmentData: { conversationId in
                guard let messages = try? await lib.store.messages(conversationId),
                      let lastImgId = messages.reversed().flatMap(\.imageIds).first,
                      let url = await lib.attachmentFile(lastImgId) else { return nil }
                return try? Data(contentsOf: url)
            },
            scopedAttachmentURL: { conversationId, attachmentId in
                guard let record = try? await lib.store.attachment(attachmentId), record.conversationId == conversationId else { return nil }
                return await lib.attachmentFile(attachmentId)
            },
            localVision: { data, question in
                try await models.inspectLocalImage(data, question: question)
            }, localLiveVision: { data, question in
                try await models.inspectLocalImage(data, question: question, realtime: true)
            }, attachmentVision: { data, question, realtime in
                let cloud = await models.visionUsesCloud
                let answer = try await models.inspectConfiguredImage(data, question: question, realtime: realtime)
                return (answer, cloud)
            }, cameraVision: { data, question, realtime in
                let cloud = await models.videoUsesCloud
                let answer = try await models.inspectConfiguredImage(data, question: question, realtime: realtime, camera: true)
                return (answer, cloud)
            }, remoteDevices: remoteDevices)
        platform.recordFinal = { [weak lib, weak model] tag, text, failed, cancelled, modelId in
            guard let lib, let turn = UUID(uuidString: tag) else { return }
            let privateAnswer = MandarinRouter.isPotentiallySensitive(text) && model?.grants.contains(.healthMemory) != true
            await lib.recordAssistant(turnId: turn, text: text, final: !failed && !cancelled, failed: failed, modelId: modelId, sessionOnly: privateAnswer)
            model?.receiveStoredFinal(turn: turn, text: text, failed: failed, cancelled: cancelled)
        }
        platform.recordLiveText = { [weak lib, weak model] turn, text in
            model?.receiveReattachedText(turn: turn, text: text)
            guard let model, model.grants.contains(.healthMemory) || !MandarinRouter.isPotentiallySensitive(text) else { return }
            lib?.recordLiveAssistant(turnId: turn, text: text)
        }
        platform.recordPresentation = { [weak lib,weak model,weak remoteDevices] turn,trace,cards,run,sequence in
            guard let lib,let model,let remoteDevices,lib.liveSyncEnabled?() == true,
                  let data=try? PairedContentCodec.encode(trace),data.count<=2_000_000 else{return}
            // IT1225-STEPS (AssistantCore/Conversation.swift). A draft remains subject
            // to the same sharing check after its first tool takes ownership.
            if !model.grants.contains(.healthMemory) {
                var visible = trace.reasoning.map(\.text)
                if let draft = trace.draftText { visible.append(draft) }
                if let notes = trace.toolNarrations { visible.append(contentsOf: notes.values) }
                guard !MandarinRouter.isPotentiallySensitive(visible.joined(separator: " ")) else { return }
            }
            let links=Dictionary(remoteDevices.chatTasks(for:turn).compactMap { t in remoteDevices.chatTaskCallIDs[t.id].map { ($0,t.id) } },uniquingKeysWith:{_,last in last})
            // Cards are presentation-only on the receiving device. Host approval
            // is independently verified against the actual task's approval.
            lib.recordLivePresentation(turnId:turn,presentation:.init(trace:data,components:cards,taskLinks:links.isEmpty ? nil:links,runId:run,sequence:sequence))
        }
        lib.liveSyncEnabled = { [weak remoteDevices] in remoteDevices?.profileHistoryEnabled == true && remoteDevices?.profileDeviceID != nil }
        lib.onPairedHistoryChanged = { [weak lib, weak model] id in
            guard let lib, let model, lib.currentId == id, !AgentPlatform.shared.activeConversations.contains(id) else { return }
            let turns = await lib.readTurns(id)
            guard lib.currentId == id, !AgentPlatform.shared.activeConversations.contains(id) else { return }
            model.conversation = turns
        }
        platform.handoffAudio = { [weak model] turn, tool in await model?.yieldAudioToSystem(turn: turn, tool: tool) }
        platform.loadTraces()
        lib.willDelete = { [weak models] id in models?.cancel(conversationId: id) }
        model.lifecycle = { [weak models, weak model] background in
            Task { @MainActor in
                if background {
                    let isCloudOrImage = (models?.usesCloud ?? false)
                        || (models?.usesImageModel ?? false)
                        || (models?.usesVideoModel ?? false)
                        || !GeneratedImageStore.shared.activeJobs.isEmpty
                        || !GeneratedVideoStore.shared.activeJobs.isEmpty
                    await platform.didEnterBackground(
                        localModel: !isCloudOrImage,
                        isTurnActive: {
                            let phase = model?.session.phase
                            return phase == .thinking || phase == .synthesizing || phase == .speaking
                        }
                    )
                } else {
                    await platform.willEnterForeground()
                }
            }
        }
        activity.track(model: model, platform: platform, library: library, localModels: localModels)
    }

    private var isolatedSpeechProbe: Bool {
        false
    }

    var body: some Scene {
        WindowGroup {
            normalContent
        }
    }

    private var normalContent:some View {
            Group {
                if isolatedSpeechProbe {
                    // The ordinary assistant view auto-starts the microphone
                    // and can launch real inference while a benchmark runs.
                    // Keep the probe in an isolated foreground UI instead.
                    VStack(spacing: 16) {
                        if speechProbeFinished { Image(systemName: "checkmark.circle") }
                        else { ProgressView() }
                        Text(speechProbeFinished ? "本地语音测试已结束" : "本地语音性能测试")
                        Text("测试期间不启动麦克风或相机").font(.footnote).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                AssistantView()
                }
            }
                .environment(model).environment(localModels).environment(library).environment(neuralVoice)
                .environment(modelCenter).environment(skillRegistry).environment(accountCenter).environment(remoteDevices).environment(memoryCenter)
                .task {
                    guard !isolatedSpeechProbe else { return }
                    while !Task.isCancelled {
                        await remoteDevices.syncComputerApprovalMode()
                        // IT-1222-HANDOFF. Path changes trigger an immediate check.
                        do { try await Task.sleep(for:.seconds(remoteDevices.approvalDisplay.stale ? 8 : 3)) } catch { break }
                    }
                }
                .task {
                    guard !isolatedSpeechProbe else { return }
                    while !Task.isCancelled {
                        await remoteDevices.syncProfile(model: model, memory: memoryCenter, skills: skillRegistry, historyEnabled: library.historyEnabled)
                        try? await Task.sleep(for: .seconds(4))
                    }
                }
                .task {
                    guard !isolatedSpeechProbe else { return }
                    while !Task.isCancelled {
                        await remoteDevices.syncPairedContent(library: library, skills: skillRegistry)
                        try? await Task.sleep(for: .seconds(12))
                    }
                }
                .task {
                    guard !isolatedSpeechProbe else { return }
                    while !Task.isCancelled {
                        await remoteDevices.syncLiveHistory(library: library)
                        do { try await Task.sleep(for: .milliseconds(250)) } catch { break }
                    }
                }
                .task {
                    library.setHistoryEnabled(model.grants.contains(.history))
                    localModels.library = library
                    model.localChat = localModels
                    model.conversationBackend = library
                    model.companion = { CompanionSignalHub.shared.note($0) }
                    connectAgentPlatform()
                    accountCenter.bind(model: model, local: localModels)
                    remoteDevices.account = accountCenter
                    await memoryCenter.load(legacy: model.archive.memories)
                    await modelCenter.refresh()
                    await skillRegistry.refresh()
                    Task { await accountCenter.restoreSessionIfPresent() }
                    let uiOnly = false
                    if !uiOnly {
                        neuralVoice.audioModels = localModels
                        localModels.speechConsent = { [weak model] sensitive in
                            guard let model else { return false }
                            return model.grants.contains(.cloudAI) && model.grants.contains(.cloudVoice)
                                && (!sensitive || model.grants.contains(.cloudHealth))
                        }
                        let output = NeuralSpeechOutput(center: neuralVoice); neuralOutput = output
                        model.neuralSpeech = output
                        // Preload/compile CoreML speech graphs on launch so the first tap to speak starts immediately.
                        Task { try? await Task.sleep(for: .milliseconds(800)); if !neuralVoice.cloudSelected { neuralVoice.warmUp() } }
                    }
                    await library.importLegacy(model.archive.history)
                }
                .onChange(of: speechSpeed) { _, speed in neuralOutput?.updatePlaybackSpeed(speed) }
                .onChange(of: model.grants.contains(.history)) { _, on in library.setHistoryEnabled(on) }
    }
}
