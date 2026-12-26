import Foundation
import Observation
import AVFoundation
#if os(iOS)
import UIKit
import AgentRuntime
#endif
import OSLog
import AssistantCore

private enum SpeechPreparationInput: Sendable {
    case update(String), finish(String)
}

@MainActor @Observable final class AppModel {
    var session = VoiceSession() {
        didSet {
            #if os(iOS)
            if oldValue.generation != session.generation || (oldValue.phase == .thinking && session.phase != .thinking) {
                stopCallCue()
            }
            #endif
            if oldValue.phase != session.phase {
                sessionPhase = session.phase
                #if os(iOS)
                if voice.isActive || duplexRun != nil {
                    RuntimeLogStore.shared.log(.info, category: "voice-input", "phase_changed", detail: "from=\(oldValue.phase.rawValue) to=\(session.phase.rawValue) turn=\(voice.turn)")
                }
                #endif
            }
            guard companion != nil, oldValue.phase != session.phase || oldValue.generation != session.generation else { return }
            companion?(.session(old: oldValue, new: session, conversation: conversationBackend?.currentId, spoken: companionSpoken))
        }
    }
    /// UI status subscribers must not invalidate on every mutation of answer text.
    private(set) var sessionPhase: VoicePhase = .idle
    /// The iPhone's companion hub listens here (nil elsewhere). Notifications only; see `CompanionNote`.
    @ObservationIgnored var companion: ((CompanionNote) -> Void)?
    #if os(iOS)
    @ObservationIgnored var liveFrameSource: (() -> LiveVisualFrame?)?
    @ObservationIgnored var liveFrameResolver: ((LiveVisualFrame, String) async -> LiveVisualFrame)?
    @ObservationIgnored private var preparedSpeechID: UUID?
    @ObservationIgnored private var speechTurnWarmTask: Task<Void, Never>?
    @ObservationIgnored private var videoSpeakerProfile: VideoSpeakerProfile?
    @ObservationIgnored private var videoSpeakerTask: Task<Void, Never>?
    private(set) var videoSpeakerReady = false
    private(set) var videoSpeakerBusy = false
    private var videoSpeakerEnrolling = false
    private(set) var videoSpeakerStatus: String?
    var videoSpeakerModelDownloaded: Bool { VideoSpeakerModel.downloaded }
    private var videoIdentityActive: Bool { videoSpeakerProfile != nil }

    func prepareVideoSpeakerModel() {
        guard !videoSpeakerBusy else { return }
        videoSpeakerBusy = true; videoSpeakerStatus = "正在下载本地声纹模型（约 28 MB）"
        videoSpeakerTask = Task { [weak self] in
            guard let self else { return }
            defer { self.videoSpeakerBusy = false; self.videoSpeakerTask = nil }
            do {
                try await VideoSpeakerModel.install()
                try Task.checkCancellation()
                self.videoSpeakerStatus = "模型已下载。请在安静环境录入本人声音。"
            } catch { if !Task.isCancelled { self.videoSpeakerStatus = error.localizedDescription } }
        }
    }

    /// Enrollment is explicit and never added to the chat history. Pause
    /// the existing duplex capture before opening an enrollment-only mic.
    func enrollVideoSpeaker() {
        guard liveFrameSource != nil, !videoSpeakerBusy, VideoSpeakerModel.downloaded else { return }
        pauseVoice()
        videoSpeakerProfile = nil; videoSpeakerReady = false
        videoSpeakerBusy = true; videoSpeakerEnrolling = true; videoSpeakerStatus = "准备声纹录入…"
        videoSpeakerTask = Task { [weak self] in
            guard let self else { return }
            defer { self.videoSpeakerBusy = false; self.videoSpeakerEnrolling = false; self.videoSpeakerTask = nil }
            do {
                let profile = try await self.speechInput.enrollVideoSpeaker {
                    self.videoSpeakerStatus = "正在录入：请连续说话约 6 秒（仅本次通话使用）"
                }
                try Task.checkCancellation()
                guard self.liveFrameSource != nil else { return }
                self.videoSpeakerProfile = profile; self.videoSpeakerReady = true
                self.videoSpeakerStatus = "身份过滤已开启，点按麦克风继续。"
                self.message = nil
            } catch { if !Task.isCancelled { self.videoSpeakerStatus = error.localizedDescription } }
        }
    }

    private func discardVideoSpeakerProfile() {
        videoSpeakerTask?.cancel()
        videoSpeakerProfile = nil; videoSpeakerReady = false; videoSpeakerStatus = nil
        speechInput.speakerProfile = nil
    }

    func clearVideoSpeaker() {
        let wasActive = videoSpeakerReady || videoSpeakerEnrolling
        discardVideoSpeakerProfile()
        if wasActive { pauseVoice() }
    }

    /// Closing the camera or showing Notification Center must not interrupt
    /// the ongoing voice call or silently disable the active identity gate.
    func videoCameraDidClose() {
        if videoSpeakerEnrolling { clearVideoSpeaker() }
        else if !voice.isActive { discardVideoSpeakerProfile() }
    }
    /// Optional hard protection in crowded places: only the on-screen stop control interrupts a video answer.
    var videoManualInterruption = UserDefaults.standard.bool(forKey: "italk.video.manualInterruption") {
        didSet { UserDefaults.standard.set(videoManualInterruption, forKey: "italk.video.manualInterruption") }
    }
    #endif
    private var protectedVideoConversation: Bool {
        #if os(iOS)
        return liveFrameSource != nil || videoSpeakerProfile != nil
        #else
        return false
        #endif
    }
    /// The answer of the current turn is going to be read aloud (so its expression follows the spoken position, not the text).
    private var companionSpoken: Bool { speakCurrentTurn && voice.isActive && archive.preferences.speakResponses }
    /// Per queued speech chunk: its length in spoken characters and where its source starts in the plain answer text.
    @ObservationIgnored private var companionChunks: [(length: Int, start: Int)] = []
    @ObservationIgnored private var companionPlayedChunks = -1
    var archive = PrivateArchive()
    var message: String?
    var speechNotice: String?
    var memoryProposal: String?
    var confirmation: Confirmation?
    var actionDraft: ActionDraft?
    var account: GatewayAccount?
    var reviewing: [ConsolidationProposal] = []
    var isSaving = false
    var sourceNote: String?
    var researchSources: [ResearchSource] = []
    var conversation: [ConversationTurn] = []
    var audioLevel: Double = 0
    var speechBeat = 0
    var speechLevel = 0.0
    var voiceEmotion = VoiceEmotion.neutral
    var speechEmphasis = 0.35
    var readingMessage = false
    var dictationDraft: String?
    private(set) var dictationNeedsReview = false
    /// The microphone is already capturing, but language assets or the recognizer are still loading (text will catch up;
    /// nothing said is lost). The UI can show "正在准备语音识别…".
    var recognizerPreparing = false
    /// On-device chat engine (iOS only). Plain conversation uses it before any cloud path; set by the app entry point.
    @ObservationIgnored var localChat: (any LocalChatEngine)?
    /// Conversation database (iOS). Every turn is recorded here; local models build their context from it.
    @ObservationIgnored var conversationBackend: (any ConversationBackend)?
    @ObservationIgnored private var turnModel: [UUID: String] = [:]
    /// Images can be understood on this device without cloud consent or a subscription.
    var localVisionAvailable: Bool { localChat?.supportsLocalAttachmentAnalysis ?? false }
    @ObservationIgnored private var captureIntent = CaptureIntent()
    @ObservationIgnored private var speakCurrentTurn = true
    @ObservationIgnored private var approvedImageTurn: UUID?
    @ObservationIgnored private var disk: SecureArchive?
    @ObservationIgnored private var storageReady = false
    @ObservationIgnored private let speechInput = SpeechInput()
    @ObservationIgnored private let speechOutput = SpeechOutput()
    #if os(iOS)
    @ObservationIgnored private let cloudSpeech = CloudSpeechPlayback()
    @ObservationIgnored private var cueTask: Task<Void, Never>?
    @ObservationIgnored private var cuePlayer: AVAudioPlayer?

    // IT-1224-VOICE (SpeechCorrection.swift). One cue per committed voice turn.
    // Reuse the active call route. Never reactivate recording, change volume or loop.
    private func scheduleCallCue(for id: UUID) {
        stopCallCue()
        cueTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            guard let self, self.session.generation == id, self.duplexRun != nil,
                  self.speakCurrentTurn, self.navigationMutedTurn != id, self.mediaMutedTurn != id,
                  CallPlayback.canSignal(phase: self.session.phase, active: self.voice.isActive,
                                         alreadySpeaking: self.releasedFirstPhrase, muted: !self.archive.preferences.speakResponses),
                  UserDefaults.standard.object(forKey: CallPlayback.feedbackKey) as? Bool ?? true,
                  UIApplication.shared.applicationState == .active,
                  AVAudioSession.sharedInstance().category == .playAndRecord,
                  let data = NSDataAsset(name: self.liveFrameSource == nil ? "CallWaiting" : "VideoThinking")?.data,
                  let player = try? AVAudioPlayer(data: data) else { return }
            player.volume = 0.45
            self.cuePlayer = player
            player.play()
        }
    }

    private func stopCallCue() {
        cueTask?.cancel(); cueTask = nil
        cuePlayer?.stop(); cuePlayer = nil
    }
    #endif
    @ObservationIgnored private let health = HealthService()
    @ObservationIgnored private let calendar = CalendarService()
    @ObservationIgnored let gateway = GatewayClient()
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var reattachedTurn: UUID?
    @ObservationIgnored private var navigationMutedTurn: UUID?
    @ObservationIgnored private var mediaMutedTurn: UUID?
    @ObservationIgnored private var accountRefreshGeneration: UInt64 = 0
    @ObservationIgnored private var endpointTask: Task<Void, Never>?
    @ObservationIgnored private var lastSpeech = Date.now
    /// Adaptive end-of-turn detection (AssistantCore.TurnDetector). Pause habits learned this session carry to the next turn.
    @ObservationIgnored private var turn = TurnDetector()
    @ObservationIgnored private var learnedPauses: [TimeInterval] = []
    @ObservationIgnored private var lastPlaybackEnded = Date.distantPast
    /// The one authoritative voice-conversation state (multi-turn). UI binds to `voice.state`.
    var voice = VoiceSessionCoordinator()
    /// Per-turn timestamps for latency diagnosis (written to Documents/voice-metrics.jsonl; numbers only, no text).
    @ObservationIgnored private var timeline = VoiceTimeline()
    // IT-1225-PULSE (RareAIComponents.swift). Only UI milestones are observable.
    // A late frame or a previous turn's synthesis cannot label the current turn.
    private(set) var inspectingFrameTurn: UUID?
    private(set) var synthesisStartedTurn: UUID?
    /// Neural voice (iOS: MOSS-TTS-Nano). Speaks stable sentences while the answer is still being generated.
    @ObservationIgnored var neuralSpeech: (any StreamingSpeechEngine)?
    @ObservationIgnored private var speechPreparation: Task<Void, Never>?
    @ObservationIgnored private var speechInputQueue: AsyncStream<SpeechPreparationInput>.Continuation?
    @ObservationIgnored private var speechPreparationToken = UUID()
    @ObservationIgnored private var streamingTurn: UUID?
    @ObservationIgnored private var failedSpeechTurn: UUID?
    @ObservationIgnored private var observations: [NSObjectProtocol] = []
    // Full-duplex voice session: one echo-cancelled capture runs for the whole session (also while the assistant speaks).
    @ObservationIgnored private var duplexRun: UUID?
    @ObservationIgnored private var fullTranscript = ""
    @ObservationIgnored private var segmenter = TranscriptSegmenter()
    /// Transcript length when the user's current utterance began (start of a barge-in turn).
    @ObservationIgnored private var onsetLength = 0
    @ObservationIgnored private var pendingTurnStart: Int?
    /// Spoken interruption is allowed: echo cancellation is active, or output goes to headphones.
    @ObservationIgnored private var bargeInEnabled = false
    @ObservationIgnored private let bargeIn = BargeInDetector()
    @ObservationIgnored private var liveSpeechEvidence = LiveSpeechEvidence()
    @ObservationIgnored private var latestMicLevel = 0.0
    @ObservationIgnored private var lastVoiceDecisionLog = -Double.infinity
    @ObservationIgnored private var lastBargeText = ""
    @ObservationIgnored private var lastBargeVerdict = ""
    @ObservationIgnored private var lastBargeDecisionAt = -Double.infinity
    @ObservationIgnored private var bargeProgress = 0
    @ObservationIgnored private var bargeOnset = -1
    @ObservationIgnored private var awaitingFreshVideoSpeech = false
    // The microphone never stops between turns. Keep a pending utterance
    // independently of whether it qualifies to cancel the current answer.
    @ObservationIgnored private var overlapStart: Int?
    @ObservationIgnored private var overlapLastAt = -Double.infinity
    @ObservationIgnored private var handoffDeadline = -Double.infinity
    @ObservationIgnored private var handoffPending = false
    @ObservationIgnored private var overlapDucked = false
    @ObservationIgnored private var duckRestoreTask: Task<Void, Never>?
    @ObservationIgnored private var overlapRecoveryTask: Task<Void, Never>?
    @ObservationIgnored private var overlapPeakLevel = 0.0
    @ObservationIgnored private var overlapMaxDuration = 0.0
    @ObservationIgnored private var overlapEchoReference = ""
    @ObservationIgnored private var handoffConfirmed = false

    // Optional vision work yields while the user is trying to speak over
    // the answer. A committed foreground visual request is not affected.
    var liveVisionMustYieldToSpeech: Bool {
        overlapStart != nil && ProcessInfo.processInfo.systemUptime - overlapLastAt < 2.2
    }
    var liveVisionCanStartTargetedPrefetch: Bool {
        session.phase == .listening && Date.now.timeIntervalSince(lastSpeech) < 0.18
    }
    private var recentPlaybackEchoReference: String {
        guard session.phase == .speaking || streamingTurn != nil else { return "" }
        let played = min(assistantSpeech.count, neuralSpeech?.playedText.count ?? 0)
        var cumulative = 0
        var currentLength = 0
        for chunk in companionChunks {
            cumulative += chunk.length
            if cumulative > played { currentLength = cumulative - played; break }
        }
        let prior = min(played, 18)
        return String(assistantSpeech.dropFirst(played - prior).prefix(prior + currentLength))
    }
    @ObservationIgnored private var handoffSettlingUntil = -Double.infinity
    @ObservationIgnored private var handoffSettlingLimit = -Double.infinity
    @ObservationIgnored private var handoffLastWords = ""
    /// Everything sent to the voice for the current answer (echo reference for barge-in and the listening re-arm).
    @ObservationIgnored private var assistantSpeech = ""
    @ObservationIgnored private var releasedFirstPhrase = false
    /// App lifecycle hook (true = entered background, false = returning). Set by the iPhone app (agent platform).
    @ObservationIgnored var lifecycle: ((Bool) -> Void)?
    @ObservationIgnored private let logger = Logger(subsystem: "com.italk.assistant", category: "latency")
    var grants: Set<Scope> { archive.preferences.grantSet }
    var token: String { String(data: KeychainStore.read("gateway-token") ?? Data(), encoding: .utf8) ?? "" }

    init() {
        do { let disk = try SecureArchive(); self.disk = disk; archive = try disk.load(); storageReady = true }
        catch { message = "私人数据无法打开，请解锁设备后重新启动。未覆盖已有数据。" }
        for name in [AVAudioSession.interruptionNotification, AVAudioSession.routeChangeNotification, AVAudioSession.mediaServicesWereResetNotification] {
            observations.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let info = note.userInfo.map { dict in Dictionary(uniqueKeysWithValues: dict.compactMap { k, v in (k as? String).flatMap { key in (v as? UInt).map { (key, $0) } } }) } ?? [:]
                Task { @MainActor in
                    guard let self, self.duplexRun != nil || [.listening, .speaking, .synthesizing].contains(self.session.phase) else { return }
                    self.handleAudioNotification(name, info: info)
                }
            })
        }
        #if os(iOS)
        // Leaving the app ends capture (no background listening); the session is paused, not lost.
        // Home, app switch or lock keeps an active voice session going (background audio mode: capture and playback
        // continue). On-device model steps pause until the app returns (GPU work is not allowed in the background).
        // Notification Center / Control Center only make the scene inactive and change nothing here.
        // Suspend on-device GPU runs BEFORE iOS actually enters background (`willResignActive`), because iOS terminates
        // any process that submits a Metal command buffer after entering background.
        observations.append(NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.lifecycle?(true) }
        })
        observations.append(NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                if self?.videoSpeakerBusy == true { self?.clearVideoSpeaker() }
                self?.lifecycle?(true)
            }
        })
        observations.append(NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.lifecycle?(false) }
        })
        observations.append(NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.lifecycle?(false) }
        })
        #endif
    }
    @discardableResult func persist() -> Bool {
        guard storageReady, let disk else { message = "私人存储暂不可用，未保存更改。"; return false }
        do { try disk.save(archive); return true } catch { message = "保存失败，请检查设备解锁状态和存储空间。"; return false }
    }
    func setGrant(_ scope: Scope, allowed: Bool) {
        if !allowed { localChat?.cancel(); cancel() }
        if [.cloudHealth, .cloudVoice].contains(scope) && allowed && !grants.contains(.cloudAI) { message = "请先开启并确认云端 AI 处理。"; return }
        archive.preferences.set(scope, allowed)
        // IT-1222-AUTO (SearchEvidence.swift): withdrawing cloud AI blocks
        // hosted credentials separately. Public search keeps its own consent.
        if scope == .cloudAI && !allowed { archive.preferences.set(.cloudHealth, false); archive.preferences.set(.cloudVoice, false) }
        if scope == .memory && !allowed { memoryProposal = nil; confirmation = nil; reviewing = [] }
        persist()
    }
    func authorize(_ scope: Scope) async {
        do {
            if scope == .healthRead { try await health.authorize() }
            if scope == .calendar || scope == .reminders { try await calendar.authorize(reminders: scope == .reminders) }
            setGrant(scope, allowed: true)
        } catch { message = error.localizedDescription }
    }
    /// What the central voice button does right now (Codex renders icon and label from this).
    var voiceControlAction: VoiceControlAction {
        switch session.phase {
        case .listening:
            return session.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .pause : .submit
        case .preparing, .finalizing, .thinking, .synthesizing, .speaking, .confirming: return .stop
        case .idle: return voice.isActive ? .pause : .start
        case .failed, .interrupted: return .start
        }
    }
    func toggleVoice() {
        #if os(iOS)
        if videoSpeakerEnrolling { clearVideoSpeaker(); return }
        #endif
        switch voiceControlAction {
        case .start: startListening()
        case .submit: finishListening()                 // explicit end of turn
        case .pause, .stop: pauseVoice()                // always stops everything; the next tap resumes
        }
    }
    /// Authoritative, synchronous stop: UI state, playback, TTS queue, LLM and microphone stop in this call; no callback of
    /// the stopped turn can re-arm listening (new generation + paused coordinator).
    func pauseVoice() {
        timeline.mark(.stop_button_tapped)
        logVoiceDecision("session_stop", "reason=user_control")
        let pending = operation
        companion?(.endCause("user_stop"))
        _ = voice.handle(.userPause)
        cancel()
        timeline.mark(.session_ui_stopped)
        message = "已暂停，点按麦克风继续。"
        var stopped = timeline; timeline = VoiceTimeline()
        Task { [weak self] in
            await pending?.value                          // returns once generation actually stopped
            stopped.mark(.inference_cancel_completed)
            self?.writeTimeline(stopped)
        }
    }
    /// Ends the continuous voice session (microphone off until the user starts again).
    func endVoiceSession() {
        #if os(iOS)
        discardVideoSpeakerProfile()
        #endif
        companion?(.endCause("user_stop")); _ = voice.handle(.userStop); cancel()
    }

    /// Navigation may close capture/playback, but never cancels a committed generation.
    func leaveVoiceForNavigation() {
        let committed = conversation.contains { $0.id == session.generation && $0.state == .pending }
        if committed && [.thinking, .speaking, .synthesizing, .confirming].contains(session.phase) {
            guard voice.isActive else { return }
            navigationMutedTurn = session.generation
            _ = voice.handle(.userStop)
            endpointTask?.cancel(); endpointTask = nil
            stopSpeechPreparation(); neuralSpeech?.stop(); speechOutput.stop(); streamingTurn = nil
            duplexRun = nil; bargeInEnabled = false
            #if os(iOS)
            stopCallCue(); cloudSpeech.stop(); discardVideoSpeakerProfile()
            #endif
            audioLevel = 0; speechLevel = 0
            Task { await speechInput.cancel() }
            companion?(.mic(.off))
        } else if voice.isActive || [.preparing, .listening, .finalizing, .speaking, .synthesizing].contains(session.phase) {
            endVoiceSession()
        }
    }

    #if os(iOS)
    /// Release the app's audio ownership before a real media mutation; never cancel its agent run.
    func yieldAudioToSystem(turn: UUID, tool: String) async {
        guard session.generation == turn, mediaMutedTurn != turn else { return }
        mediaMutedTurn = turn
        stopCallCue()
        speechTurnWarmTask?.cancel(); speechTurnWarmTask = nil
        stopSpeechPreparation(); neuralSpeech?.stop(); speechOutput.stop(); cloudSpeech.stop(); streamingTurn = nil
        endpointTask?.cancel(); endpointTask = nil
        duplexRun = nil; bargeInEnabled = false
        speechLevel = 0; audioLevel = 0
        // Explicit media actions hand the microphone back to iOS as well: no auto-rearm
        // over newly started music. The person may immediately start another voice turn.
        if voice.isActive { _ = voice.handle(.userStop) }
        await speechInput.releaseForExternalMedia()
        companion?(.mic(.off))
        RuntimeLogStore.shared.log(.info, category: "audio-handoff", "system_media_yield", detail: "turn=\(turn.uuidString.prefix(8)) tool=\(tool)")
    }
    #endif

    /// Long-term memory exposed to the agent as tools. Saving always goes through the runner's confirmation card.
    func memoryAccess() -> (enabled: @MainActor () -> Bool, save: @MainActor (String) -> String?, search: @MainActor (String) -> [(id: String, text: String)]) {
        ({ [weak self] in self?.grants.contains(.memory) ?? false },
         { [weak self] content in
            guard let self, self.grants.contains(.memory), !content.isEmpty, content.count <= 2000 else { return nil }
            let sensitive = MandarinRouter.isPotentiallySensitive(content)
            guard !sensitive || self.grants.contains(.healthMemory) else { return nil }
            let record = MemoryRecord(content: content, sensitive: sensitive, sourceTurn: self.session.generation)
            self.archive.memories.append(record)
            guard self.persist() else { self.archive.memories.removeAll { $0.id == record.id }; return nil }
            return record.id.uuidString
         },
         { [weak self] query in
            guard let self else { return [] }
            let visible = self.archive.memories.filter { !$0.sensitive || self.grants.contains(.healthMemory) }
            let hits = query.isEmpty ? Array(visible.suffix(10)) : visible.filter { $0.content.contains(query) || query.contains($0.content.prefix(4)) }
            return hits.map { ($0.id.uuidString, $0.content) }
         })
    }

    /// The scene left the foreground. Only a hold-to-talk dictation is dropped (the finger is gone); the voice session and
    /// agent runs continue.
    func sceneLeftForeground() {
        if captureIntent.delivery == .dictation, session.phase == .listening || session.phase == .preparing { cancel() }
    }

    /// Conversation listening always runs inside a voice session that re-arms itself after each answer.
    /// Hold-to-talk dictation is a one-shot capture outside the session.
    func startListening(delivery: CaptureDelivery = .conversation, held: Bool = false) {
        if delivery == .conversation && !held { applyVoice(.start) }
        else { _ = voice.handle(.userStop); beginCapture(delivery: delivery, held: held) }
    }

    private func applyVoice(_ event: VoiceSessionCoordinator.Event) {
        if event == .start { neuralSpeech?.warmUp() }
        switch voice.handle(event) {
        case .startListening: beginCapture(delivery: .conversation, held: false)
        case .stopListening, .stopSpeaking:
            cancel()
            if case .paused(let reason) = voice.state { message = reason == .noSpeech ? "已暂停，点按麦克风继续。" : "语音已暂停，点按麦克风继续。" }
        case .commitTurn, .none: break
        }
    }

    private func handleAudioNotification(_ name: Notification.Name, info: [String: UInt]) {
        if name == AVAudioSession.routeChangeNotification {
            // Our own category switches (record ↔ playback) also post route changes; only real device changes matter.
            let reason = info[AVAudioSessionRouteChangeReasonKey].flatMap(AVAudioSession.RouteChangeReason.init) ?? .unknown
            guard reason == .newDeviceAvailable || reason == .oldDeviceUnavailable else { return }
            // The capture is bound to the old route: rebuild it. AirPods out while talking: stop the answer and listen.
            if voice.isActive && (session.phase == .listening || reason == .oldDeviceUnavailable) { companion?(.endCause("route_change")); cancel(); applyVoice(.start) }
            return
        }
        if name == AVAudioSession.interruptionNotification {
            let type = info[AVAudioSessionInterruptionTypeKey].flatMap(AVAudioSession.InterruptionType.init)
            if type == .began { logVoiceDecision("session_stop", "reason=system_audio_interruption"); companion?(.endCause("system_audio")); if voice.isActive { applyVoice(.interruptionBegan) } else { cancel() }; message = "通话或其他音频打断了语音，点按麦克风继续。" }
            return
        }
        companion?(.endCause("system_audio")); cancel(); _ = voice.handle(.userStop); message = "音频服务已重置，点按麦克风重新开始。"
    }

    private func beginCapture(delivery: CaptureDelivery, held: Bool) {
        let duplex = delivery == .conversation && !held
        if duplex, duplexRun != nil { listenOnRunningCapture(); return }      // the session's capture is already running
        // Starting the microphone with an already-open camera must not
        // cancel the camera's initial read-only prefetch.
        cancel(preserveLivePrefetch: duplex && protectedVideoConversation && session.phase == .idle)
        companion?(.mic(.preparing))
        voiceEmotion = .neutral
        captureIntent = CaptureIntent(delivery: delivery, held: held)
        dictationNeedsReview = false
        speakCurrentTurn = delivery == .conversation
        dictationDraft = nil
        message = nil; sourceNote = "普通话 · 设备端识别"
        let id = session.begin()
        let run = UUID()
        if duplex {
            duplexRun = run; fullTranscript = ""; segmenter = TranscriptSegmenter(); onsetLength = 0; assistantSpeech = ""
            liveSpeechEvidence = LiveSpeechEvidence(); latestMicLevel = 0; awaitingFreshVideoSpeech = false
            lastBargeText = ""; bargeProgress = 0; bargeOnset = -1; lastBargeVerdict = ""
            resetOverlap()
        }
        operation = Task { [weak self] in
            guard let self else { return }
            do {
                try Task.checkCancellation()
                guard self.session.generation == id else { return }
                // The microphone starts at once and keeps everything (pre-roll); there is deliberately no wait before it. A
                // pause here (permission, previous capture teardown, echo tail) is exactly where the first words used to be lost.
                recognizerPreparing = false
                #if os(iOS)
                self.speechInput.speakerProfile = self.videoIdentityActive ? self.videoSpeakerProfile : nil
                self.speechInput.onVerifiedSpeech = { [weak self] level, duration in
                    guard let self, self.duplexRun == run, self.videoIdentityActive else { return }
                    self.latestMicLevel = level
                    self.voiceActivity(verifiedDuration: duration)
                }
                #endif
                try await self.speechInput.start(duplex: duplex, onText: { [weak self] text in
                    guard let self else { return }
                    if duplex { if self.duplexRun == run { self.receiveDuplex(text) }; return }
                    guard self.session.generation == id else { return }
                    self.session.receiveTranscript(text, for: id)
                    self.turn.transcript(text, at: .now)
                    self.timeline.mark(.new_asr_partial)
                    #if os(iOS)
                    if let localChat = self.localChat, !localChat.usesCloud, SpeechCorrection.enabled, text.count >= 5, self.preparedSpeechID != id {
                        self.preparedSpeechID = id
                        self.speechTurnWarmTask?.cancel()
                        self.speechTurnWarmTask = Task { await localChat.prepareSpeechTurn() }
                    }
                    #endif
                }, onActivity: { [weak self] in
                    guard let self else { return }
                    if duplex {
                        if self.duplexRun == run {
                            #if os(iOS)
                            self.voiceActivity(frameDuration: self.speechInput.activityFrameDuration)
                            #else
                            self.voiceActivity()
                            #endif
                        }
                        return
                    }
                    guard self.session.generation == id else { return }; self.lastSpeech = .now
                }, onError: { [weak self] error in
                    guard let self else { return }
                    if duplex { guard self.duplexRun == run else { return }; self.duplexRun = nil; self.fail(error, id: self.session.generation); return }
                    self.fail(error, id: id)
                }, onLevel: { [weak self] level in
                    guard let self, duplex ? self.duplexRun == run : self.session.generation == id else { return }
                    if duplex {
                        self.latestMicLevel = level
                        guard self.session.phase == .listening else { return }
                    }
                    self.audioLevel = level
                    self.companion?(.micLevel(level))
                }, onStage: { [weak self] stage in
                    guard let self, duplex ? self.duplexRun == run : self.session.generation == id else { return }
                    self.noteCaptureStage(stage)
                })
                guard self.session.generation == id, !Task.isCancelled else { return }
                if duplex {
                    self.bargeInEnabled = self.speechInput.echoCancelled || Self.headphoneRoute
                    self.timeline.echoCancellation = self.speechInput.echoCancelled
                }
                self.session.transition(.listening, for: id)
                self.markListenStarted()
                self.lastSpeech = .now
                if self.captureIntent.finishRequested { self.finishListening(); return }
                self.startEndpointTimer(id: id)
            } catch { self.fail(error, id: id) }
        }
    }

    /// Next turn on the session's running capture: no microphone restart, nothing the user already said is lost.
    private func listenOnRunningCapture() {
        stopAnswer(interrupted: false)
        captureIntent = CaptureIntent(delivery: .conversation, held: false)
        speakCurrentTurn = true; voiceEmotion = .neutral; message = nil
        let id = session.begin()
        // A user may start the next question during the final audio buffer,
        // while ASR is still decoding. Preserve the acoustic onset and the
        // original transcript boundary instead of clearing them on re-arm.
        let now = ProcessInfo.processInfo.systemUptime
        let carried = pendingTurnStart ?? ((now - overlapLastAt <= 2.8) ? overlapStart : nil)
        let speaking = Date.now.timeIntervalSince(lastSpeech) < 0.5
        if protectedVideoConversation, let carried {
            segmenter.beginTurn(at: max(segmenter.offset, carried))
            onsetLength = segmenter.offset
            handoffDeadline = now + 2.8
            handoffSettlingUntil = now + 0.45
            handoffSettlingLimit = now + 0.95
            handoffLastWords = ""
            handoffPending = !handoffConfirmed
            awaitingFreshVideoSpeech = !handoffConfirmed
            logVoiceDecision("overlap_handoff", "preserved=true pendingChars=\(segmenter.turnText(fullTranscript).count) evidenceAgeMs=\(overlapLastAt.isFinite ? Int(max(0, now - overlapLastAt) * 1000) : -1)")
        } else if protectedVideoConversation {
            segmenter.beginTurn(full: fullTranscript)
            onsetLength = segmenter.position(in: fullTranscript)
            liveSpeechEvidence.resetCandidate()
            awaitingFreshVideoSpeech = true
            handoffPending = false; handoffDeadline = -.infinity
            handoffSettlingUntil = -.infinity; handoffSettlingLimit = -.infinity
            lastSpeech = .distantPast
            logVoiceDecision("overlap_handoff", "preserved=false")
        } else {
            segmenter.beginTurn(at: pendingTurnStart ?? (speaking ? max(onsetLength, segmenter.offset) : segmenter.position(in: fullTranscript)))
            awaitingFreshVideoSpeech = false
        }
        pendingTurnStart = nil
        overlapRecoveryTask?.cancel(); overlapRecoveryTask = nil
        overlapStart = nil; overlapLastAt = -.infinity; overlapDucked = false
        overlapPeakLevel = 0; overlapMaxDuration = 0
        handoffConfirmed = false
        session.transition(.listening, for: id)
        markListenStarted()
        startEndpointTimer(id: id)
        let text = segmenter.turnText(fullTranscript)
        if protectedVideoConversation, handoffPending {
            // Reuse the normal ASR gate, including echo/backchannel checks.
            // Even an empty/short first partial stays anchored for later updates.
            if !text.isEmpty { receiveDuplex(fullTranscript) }
        } else if !text.isEmpty {
            session.receiveTranscript(text, for: id); turn.transcript(text, at: .now)
            timeline.mark(.new_asr_partial)
            logVoiceDecision("overlap_text_accepted", "carried=true alreadyConfirmed=true chars=\(MandarinCompletion.words(text).count)")
        }
    }

    /// Maps pipeline stages onto the voice timeline (device latency analysis) and the "preparing recognition" flag.
    private func noteCaptureStage(_ stage: CaptureStage) {
        switch stage {
        case .requested: timeline.mark(.capture_requested, overwrite: true)
        case .micRunning: timeline.mark(.mic_running, overwrite: true)
        case .firstBuffer(let frames):
            timeline.mark(.first_audio_buffer, overwrite: true); logger.info("first_audio_buffer frames=\(frames, privacy: .public)")
            companion?(.mic(.live))
        case .recognizerPreparing: recognizerPreparing = true
        case .recognizerReady: recognizerPreparing = false; timeline.mark(.recognizer_ready, overwrite: true)
        case .firstText: recognizerPreparing = false; timeline.mark(.first_text, overwrite: true)
        }
    }

    private func markListenStarted() {
        timeline.sessionId = voice.sessionId; timeline.turn = voice.turn
        timeline.route = AVAudioSession.sharedInstance().currentRoute.outputs.first?.portType.rawValue
        timeline.mark(.listen_started)
    }

    private static var headphoneRoute: Bool {
        let wearable: Set<AVAudioSession.Port> = [.headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .usbAudio]
        return AVAudioSession.sharedInstance().currentRoute.outputs.contains { wearable.contains($0.portType) }
    }

    private var strictSpeakerFiltering: Bool {
        #if os(iOS)
        return videoIdentityActive
        #else
        return false
        #endif
    }

    private func logVoiceDecision(_ name: String, _ detail: String) {
        #if os(iOS)
        RuntimeLogStore.shared.log(.info, category: "voice-input", name, detail: "turn=\(voice.turn) phase=\(session.phase.rawValue) \(detail)")
        #endif
    }

    private func resetOverlap() {
        overlapStart = nil; overlapLastAt = -.infinity
        overlapPeakLevel = 0; overlapMaxDuration = 0
        overlapEchoReference = ""; handoffConfirmed = false
        overlapRecoveryTask?.cancel(); overlapRecoveryTask = nil
        handoffSettlingUntil = -.infinity; handoffSettlingLimit = -.infinity; handoffLastWords = ""
        handoffPending = false; handoffDeadline = -.infinity
        overlapDucked = false
        duckRestoreTask?.cancel(); duckRestoreTask = nil
    }

    private func voiceActivity(verifiedDuration: Double? = nil, frameDuration: Double = 0) {
        let now = Date.now
        let uptime = ProcessInfo.processInfo.systemUptime
        let accepted: Bool
        if let verifiedDuration {
            liveSpeechEvidence.observeVerified(at: uptime, duration: verifiedDuration)
            accepted = true
        } else {
            guard !strictSpeakerFiltering else { return }
            accepted = liveSpeechEvidence.observe(at: uptime, level: latestMicLevel, learn: session.phase == .listening, frameDuration: frameDuration)
        }
        if protectedVideoConversation, uptime - lastVoiceDecisionLog >= 0.8 {
            lastVoiceDecisionLog = uptime
            logVoiceDecision("acoustic_evidence", "accepted=\(accepted) level=\(Int(latestMicLevel * 100)) verified=\(verifiedDuration != nil) sustainedMs=\(Int(liveSpeechEvidence.diagnosticStrongDuration * 1000))")
        }
        if protectedVideoConversation && !accepted { return }
        let answering = session.phase == .thinking || session.phase == .synthesizing || session.phase == .speaking
        let gap = strictSpeakerFiltering ? 2.4 : (protectedVideoConversation && answering ? 2.2 : 0.8)
        if now.timeIntervalSince(lastSpeech) > gap { onsetLength = max(segmenter.offset, segmenter.position(in: fullTranscript)) }
        if protectedVideoConversation && answering {
            if overlapStart == nil || uptime - overlapLastAt > 2.2 {
                overlapStart = max(segmenter.offset, onsetLength)
                bargeProgress = 0; lastBargeText = ""; bargeOnset = overlapStart ?? onsetLength
                overlapDucked = false
                overlapPeakLevel = 0; overlapMaxDuration = 0
                overlapEchoReference = recentPlaybackEchoReference
                overlapRecoveryTask?.cancel(); overlapRecoveryTask = nil
                logVoiceDecision("overlap_onset", "spokenOffset=\(overlapStart ?? 0) rawChars=\(fullTranscript.count) spokenChars=\(segmenter.position(in: fullTranscript)) level=\(Int(latestMicLevel * 100))")
            }
            overlapLastAt = uptime
            overlapPeakLevel = max(overlapPeakLevel, latestMicLevel)
            overlapMaxDuration = max(overlapMaxDuration, liveSpeechEvidence.diagnosticStrongDuration)
            #if os(iOS)
            if bargeInEnabled, !videoManualInterruption,
               overlapRecoveryTask == nil, overlapPeakLevel >= 0.38,
               overlapMaxDuration >= 0.10 {
                let id = session.generation
                overlapRecoveryTask = Task { [weak self] in
                    // ASR can emit no text for a short overlap. Finalize
                    // already-consumed input once the acoustic phrase ends.
                    // One request per candidate; no second microphone or ASR.
                    for _ in 0..<22 {
                        try? await Task.sleep(for: .milliseconds(120))
                        guard !Task.isCancelled, let self, self.session.generation == id,
                              self.overlapStart != nil, self.protectedVideoConversation else { return }
                        let quiet = ProcessInfo.processInfo.systemUptime - self.overlapLastAt
                        if quiet >= 0.55 {
                            let words = self.lastBargeText.count
                            if self.overlapMaxDuration >= 0.30 && (words < 3 || self.lastBargeVerdict.contains("/none/") || self.lastBargeVerdict.contains("/echo/")) {
                                self.logVoiceDecision("overlap_asr_recovery", "chars=\(words) voiceMs=\(Int(self.overlapMaxDuration * 1000))")
                                self.speechInput.requestLiveFinalization(reason: "overlap_missing_or_short_text")
                            }
                            return
                        }
                    }
                }
            }
            // IT-1225-CONTINUITY (AssistantCore/CallStream.swift). A loud frame alone must never pause playback.
            // Gently lower gain only on sustained speech with new words or a verified speaker.
            if session.phase == .speaking, streamingTurn == session.generation, bargeInEnabled,
               !videoManualInterruption, !overlapDucked,
               (strictSpeakerFiltering || (bargeProgress > 0 && lastBargeText.count >= 2)),
               liveSpeechEvidence.diagnosticStrongDuration >= 0.30, latestMicLevel >= 0.28 {
                overlapDucked = true
                overlapEchoReference = recentPlaybackEchoReference
                neuralSpeech?.setInterruptionDucking(true)
                localChat?.yieldLiveVisionForSpeech()
                logVoiceDecision("overlap_output_duck", "voiceMs=\(Int(overlapMaxDuration * 1000)) echoRefChars=\(overlapEchoReference.count)")
                let id = session.generation
                duckRestoreTask?.cancel()
                duckRestoreTask = Task { [weak self] in
                    // Keep playback attenuated through ASR's decoding lag,
                    // but restore it for a rejected/empty candidate.
                    for _ in 0..<18 {
                        try? await Task.sleep(for: .milliseconds(140))
                        guard !Task.isCancelled, let self, self.session.generation == id else { return }
                        if ProcessInfo.processInfo.systemUptime - self.overlapLastAt >= 0.35 { break }
                    }
                    guard !Task.isCancelled, let self, self.session.generation == id else { return }
                    self.overlapDucked = false
                    self.neuralSpeech?.setInterruptionDucking(false)
                }
            }
            #endif
        }
        lastSpeech = now
    }

    /// Continuous transcript of the voice session. Listening: the current turn's slice. Thinking/speaking: barge-in check.
    private func receiveDuplex(_ full: String) {
        let previousFull = fullTranscript
        fullTranscript = full
        let id = session.generation
        switch session.phase {
        case .listening:
            if protectedVideoConversation && awaitingFreshVideoSpeech {
                let now = ProcessInfo.processInfo.systemUptime
                let carried = handoffPending && now <= handoffDeadline
                let recent = liveSpeechEvidence.isRecent(at: now, within: strictSpeakerFiltering ? 2.4 : 2.2)
                let text = segmenter.turnText(full)
                let words = MandarinCompletion.words(text)
                // On playback->listening, don't move the boundary while a
                // genuine overlapping utterance is still being decoded.
                if !carried && !recent {
                    handoffPending = false
                    segmenter.beginTurn(full: full)
                    logVoiceDecision("asr_rejected", "reason=no_fresh_speech chars=\(full.count)")
                    return
                }
                let duration = liveSpeechEvidence.diagnosticStrongDuration
                guard !words.isEmpty, (carried || duration >= 0.09 || strictSpeakerFiltering) else {
                    logVoiceDecision("asr_deferred", "reason=awaiting_words_or_evidence carried=\(carried)"); return
                }
                let echo = bargeIn.evaluate(heard: text, assistantSpeech: overlapEchoReference, voiceRecentlyActive: true)
                // Short prefixes often happen to match the assistant. Wait for
                // more words; never discard them or reset the transcript offset.
                if echo == .echo || echo == .backchannel || words.count < 2 {
                    logVoiceDecision("asr_deferred", "reason=possible_echo_or_short carried=\(carried) chars=\(words.count)")
                    return
                }
                awaitingFreshVideoSpeech = false
                handoffPending = false
                logVoiceDecision("overlap_text_accepted", "carried=\(carried) chars=\(words.count)")
            }
            let text = segmenter.turnText(full)
            let now = ProcessInfo.processInfo.systemUptime
            if protectedVideoConversation, now < handoffSettlingLimit {
                let words = MandarinCompletion.words(text)
                if !words.isEmpty && words != handoffLastWords {
                    handoffLastWords = words
                    handoffSettlingUntil = min(handoffSettlingLimit, now + 0.40)
                }
                #if os(iOS)
                if speechInput.lastResultFinal, !words.isEmpty {
                    handoffSettlingUntil = min(handoffSettlingUntil, now + 0.18)
                }
                #endif
            }
            if Date.now.timeIntervalSince(lastPlaybackEnded) < 2,
               bargeIn.evaluate(heard: text, assistantSpeech: assistantSpeech, voiceRecentlyActive: true) == .echo,
               !protectedVideoConversation {
                segmenter.beginTurn(full: full); logVoiceDecision("asr_rejected", "reason=playback_echo"); return
            }
            // A late empty ASR revision is not a new user utterance. Keep
            // the current recognized words until actual speech or a new turn.
            if protectedVideoConversation, text.isEmpty, !session.transcript.isEmpty,
               !liveSpeechEvidence.isRecent(at: ProcessInfo.processInfo.systemUptime, within: strictSpeakerFiltering ? 1.5 : 0.45) {
                logVoiceDecision("asr_rejected", "reason=late_empty_revision"); return
            }
            session.receiveTranscript(text, for: id)
            turn.transcript(text, at: .now)
            if !text.isEmpty { timeline.mark(.new_asr_partial) }
            #if os(iOS)
            if captureIntent.delivery == .conversation, text.count >= 4, preparedSpeechID != id,
               let localChat {
                preparedSpeechID = id
                speechTurnWarmTask?.cancel()
                neuralSpeech?.warmUp()
                speechTurnWarmTask = Task { await localChat.prepareSpeechTurn() }
            }
            #endif
        case .thinking, .synthesizing, .speaking:
            guard voice.isActive && bargeInEnabled else { return }
            let boundary = protectedVideoConversation ? (overlapStart ?? max(onsetLength, segmenter.offset)) : max(onsetLength, segmenter.offset)
            let heard = segmenter.text(full, after: boundary)
            let verdict: BargeInDetector.Verdict
            #if os(iOS)
            let final = speechInput.lastResultFinal
            #else
            let final = false
            #endif
            if protectedVideoConversation {
                #if os(iOS)
                guard !videoManualInterruption else { logVoiceDecision("barge_rejected", "reason=manual_mode"); return }
                #endif
                let now = ProcessInfo.processInfo.systemUptime
                let words = MandarinCompletion.words(heard)
                let previousWords = MandarinCompletion.words(previousFull)
                let newWords = MandarinCompletion.words(full)
                // A late punctuation change or rewrite of the previous question
                // cannot stop an answer. Require actual new recognized words.
                if bargeOnset != boundary {
                    bargeOnset = boundary; bargeProgress = 0; lastBargeText = ""
                }
                let grows = words.count > lastBargeText.count && newWords.count > previousWords.count
                if grows { bargeProgress += 1; lastBargeText = words }
                // Lowering gain is not independent proof of speech in silence. Preserve the acoustic and echo checks.
                let sustainedFinal = final && words.count >= 3 && overlapMaxDuration >= 0.35 && overlapPeakLevel >= 0.42
                let decision = bargeIn.liveDecision(heard: heard,
                    assistantSpeech: overlapStart != nil ? overlapEchoReference : recentPlaybackEchoReference,
                    evidence: liveSpeechEvidence, at: now, verifiedSpeaker: strictSpeakerFiltering,
                    isFinal: final, waitingForReply: session.phase != .speaking)
                let candidate = decision.verdict
                let explicit = BargeInDetector.isStopRequest(words)
                let enoughProgress = overlapStart != nil && (grows || bargeProgress > 0)
                    && (strictSpeakerFiltering || explicit || sustainedFinal || words.count >= 4 || bargeProgress >= 2)
                verdict = candidate == .interrupt && !enoughProgress ? .none : candidate
                let key = "\(candidate.rawValue)/\(verdict.rawValue)/\(enoughProgress)/\(decision.reason)"
                if key != lastBargeVerdict || now - lastBargeDecisionAt >= 0.8 {
                    lastBargeVerdict = key; lastBargeDecisionAt = now
                    logVoiceDecision("barge_decision", "reason=\(candidate == .interrupt && !enoughProgress ? "insufficient_new_words" : decision.reason) candidate=\(candidate.rawValue) verdict=\(verdict.rawValue) chars=\(words.count) growth=\(grows) updates=\(bargeProgress) explicit=\(explicit) verified=\(strictSpeakerFiltering) sustainedMs=\(Int(liveSpeechEvidence.diagnosticStrongDuration * 1000)) final=\(final) spokenOffset=\(boundary) totalSpoken=\(newWords.count) rawChars=\(full.count)")
                }
            } else {
                verdict = bargeIn.liveDecision(heard: heard, assistantSpeech: assistantSpeech,
                    evidence: liveSpeechEvidence, at: ProcessInfo.processInfo.systemUptime,
                    isFinal: final, waitingForReply: session.phase != .speaking).verdict
            }
            if verdict == .interrupt { performBargeIn() }
        default: break
        }
    }

    /// The user spoke over the answer: stop audio and generation at once, keep only what was actually heard, and continue
    /// the same capture as the new turn (its first words are already in the transcript).
    private func performBargeIn() {
        timeline.mark(.user_barge_in_detected)
        logVoiceDecision("answer_interrupted", "reason=accepted_barge_in")
        logger.info("barge_in")
        companion?(.endCause("user_speech"))
        stopAnswer(interrupted: true)
        timeline.mark(.old_audio_stopped)
        flushTimeline()
        pendingTurnStart = overlapStart ?? max(onsetLength, segmenter.offset)
        handoffConfirmed = true
        applyVoice(.bargeIn)
    }

    /// Stops the current answer (LLM, TTS queue, playback, cloud audio) without touching the microphone.
    private func stopAnswer(interrupted: Bool) {
        duckRestoreTask?.cancel(); duckRestoreTask = nil
        companion?(.speechStopped(turn: session.generation, cause: interrupted ? "user_speech" : "superseded"))
        if let index = conversation.firstIndex(where: { $0.id == session.generation && $0.state == .pending }) {
            // An interrupted spoken answer keeps only what the user actually heard.
            let heard = streamingTurn == session.generation ? (neuralSpeech?.playedText ?? "") : ""
            if interrupted && !heard.isEmpty { conversation[index].answer = heard }
            conversation[index].state = .cancelled
            let turn = conversation[index]
            Task { await conversationBackend?.recordAssistant(turnId: turn.id, text: turn.answer, final: false, failed: false, modelId: nil, sessionOnly: false) }
        }
        #if os(iOS)
        speechTurnWarmTask?.cancel(); speechTurnWarmTask = nil
        #endif
        operation?.cancel(); operation = nil; endpointTask?.cancel(); gateway.cancel(); speechOutput.stop()
        // A finished answer has no generation to cancel. Keep an already
        // running camera caption alive across the ordinary playback boundary.
        if interrupted || session.phase != .idle, let cid = conversationBackend?.currentId { localChat?.cancel(conversationId: cid, preserveLivePrefetch: false) }
        stopSpeechPreparation(); neuralSpeech?.stop(); streamingTurn = nil
        #if os(iOS)
        cloudSpeech.stop()
        #endif
        speechLevel = 0; speechEmphasis = 0.35
    }
    private func startEndpointTimer(id: UUID) {
        var config = TurnDetector.Config()
        if protectedVideoConversation { config.noSpeechTimeout = 15 * 60 }
        if strictSpeakerFiltering {
            // PCM identity windows are 1.2 s; do not mistake the deliberate
            // gap between verified chunks for a completed utterance.
            config.silenceComplete = 1.7; config.silenceNeutral = 1.9
            config.silenceIncomplete = 2.2; config.maxSilence = 3
        }
        config.maxTurn = 15 * 60                      // people dictate for minutes; only silence (or the finger) ends a turn
        turn = TurnDetector(config: config, start: .now, learnedPauses: learnedPauses)
        // Speech may already have arrived while the microphone was starting.
        // Seed the detector from the same text the user sees.
        if !session.transcript.isEmpty { turn.transcript(session.transcript, at: .now) }
        endpointTask = Task { [weak self] in
            var voiced = false
            #if os(iOS)
            var flushDeadline: ContinuousClock.Instant?
            #endif
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(60))
                guard let self, self.session.generation == id, self.session.phase == .listening else { return }
                let now = Date.now
                if self.handoffPending, self.awaitingFreshVideoSpeech,
                   ProcessInfo.processInfo.systemUptime > self.handoffDeadline,
                   !self.liveSpeechEvidence.isRecent(at: ProcessInfo.processInfo.systemUptime, within: 2.2) {
                    self.handoffPending = false
                    self.segmenter.beginTurn(full: self.fullTranscript)
                    self.logVoiceDecision("overlap_handoff_expired", "reason=no_confirmed_words")
                }
                // Voice is "on" while activity keeps arriving; 300 ms without it is a pause (not yet the end of the turn).
                let active = now.timeIntervalSince(self.lastSpeech) < (self.strictSpeakerFiltering ? 1.35 : 0.25)
                if active != voiced {
                    self.turn.voice(active: active, at: active ? now : self.lastSpeech); voiced = active
                    self.companion?(.micVoice(active))
                    _ = self.voice.handle(active ? .speechDetected : .endOfTurnCandidate)
                }
                #if os(iOS)
                if active { flushDeadline = nil }
                let decision = self.turn.decide(at: now, realtime: self.liveFrameSource != nil && !self.captureIntent.held && !self.strictSpeakerFiltering)
                #else
                let decision = self.turn.decide(at: now)
                #endif
                if self.captureIntent.held {
                    if decision == .maxDuration { self.timeline.mark(.endpoint_max_duration); self.finishListening(); return }    // hold-to-talk: the finger decides
                    continue
                }
                if self.protectedVideoConversation,
                   ProcessInfo.processInfo.systemUptime < self.handoffSettlingUntil {
                    continue
                }
                switch decision {
                case .listening: continue
                case .endOfTurn(let reason):
                    #if os(iOS)
                    // IT-1224-VOICE. Keep the mic and the turn open while the last few
                    // syllables settle. Re-evaluate new words and VAD on every tick.
                    if self.duplexRun != nil, !self.speechInput.lastResultFinal, self.speechInput.recognizerReady {
                        if flushDeadline == nil {
                            self.speechInput.requestLiveFinalization(reason: "turn_tail")
                            flushDeadline = .now + .milliseconds(180)
                        }
                        if let flushDeadline, ContinuousClock.now < flushDeadline { continue }
                    }
                    #endif
                    self.timeline.mark(.endpoint_automatic)
                    self.logger.info("turn_end \(reason, privacy: .public)")
                    self.logVoiceDecision("endpoint_commit", "reason=\(reason) chars=\(MandarinCompletion.words(self.session.transcript).count) strict=\(self.strictSpeakerFiltering)")
                    self.learnedPauses = self.turn.observedPauses
                    if let quiet = self.turn.silenceStartedAt { self.timeline.mark(.last_user_speech, at: Self.uptime(quiet)) }
                    self.finishListening(); return
                case .noSpeech:
                    self.logVoiceDecision("endpoint_no_speech", "reason=timeout")
                    if self.voice.isActive { self.session.cancel(); self.applyVoice(.noSpeech) } else { self.finishListening() }
                    return
                case .maxDuration:
                    self.timeline.mark(.endpoint_max_duration)
                    self.finishListening(); return
                }
            }
        }
    }
    func finishListening() {
        let id = session.generation
        guard session.transition(.finalizing, for: id) else { return }
        if timeline.time(.endpoint_automatic) == nil && timeline.time(.endpoint_max_duration) == nil {
            timeline.mark(.endpoint_manual)
        }
        endpointTask?.cancel()
        audioLevel = 0
        let duplex = duplexRun != nil && captureIntent.delivery == .conversation && !captureIntent.held
        timeline.mark(.last_user_speech, at: Self.uptime(lastSpeech))
        operation = Task { [weak self] in
            guard let self else { return }
            do {
                // Duplex: the capture keeps running; the next turn starts after this text. Otherwise bounded finalization
                // (waiting for the analyzer's full finalization was a major part of the perceived end-of-turn delay).
                if duplex {
                    self.segmenter.beginTurn(full: self.fullTranscript)
                    self.onsetLength = self.segmenter.position(in: self.fullTranscript)
                    self.liveSpeechEvidence.finishTurn()
                    self.resetOverlap()
                    self.lastBargeText = ""; self.bargeProgress = 0; self.bargeOnset = self.onsetLength
                }
                else {
                    let dictating = self.captureIntent.delivery == .dictation
                    let complete = await self.finishCapture(id: id, timeout: .milliseconds(dictating ? 1800 : 400))
                    guard self.session.generation == id, !Task.isCancelled else { return }
                    self.dictationNeedsReview = dictating && !complete && !self.session.transcript.isEmpty
                    self.companion?(.mic(.off))
                }
                guard self.session.generation == id, !Task.isCancelled else { return }
                let raw = self.session.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !raw.isEmpty else {
                    if self.voice.isActive { self.session.cancel(); self.applyVoice(.noSpeech) }
                    else { self.cancel(); self.message = "没有听清，点按后可以再说一次。" }
                    return
                }
                let text = await SpeechCorrection.correct(raw, budget: self.captureIntent.delivery == .dictation ? .milliseconds(2500) : .milliseconds(850), localCandidate: { [weak self] input in
                    await self?.localSpeechCorrection(input)
                })
                guard self.session.generation == id, self.session.phase == .finalizing, !Task.isCancelled else { return }
                self.session.receiveTranscript(text, for: id)
                if self.captureIntent.delivery == .conversation {
                    _ = self.voice.handle(.turnCommitted); self.timeline.mark(.turn_committed)
                    self.assistantSpeech = ""; self.releasedFirstPhrase = false
                    self.neuralSpeech?.warmUp()
                }
                if self.captureIntent.delivery == .dictation {
                    #if os(iOS)
                    RuntimeLogStore.shared.log(.info, category: "voice-input", "dictation_result",
                        detail: "final=\(!self.dictationNeedsReview) correction=\(SpeechCorrection.enabled) changed=\(raw != text) chars=\(text.count)")
                    #endif
                    if self.dictationNeedsReview { self.message = "识别可能不完整，已保留草稿，请检查后发送。" }
                    self.dictationDraft = text
                    self.session.cancel()
                    return
                }
                #if os(iOS)
                let cameraEnabled = self.liveFrameSource != nil
                // Stop at a non-camera turn so an old visual question does
                // not turn unrelated short speech into another image request.
                let recentCameraQuestions = self.conversation.reversed().prefix(4)
                    .prefix(while: { !$0.images.isEmpty }).reversed().map(\.question)
                let visualFollowUp = cameraEnabled && LiveVisualReusePolicy.isVisualFollowUp(text, recentQuestions: recentCameraQuestions)
                var liveFrame = self.liveFrameSource?()
                let liveImages = liveFrame.map { [$0.image] } ?? []
                if cameraEnabled {
                    if let liveFrame {
                        self.timeline.mark(.camera_frame_selected)
                        if let ready = liveFrame.observationReadyAt { self.timeline.mark(.camera_observation_ready, at: ready) }
                        else { self.timeline.mark(.camera_fallback_required) }
                    } else { self.timeline.mark(.camera_frame_unavailable) }
                }
                self.appendTurn(.init(id: id, question: text, images: liveImages))
                #else
                self.appendTurn(.init(id: id, question: text))
                #endif
                self.session.transition(.thinking, for: id)
                #if os(iOS)
                self.scheduleCallCue(for: id)
                defer { if self.session.generation == id { self.stopCallCue() } }
                if cameraEnabled { self.logVoiceSnapshot(stage: "committed", id: id) }
                // Never make the text model discover a missing cheap observation
                // through an extra tool round-trip. Only commit frames to the chosen route.
                if let frame = liveFrame, let engine = self.localChat {
                    let visualQuestion = LiveVisualReusePolicy.asksAboutScene(text) || visualFollowUp
                    if visualQuestion { self.inspectingFrameTurn = id }
                    defer { if self.inspectingFrameTurn == id { self.inspectingFrameTurn = nil } }
                    if visualQuestion && engine.usesCloud && !engine.videoUsesCloud, let resolver = self.liveFrameResolver {
                        liveFrame = await resolver(frame, text)
                    }
                    guard self.session.generation == id, !Task.isCancelled else { return }
                    liveFrame = await engine.prepareLiveFrame(liveFrame ?? frame, question: text, visualFollowUp: visualFollowUp)
                    guard self.session.generation == id, !Task.isCancelled else { return }
                    if let ready = liveFrame?.observationReadyAt { self.timeline.mark(.camera_observation_ready, at: ready, overwrite: true) }
                    self.logVoiceSnapshot(stage: "visual_prepared", id: id)
                }
                let observation = liveFrame?.observation ?? (cameraEnabled ?
                    (liveFrame == nil ? "当前没有新鲜的相机画面，不能猜测画面内容。" :
                        "本轮有新鲜相机附件，但初步识别未就绪。需要视觉信息时必须调用视觉工具，按用户选择的图片理解模型查看本轮附件，不能猜测。") : nil)
                try await self.execute(text, id: id, liveObservation: observation, liveCachedScene: liveFrame?.semanticCached == true)
                #else
                try await self.execute(text, id: id)
                #endif
            } catch { self.fail(error, id: id) }
        }
    }
    private func localSpeechCorrection(_ text: String) async -> String? {
        // The implementation owns the local-only route. Chat selection is
        // deliberately independent of ASR correction.
        guard let localChat else { return nil }
        return await localChat.speechCorrectionCandidate(text)
    }
    // IT-1224-VOICE (SpeechCorrection.swift). A previous capture's late completion cannot
    // finish a new one. A provisional transcript is editable but must not be auto-sent.
    private func finishCapture(id: UUID, timeout: Duration) async -> Bool {
        let input = speechInput
        let wait = input.recognizerReady ? timeout : .seconds(12)
        let (stream, result) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let finishing = Task { @MainActor [weak self] in
            guard self?.session.generation == id, !Task.isCancelled else { result.finish(); return }
            #if os(iOS)
            let complete = (try? await input.finish()) == true
            #else
            let complete = (try? await input.finish()) != nil
            #endif
            result.yield(complete)
            result.finish()
        }
        let deadline = Task {
            do { try await Task.sleep(for: wait); result.finish() } catch {}
        }
        defer { deadline.cancel(); finishing.cancel(); result.finish() }
        var iterator = stream.makeAsyncIterator()
        let complete = await iterator.next() == true
        if !complete, session.generation == id, !Task.isCancelled {
            finishing.cancel()
            await input.cancel()
        }
        return complete
    }

    func releaseDictation() {
        captureIntent.release()
        if session.phase == .listening { finishListening() }
    }
    func warmDictation() {
        #if os(iOS)
        speechInput.warmDictationAssets()
        #endif
    }
    #if os(iOS)
    /// A finished text answer may still be speaking. Explicit form submission
    /// interrupts its playback, not a pending model/tool run or approval.
    var canSubmitGeneratedUI: Bool {
        guard conversation.last?.state != .pending, confirmation == nil, actionDraft == nil else { return false }
        switch sessionPhase {
        case .idle, .failed, .interrupted, .speaking, .synthesizing: return true
        case .thinking: return conversation.last?.state == .complete && conversation.last?.id == session.generation
        default: return false
        }
    }

    @discardableResult func submitGeneratedUI(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSubmitGeneratedUI, !trimmed.isEmpty, trimmed.count <= 3000 else {
            RuntimeLogStore.shared.log(.warn, category: "genui", "交互提交未接受", detail: "phase=\(sessionPhase) pending=\(conversation.last?.state == .pending)")
            return false
        }
        let previous = conversation.last?.id
        submit(trimmed)
        let accepted = conversation.last?.id != previous && conversation.last?.question == trimmed
        RuntimeLogStore.shared.log(accepted ? .info : .warn, category: "genui", accepted ? "交互提交已接受" : "交互提交未接受")
        return accepted
    }
    #endif

    func submit(_ text: String, images: [ImageAttachment] = [], imagesApproved: Bool = false, speak: Bool = false) {
        guard conversationBackend?.isCurrentRemoteStreaming != true else { message = "此会话正在另一台设备生成回复，请等待完成。"; return }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (!text.isEmpty || !images.isEmpty), text.count <= 3000, images.count <= 3, images.allSatisfy({ $0.data.count <= 900_000 }) else { return }
        if !images.isEmpty && !localVisionAvailable && (!imagesApproved || !grants.contains(.cloudAI)) { message = "请先开启云端 AI，并确认发送所选图片。"; return }
        cancel(); message = nil; speechNotice = nil; sourceNote = nil
        voiceEmotion = .neutral
        speakCurrentTurn = speak
        let id = session.begin()
        approvedImageTurn = imagesApproved ? id : nil
        appendTurn(.init(id: id, question: text, images: images))
        session.transition(.listening, for: id); session.receiveTranscript(text, for: id)
        session.transition(.finalizing, for: id); session.transition(.thinking, for: id)
        operation = Task { [weak self] in
            guard let self else { return }
            await self.speechInput.cancel()
            do { try Task.checkCancellation(); try await self.execute(text, id: id) }
            catch { self.fail(error, id: id) }
        }
    }
    private func execute(_ text: String, id: UUID, liveObservation: String? = nil, liveCachedScene: Bool = false) async throws {
        guard session.generation == id else { throw CancellationError() }
        guard conversationBackend?.isCurrentRemoteStreaming != true else { throw AppFailure.message("此会话正在另一台设备生成回复。") }
        let images = conversation.first(where: { $0.id == id })?.images ?? []
        // Record the user turn first: the agent reads its context (history, images) from the conversation database.
        let sessionOnly = MandarinRouter.isPotentiallySensitive(text) && !grants.contains(.healthMemory)
        let recordedConversation = await conversationBackend?.recordUser(turnId: id, text: text, images: images.map(\.data), sessionOnly: sessionOnly,
                                              inputMode: speakCurrentTurn ? "voice" : "text")
        try Task.checkCancellation()
        #if os(iOS)
        // iPhone: every request goes to the agent (local or cloud model). No keyword routing: the model reads the skill
        // catalog and chooses tools; permissions and confirmations are enforced by the runner.
        guard let engine = localChat, engine.isAvailable else {
            throw AppFailure.message("需要一个语言模型：请在 设置 › 本地模型 下载，或在模型中心选择云端模型。")
        }
        guard images.isEmpty || (liveObservation != nil && engine.videoUsesCloud) ||
              engine.supportsVision || engine.supportsLocalAttachmentAnalysis else { throw AppFailure.message("当前没有可用的图片处理能力。") }
        guard let conversationId = recordedConversation else { throw AppFailure.message("对话未能保存，请重试。") }
        sourceNote = engine.usesCloud ? "云端模型 · \(engine.displayName) · 按用量计费" : "本地模型 · \(engine.displayName) · 设备端运行"
        turnModel[id] = engine.modelId
        timeline.mark(.llm_started)
        // Prepare the playback route while the model is producing its first
        // token. No synthetic acknowledgement or silence is spoken.
        if voice.isActive, speakCurrentTurn, archive.preferences.speakResponses,
           usesNeuralVoice, failedSpeechTurn != id, streamingTurn != id {
            Task { @MainActor [weak self] in
                guard let self, self.session.generation == id, self.mediaMutedTurn != id, self.failedSpeechTurn != id, self.streamingTurn != id,
                      self.timeline.time(.llm_completed) == nil, self.voice.isActive else { return }
                self.startNeural(id: id)
            }
        }
        let onText: @MainActor (String) -> Void = { [weak self] partial in
            guard let self, self.session.generation == id else { return }
            if !partial.isEmpty {
                let first = self.timeline.time(.first_llm_token) == nil
                self.timeline.mark(.first_llm_token)
                if first, self.voice.isActive { self.logVoiceSnapshot(stage: "first_token", id: id) }
            }
            if self.session.answer != partial { self.session.receiveAnswer(partial, for: id) }
            self.updateTurn(id: id, answer: partial)
            if self.grants.contains(.healthMemory) || !MandarinRouter.isPotentiallySensitive(partial) {
                self.conversationBackend?.recordLiveAssistant(turnId: id, text: partial)
            }
            self.streamSpeech(partial, id: id)
        }
        let answer: String
        if let liveObservation, speakCurrentTurn && voice.isActive {
            answer = try await engine.respondLive(conversationId: conversationId, turnId: id, observation: liveObservation, cachedScene: liveCachedScene, onText: onText)
        } else {
            answer = try await engine.respond(conversationId: conversationId, turnId: id, voice: speakCurrentTurn && voice.isActive, onText: onText)
        }
        #else
        // Watch: no on-device agent; answers come from the configured gateway.
        guard grants.contains(.cloudAI) else { throw AppFailure.message("Watch 需要在 iPhone 上配置云端后使用。") }
        guard !MandarinRouter.isPotentiallySensitive(text) || grants.contains(.cloudHealth) else { throw AppFailure.message("这可能包含健康信息，尚未获准发送到云端。") }
        sourceNote = "云端 AI · 按用量计费"
        let answer = try await gateway.respond(endpoint: archive.preferences.endpoint, token: token, turn: id, text: text, healthConsent: grants.contains(.cloudHealth),
                                               research: false, images: images, imageConsent: approvedImageTurn == id, onText: { [weak self] partial in
            self?.session.receiveAnswer(partial, for: id)
            self?.updateTurn(id: id, answer: partial)
        }, onSource: { _ in }, onDelivery: { [weak self] emotion in
            guard let self, self.session.generation == id else { return }
            self.voiceEmotion = emotion
        })
        #endif
        try Task.checkCancellation()
        guard session.generation == id else { return }
        complete(answer, question: text, id: id)
    }
    private func complete(_ answer: String, question: String, id: UUID) {
        let sessionOnly = (MandarinRouter.isPotentiallySensitive(question) || MandarinRouter.isPotentiallySensitive(answer)) && !grants.contains(.healthMemory)
        let model = turnModel.removeValue(forKey: id)
        Task { await conversationBackend?.recordAssistant(turnId: id, text: answer, final: true, failed: false, modelId: model, sessionOnly: sessionOnly) }
        session.receiveAnswer(answer, for: id)
        updateTurn(id: id, answer: answer, state: .complete)
        if grants.contains(.history), approvedImageTurn != id, !MandarinRouter.isPotentiallySensitive(question), !MandarinRouter.isPotentiallySensitive(answer) {
            archive.history.append(.init(id: id, question: question, answer: answer))
            archive.history.removeAll { $0.date < .now.addingTimeInterval(-30 * 86400) }
            archive.history = Array(archive.history.suffix(100)); persist()
        }
        for (stage, duration) in session.stages { logger.info("stage=\(stage, privacy: .public) elapsed=\(duration, privacy: .public)") }
        timeline.mark(.llm_completed)
        guard navigationMutedTurn != id, mediaMutedTurn != id, reattachedTurn != id, archive.preferences.speakResponses && (speakCurrentTurn || !voice.isActive) else {
            session.transition(.idle, for: id)
            if voice.isActive { flushTimeline(); applyVoice(.answerReady(willSpeak: false)) }
            return
        }
        if usesNeuralVoice && failedSpeechTurn != id {
            _ = voice.handle(.answerReady(willSpeak: true))
            if streamingTurn != id { startNeural(id: id) }
            speechInputQueue?.yield(.finish(answer)); speechInputQueue?.finish()
            return
        }
        #if os(iOS)
        // IT-1225-CALL-MODELS (CloudAudio.swift). Never send to another provider on failure.
        session.transition(.idle, for: id)
        message = "朗读不可用，已保留文字。请在模型中心检查语音引擎、API 和权限。"
        speechNotice = message
        if voice.isActive { flushTimeline(); applyVoice(.answerReady(willSpeak: false)) }
        #else
        _ = voice.handle(.answerReady(willSpeak: true))
        do {
            session.transition(.speaking, for: id)
            // Explicit user style wins; health/consequential answers are spoken neutrally; otherwise the reply's intent.
            let consequential = MandarinRouter.isPotentiallySensitive(question) || MandarinRouter.isPotentiallySensitive(answer) || actionDraft != nil
            let style = SpeechStyle.resolve(userChoice: SpeechOutput.userStyle, intent: voiceEmotion, consequential: consequential,
                                            supported: SpeechOutput.supportedStyles)
            try speechOutput.speak(answer, style: style, emotion: voiceEmotion, onExpression: { [weak self] cue in
                guard let self, self.session.generation == id, self.session.phase == .speaking else { return }
                self.voiceEmotion = cue.emotion; self.speechEmphasis = cue.emphasis
            }, onWord: { [weak self] in
                guard let self, self.session.generation == id, self.session.phase == .speaking else { return }
                self.timeline.mark(.first_audio_played)
                self.speechBeat &+= 1
            }) { [weak self] in
                guard let self, self.session.generation == id else { return }
                self.lastPlaybackEnded = .now; self.speechEmphasis = 0.35
                self.voiceEmotion = .neutral; self.session.transition(.idle, for: id)
                self.timeline.mark(.playback_completed); self.flushTimeline()
                if self.voice.isActive { self.applyVoice(.playbackFinished) }   // continuous conversation: listen again
            }
        } catch { logVoiceDecision("session_failure", "domain=\((error as NSError).domain) code=\((error as NSError).code)")
        session.transition(.failed, for: id); message = error.localizedDescription }
        #endif
    }
    func confirmMemory() {
        guard let confirmation, confirmation.valid(), let content = memoryProposal,
              session.phase == .confirming, grants.contains(.memory) else { cancel(); message = "确认已过期，请重新发起。"; return }
        let sensitive = MandarinRouter.isPotentiallySensitive(content)
        guard !sensitive || grants.contains(.healthMemory) else { cancel(); return }
        let id = session.generation
        let record = MemoryRecord(content: content, sensitive: sensitive, sourceTurn: id)
        archive.memories.append(record)
        guard persist() else { archive.memories.removeAll { $0.id == record.id }; return }
        memoryProposal = nil; self.confirmation = nil
        session.transition(.thinking, for: id); complete("已保存这条记忆，你可以随时查看、编辑或删除。", question: session.transcript, id: id)
    }
    func saveAction(_ draft: ActionDraft) {
        guard !isSaving, session.phase == .confirming, actionDraft?.id == draft.id,
              grants.contains(draft.kind == .reminder ? .reminders : .calendar) else { return }
        isSaving = true; defer { isSaving = false }
        guard archive.actionOutcomes[draft.id.uuidString] == nil else { message = "这项操作已提交，请先在系统 App 中核对结果。"; return }
        archive.actionOutcomes[draft.id.uuidString] = "pending"
        guard persist() else { archive.actionOutcomes.removeValue(forKey: draft.id.uuidString); return }
        do {
            let externalID = try calendar.save(draft)
            archive.actionOutcomes[draft.id.uuidString] = externalID; persist()
            actionDraft = nil
            let id = session.generation; session.transition(.thinking, for: id)
            complete("已按你确认的标题和时间保存。", question: session.transcript, id: id)
        } catch { message = error.localizedDescription }
    }
    /// `keepRuns`: leave the agent run of the current conversation going (conversation switch, new chat). Its answer is
    /// written to its own conversation when it finishes. Explicit stop never passes this.
    func cancel(clear: Bool = false, keepRuns: Bool = false, preserveLivePrefetch: Bool = false) {
        resetOverlap()
        if !keepRuns, let index = conversation.firstIndex(where: { $0.id == session.generation && $0.state == .pending }) {
            conversation[index].state = .cancelled
            let turn = conversation[index]
            Task { await conversationBackend?.recordAssistant(turnId: turn.id, text: turn.answer, final: false, failed: false, modelId: nil, sessionOnly: false) }
        }
        #if os(iOS)
        speechTurnWarmTask?.cancel(); speechTurnWarmTask = nil
        #endif
        // An established Runner owns generation; this operation is only its current presentation waiter.
        operation?.cancel(); operation = nil; endpointTask?.cancel(); gateway.cancel(); speechOutput.stop()
        if !keepRuns, let cid = conversationBackend?.currentId {
            localChat?.cancel(conversationId: cid, preserveLivePrefetch: preserveLivePrefetch)
        }
        reattachedTurn = nil; navigationMutedTurn = nil; mediaMutedTurn = nil
        stopSpeechPreparation(); neuralSpeech?.stop(); streamingTurn = nil
        duplexRun = nil; bargeInEnabled = false; pendingTurnStart = nil
        #if os(iOS)
        cloudSpeech.stop()
        #endif
        session.cancel(); memoryProposal = nil; confirmation = nil; actionDraft = nil; researchSources = []
        audioLevel = 0; speechLevel = 0; speechEmphasis = 0.35; voiceEmotion = .neutral; readingMessage = false; approvedImageTurn = nil
        if clear { session = VoiceSession(); sourceNote = nil }
        Task { await speechInput.cancel() }
        companion?(.mic(.off))
        #if !os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }
    func readAloud(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              [.idle, .failed, .interrupted].contains(session.phase) else { return }
        _ = voice.handle(.userStop); cancel()
        #if os(iOS)
        guard let neural = neuralSpeech, neural.isReady else {
            message = "请在模型中心检查语音引擎、API 和权限。"; speechNotice = message; return
        }
        let rid = session.begin(); session.transition(.thinking, for: rid); readingMessage = true
        neural.onMetric = nil
        neural.setRealtimePlayback(false)
        neural.begin(onLevel: { [weak self] level in
            guard let self, self.session.generation == rid else { return }; self.speechLevel = level; self.companion?(.speechLevel(level))
        }, onFirstAudio: { [weak self] in
            guard let self, self.session.generation == rid else { return }; self.session.transition(.speaking, for: rid)
        }, completed: { [weak self] success in
            guard let self, self.session.generation == rid else { return }
            if !success { self.logVoiceDecision("playback_failed", "reason=tts_or_route"); self.message = "无法播放语音，请检查声音设置和音频设备。"; self.speechNotice = self.message }
            self.lastPlaybackEnded = .now; self.readingMessage = false; self.speechLevel = 0; self.session.transition(.idle, for: rid)
        })
        var reader = StreamingSpeechSplitter(continuous: neural.usesContinuousSpeech)
        neural.enqueue(reader.finish(text)); neural.finishInput()
        return
        #endif
        let id = session.begin(); session.transition(.thinking, for: id); readingMessage = true
        operation = Task { [weak self] in
            guard let self else { return }
            await self.speechInput.cancel()
            guard !Task.isCancelled, self.session.generation == id else { return }
            self.session.transition(.speaking, for: id)
            do {
                try self.speechOutput.speak(text, style: SpeechOutput.userStyle ?? .neutral, onExpression: { [weak self] cue in
                    guard let self, self.session.generation == id else { return }
                    self.voiceEmotion = cue.emotion; self.speechEmphasis = cue.emphasis
                }, onWord: { [weak self] in
                    guard let self, self.session.generation == id else { return }; self.speechBeat &+= 1
                }) { [weak self] in
                    guard let self, self.session.generation == id else { return }
                    self.lastPlaybackEnded = .now; self.readingMessage = false; self.voiceEmotion = .neutral
                    self.session.transition(.idle, for: id)
                }
            } catch {
                guard self.session.generation == id else { return }
                self.readingMessage = false; self.session.transition(.failed, for: id); self.message = error.localizedDescription
            }
        }
    }
    private func fail(_ error: Error, id: UUID) {
        guard session.generation == id, !(error is CancellationError) else { return }
        let failure = error as NSError
        logVoiceDecision("session_failure", "domain=\(failure.domain) code=\(failure.code)")
        session.transition(.failed, for: id); message = error.localizedDescription
        if voice.isActive { _ = voice.handle(.processingFailed(error.localizedDescription)) }
        if let index = conversation.firstIndex(where: { $0.id == id }) { conversation[index].state = .failed; conversation[index].failure = error.localizedDescription }
        let partial = conversation.first { $0.id == id }?.answer ?? ""
        Task { await conversationBackend?.recordAssistant(turnId: id, text: partial, final: false, failed: true, modelId: nil, sessionOnly: false) }
        audioLevel = 0
        endpointTask?.cancel(); speechOutput.stop(); gateway.cancel(); stopSpeechPreparation(); neuralSpeech?.stop(); streamingTurn = nil
        duplexRun = nil; bargeInEnabled = false                     // the capture is torn down below; the next start rebuilds it
        #if os(iOS)
        cloudSpeech.stop()
        #endif
        speechLevel = 0
        Task { await speechInput.cancel() }
        companion?(.mic(.off))
    }
    private func updateTurn(id: UUID, answer: String, state: ConversationTurn.State? = nil) {
        guard session.generation == id, let index = conversation.firstIndex(where: { $0.id == id }) else { return }
        guard conversation[index].answer != answer || (state != nil && conversation[index].state != state) else { return }
        var turn = conversation[index]
        turn.answer = answer
        if let state { turn.state = state }
        conversation[index] = turn
    }
    /// IT-1225-CALL-MODELS (CloudAudio.swift). Only the chosen and authorized route may speak.
    private var usesNeuralVoice: Bool {
        guard let neural = neuralSpeech else { return false }
        return neural.isReady
    }

    /// Streaming speech: each newly stable sentence of the answer is queued for synthesis while generation continues.
    private func streamSpeech(_ partial: String, id: UUID) {
        guard navigationMutedTurn != id, mediaMutedTurn != id, reattachedTurn != id, streamingTurn == id || usesNeuralVoice,
              archive.preferences.speakResponses && (speakCurrentTurn || !voice.isActive),
              session.generation == id, failedSpeechTurn != id else { return }
        if streamingTurn != id { startNeural(id: id) }
        speechInputQueue?.yield(.update(partial))
    }

    private func stopSpeechPreparation() {
        speechPreparationToken = UUID()
        speechInputQueue?.finish(); speechInputQueue = nil
        speechPreparation?.cancel(); speechPreparation = nil
    }

    /// A single ordered worker owns the splitter for this answer. Regex and
    /// normalization never execute on the UI executor; only ready audio chunks
    /// return to it. A reset or finish must not overtake an earlier update.
    private func beginSpeechPreparation(id: UUID, realtime: Bool) {
        stopSpeechPreparation()
        let token = speechPreparationToken
        let (stream, continuation) = AsyncStream<SpeechPreparationInput>.makeStream()
        speechInputQueue = continuation
        // IT-1225-PROSODY. Capture the selected engine's text policy before the first model delta.
        let continuous = neuralSpeech?.usesContinuousSpeech ?? false
        speechPreparation = Task.detached(priority: .userInitiated) { [weak self] in
            var splitter = StreamingSpeechSplitter(realtime: realtime, continuous: continuous)
            var stepText = ""
            for await input in stream {
                guard !Task.isCancelled else { return }
                let chunks: [StreamingSpeechSplitter.Chunk]
                let final: Bool
                switch input {
                case .update(let partial):
                    final = false
                    if partial.isEmpty {
                        chunks = splitter.restart(flushing: stepText); stepText = ""
                    } else if partial == stepText {
                        continue
                    } else {
                        stepText = partial; chunks = splitter.updateChunks(partial)
                    }
                case .finish(let answer):
                    final = true; chunks = splitter.finishChunks(answer)
                }
                guard !Task.isCancelled else { return }
                if !chunks.isEmpty || final {
                    await MainActor.run { [weak self] in
                        guard let self, self.speechPreparationToken == token,
                              self.session.generation == id, self.streamingTurn == id,
                              let neural = self.neuralSpeech else { return }
                        self.speak(chunks, on: neural)
                        if final { neural.finishInput() }
                    }
                }
                if final { return }
            }
        }
    }

    /// Queues chunks and remembers where each one's source starts, so the chunk that is playing can be located in the answer's segments.
    private func speak(_ chunks: [StreamingSpeechSplitter.Chunk], on neural: any StreamingSpeechEngine) {
        for chunk in chunks { companionChunks.append((chunk.text.count, chunk.sourceStart)) }
        speak(chunks.map(\.text), on: neural)
    }

    /// The speech clock: which queued chunk is playing, from what the engine reports as fully played (no audio-engine change needed).
    private func companionAdvanceChunk(turn: UUID) {
        guard companion != nil, let neural = neuralSpeech else { return }
        let played = neural.playedText.count
        var cumulative = 0, index = 0
        for chunk in companionChunks {
            guard cumulative + chunk.length <= played else { break }
            cumulative += chunk.length; index += 1
        }
        guard index != companionPlayedChunks, index < companionChunks.count else { return }
        companionPlayedChunks = index
        companion?(.speechChunk(turn: turn, sourceStart: companionChunks[index].start))
    }

    private func speak(_ chunks: [String], on neural: any StreamingSpeechEngine) {
        guard !chunks.isEmpty else { return }
        if !releasedFirstPhrase {
            #if os(iOS)
            stopCallCue()
            #endif
            releasedFirstPhrase = true; timeline.mark(.first_stable_phrase)
        }
        assistantSpeech += chunks.joined()
        // IT-1225-VOICE17. A provider can declare delivery before its first stable phrase.
        neural.setDelivery(voiceEmotion)
        neural.enqueue(chunks)
    }

    private func startNeural(id: UUID) {
        guard mediaMutedTurn != id else { return }
        let realtime = voice.isActive && speakCurrentTurn
        streamingTurn = id; beginSpeechPreparation(id: id, realtime: realtime)
        neuralSpeech?.setRealtimePlayback(realtime)
        companionChunks = []; companionPlayedChunks = -1
        companion?(.speechPreparing(turn: id))
        neuralSpeech?.onMetric = { [weak self] event in
            guard let self, self.session.generation == id, self.streamingTurn == id else { return }
            if event == .tts_synthesis_started { self.synthesisStartedTurn = id }
            self.timeline.mark(event)
        }
        neuralSpeech?.begin(onLevel: { [weak self] level in
            guard let self, self.session.generation == id else { return }
            self.speechLevel = level
            self.companion?(.speechLevel(level))
            self.companionAdvanceChunk(turn: id)
        }, onFirstAudio: { [weak self] in
            guard let self, self.session.generation == id else { return }
            let first = self.timeline.time(.first_audio_played) == nil
            self.timeline.mark(.first_audio_played); self.timeline.footprintMB = Self.footprintMB()
            #if os(iOS)
            if first { self.logVoiceSnapshot(stage: "first_playback", id: id) }
            #endif
            self.session.transition(.speaking, for: id)
            self.companionAdvanceChunk(turn: id)
            _ = self.voice.handle(.answerReady(willSpeak: true))
        }, completed: { [weak self] success in
            guard let self, self.session.generation == id else { return }
            if !success { self.message = "无法播放语音，请检查声音设置和音频设备。"; self.speechNotice = self.message }
            if !success && self.timeline.time(.llm_completed) == nil {
                // A route preparation failure must not re-arm the microphone
                // before the current model answer is finished.
                self.failedSpeechTurn = id
                self.stopSpeechPreparation(); self.streamingTurn = nil
                return
            }
            self.stopSpeechPreparation(); self.streamingTurn = nil; self.lastPlaybackEnded = .now; self.timeline.mark(.playback_completed); self.speechLevel = 0
            self.session.transition(.idle, for: id)
            self.flushTimeline()
            if self.voice.isActive { self.applyVoice(.playbackFinished) }   // continuous conversation: listen again
        })
    }

    private static func footprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return kr == KERN_SUCCESS ? Int(info.phys_footprint / 1_000_000) : -1
    }

    #if os(iOS)
    private func logVoiceSnapshot(stage: String, id: UUID) {
        guard let line = timeline.jsonLine() else { return }
        RuntimeLogStore.shared.log(.info, category: "live-voice", "voice_timeline_snapshot", detail: "stage=\(stage) id=\(id.uuidString.prefix(8)) \(line)")
    }
    #endif

    /// Appends this turn's timestamps (relative to end of speech, ms) to Documents/voice-metrics.jsonl. No text is written.
    private func flushTimeline() { writeTimeline(timeline); timeline = VoiceTimeline() }

    /// Monotonic seconds (`systemUptime`) for a wall-clock instant observed moments ago.
    private static func uptime(_ date: Date) -> Double { ProcessInfo.processInfo.systemUptime - Date.now.timeIntervalSince(date) }

    private func writeTimeline(_ timeline: VoiceTimeline) {
        if let line = timeline.jsonLine(), let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            let url = dir.appendingPathComponent("voice-metrics.jsonl")
            if let h = try? FileHandle(forWritingTo: url) { defer { try? h.close() }; _ = try? h.seekToEnd(); try? h.write(contentsOf: Data((line + "\n").utf8)) }
            else { try? Data((line + "\n").utf8).write(to: url, options: .completeFileProtectionUntilFirstUserAuthentication) }
            logger.info("voice_turn \(line, privacy: .public)")
        }
    }
    func newConversation() { _ = voice.handle(.userStop); cancel(clear: true, keepRuns: true); conversation = []; dictationDraft = nil; message = nil; conversationBackend?.beginNew(); companion?(.focus(conversation: nil)) }
    /// Opens a stored conversation (from the sidebar) and continues it.
    func openConversation(_ id: UUID) async {
        newConversation()
        guard let backend = conversationBackend else { return }
        conversation = await backend.open(id)
        #if os(iOS)
        if let runner = AgentPlatform.shared.currentRunner {
            let active = await runner.activeRuns()
            guard backend.currentId == id else { return }
            if let run = active.first(where: { $0.conversationId == id }),
               let tag = run.tag, let turn = UUID(uuidString: tag),
               let index = conversation.firstIndex(where: { $0.id == turn }) {
                let partial = AgentPlatform.shared.liveText[id] ?? conversation[index].answer
                conversation[index].state = .pending
                conversation[index].answer = partial
                reattachedTurn = turn
                session.restoreThinking(turn: turn, question: conversation[index].question, partial: partial)
            } else {
                // Finalization can race the initial database read.
                conversation = await backend.open(id)
            }
        }
        #endif
        companion?(.focus(conversation: id))
    }
    #if os(iOS)
    /// A returning page reads the same running task; updates do not depend on its original waiter.
    func receiveReattachedText(turn: UUID, text: String) {
        guard reattachedTurn == turn, session.generation == turn else { return }
        session.receiveAnswer(text, for: turn)
        updateTurn(id: turn, answer: text)
    }

    func receiveStoredFinal(turn: UUID, text: String, failed: Bool, cancelled: Bool) {
        guard let index = conversation.firstIndex(where: { $0.id == turn }),
              reattachedTurn == turn || session.generation != turn else { return }
        conversation[index].answer = text
        conversation[index].state = failed ? .failed : cancelled ? .cancelled : .complete
        if reattachedTurn == turn {
            reattachedTurn = nil
            session.receiveAnswer(text, for: turn)
            _ = session.transition(failed ? .failed : .idle, for: turn)
        }
    }
    #endif
    func openSavedTurn(_ entry: HistoryEntry) {
        guard grants.contains(.history), let saved = archive.history.first(where: { $0.id == entry.id }) else { return }
        newConversation()
        let id = session.begin()
        var turn = ConversationTurn(id: id, question: saved.question, createdAt: saved.date)
        turn.answer = saved.answer; turn.state = .complete; conversation = [turn]
        session.transition(.listening, for: id); session.receiveTranscript(saved.question, for: id)
        session.transition(.finalizing, for: id); session.transition(.thinking, for: id)
        session.receiveAnswer(saved.answer, for: id); session.transition(.idle, for: id)
        sourceNote = "本机保存的消息"
    }
    private func appendTurn(_ turn: ConversationTurn) {
        conversation.append(turn)
        while conversation.count > 80 || conversation.reduce(0, { $0 + $1.images.reduce(0, { $0 + $1.data.count }) }) > 12_000_000 {
            conversation.removeFirst()
        }
    }
    func refreshAccount() async {
        accountRefreshGeneration &+= 1
        let generation = accountRefreshGeneration
        let endpoint = archive.preferences.endpoint, credential = token
        do {
            let result = try await gateway.account(endpoint: endpoint, token: credential)
            guard generation == accountRefreshGeneration, endpoint == archive.preferences.endpoint, credential == token else { return }
            account = result
        } catch {
            guard generation == accountRefreshGeneration, endpoint == archive.preferences.endpoint, credential == token else { return }
            account = nil; message = error.localizedDescription
        }
    }
    func editMemory(id: UUID, text: String, revision: Int) {
        guard let index = archive.memories.firstIndex(where: { $0.id == id }) else { return }
        if MandarinRouter.isPotentiallySensitive(text) && !grants.contains(.healthMemory) { message = "健康信息需要单独授权。"; return }
        do { try archive.memories[index].edit(text, expectedRevision: revision); archive.memories[index].sensitive = MandarinRouter.isPotentiallySensitive(text); persist() }
        catch { message = "记忆已被更新，请重新打开后编辑。" }
    }
    func deleteMemory(_ id: UUID) { archive.memories.removeAll { $0.id == id }; reviewing = []; persist() }
    func reviewMemory() {
        guard grants.contains(.consolidation), grants.contains(.history), grants.contains(.memory) else { message = "请先开启历史、长期记忆和本地记忆整理。"; return }
        reviewing = MemoryReview.candidates(from: archive.history, existing: archive.memories)
    }
    func saveReviewedCandidate(_ proposal: ConsolidationProposal) {
        guard grants.contains(.memory), grants.contains(.consolidation), reviewing.contains(where: { $0.id == proposal.id }),
              let source = proposal.sources.first, archive.history.contains(where: { $0.id == source }),
              !MandarinRouter.isPotentiallySensitive(proposal.content) else { message = "来源或授权已变化，请重新整理。"; return }
        let record = MemoryRecord(content: proposal.content, sensitive: false, sourceTurn: source)
        archive.memories.append(record)
        guard persist() else { archive.memories.removeAll { $0.id == record.id }; return }
        reviewing.removeAll { $0.id == proposal.id }
    }
    func exportData() throws -> URL {
        let directory = URL.temporaryDirectory.appending(path: "iTalk-export", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "italk-export.json")
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(archive).write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }
    func deleteAll() {
        accountRefreshGeneration &+= 1
        newConversation()
        do {
            try disk?.remove()
            let export = URL.temporaryDirectory.appending(path: "iTalk-export", directoryHint: .isDirectory)
            if FileManager.default.fileExists(atPath: export.path) { try FileManager.default.removeItem(at: export) }
            archive = PrivateArchive(); account = nil; reviewing = []; message = "已删除本机数据和凭证；系统健康、日历及服务器账本未被修改。"
        }
        catch { message = "删除失败，请解锁后重试。" }
    }
}
