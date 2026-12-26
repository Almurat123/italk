import Foundation
import AVFoundation
import UIKit
import Observation
import os
import AgentRuntime
import NeuralSpeech
import AssistantCore
import Darwin
import MLXProvider

/// Catalog entry for on-device lightweight streaming voice engines (`sherpa-onnx` VITS / MeloTTS).
/// Uses iTalk's verified, multi-source distribution (`hf-mirror.com` for Mainland China + `huggingface.co`).
struct VoiceEngineDescriptor: Identifiable, Equatable, Sendable {
    enum Availability: Equatable, Sendable { case installed, downloadable }
    let id: String
    let name: String
    let subtitle: String
    let tags: [String]
    let builtInDefault: Bool
    let availability: Availability
}

/// One voice of an engine.
struct VoiceOption: Identifiable, Equatable {
    enum Gender: String { case female, male }
    let id: String
    let name: String
    let note: String
    let gender: Gender
}

/// Which engine speaks, which voice, and what the player needs to know about it.
struct NeuralRoute {
    let synth: any NeuralSynthesizer
    let voice: String
    let speed: Float
}

struct LegacyCleanupReport: Equatable {
    var bytes: Int64
    var items: Int
}

// IT-1225-VOICE17 (CustomVoiceEngine.swift). The text model, microphone and vision route remain unchanged.
nonisolated final class PhoneExpressiveSpeaker: NeuralSynthesizer {
    let engineId = CustomVoiceEngine.id
    let sampleRate = 24000.0
    let supportsNativeSpeed = false
    private let engine: CustomVoiceEngine

    private let gate: Foreground
    private final class Foreground: @unchecked Sendable {
        let state: SpeechActivityGate
        private let observers: [NSObjectProtocol]
        @MainActor init() {
            let phase = UIApplication.shared.applicationState
            let gate = SpeechActivityGate(phase == .active ? .active : (phase == .background ? .background : .interrupted))
            state = gate
            let center = NotificationCenter.default
            // IT-1225-PROSODY (AssistantCore/CallStream.swift). Temporary loss of focus
            // suspends generation in place, without throwing away the current voice.
            observers = [
                center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in gate.update(.interrupted) },
                center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in gate.update(.background) },
                center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in gate.update(.active) }
            ]
        }
        deinit { for observer in observers { NotificationCenter.default.removeObserver(observer) } }
    }

    @MainActor init(folder: URL) {
        let gate = Foreground()
        self.gate = gate
        engine = CustomVoiceEngine(directory: folder, foreground: { gate.state.canCompute() })
    }
    func load(voice: String) async throws { try await engine.load() }
    func unload() async { await engine.unload() }

    static func instruction(_ style: String?) -> String {
        switch style {
        case "calm": "声音温柔放松，像在耐心地陪朋友说话，注意自然停顿。"
        case "happy": "轻松明快，带着真诚的笑意，语气自然，不要夸张。"
        case "serious": "用沉着清晰的口吻解释，重点明确，语气平稳。"
        case "sad": "轻声、克制、体贴地说，语速稍慢。"
        case "curious": "带着自然的好奇心，语调轻快，尾音略微上扬。"
        // IT-1225-PROSODY (AssistantCore/CallStream.swift). Guide pace once, leaving expression to the voice.
        default: "语速适中偏快，口语自然流畅，像和朋友面对面聊天。"
        }
    }

    func stream(_ text: String, voice: String, speed: Float, style: String?) -> AsyncThrowingStream<[Float], Error> {
        AsyncThrowingStream { continuation in
            let task = Task(priority: .userInitiated) { [engine] in
                do {
                    try await engine.speak(text, voice: voice, instruction: Self.instruction(style)) { samples in
                        if case .terminated = continuation.yield(samples) { throw CancellationError() }
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Owns optional phone voices. Keep retired artifacts separate from current downloads.
@MainActor @Observable final class NeuralVoiceCenter {
    enum State: Equatable { case unavailable, notInstalled, downloading(DownloadProgress), verifying, installed, failed(String) }
    enum Preview: Equatable { case idle, preparing(String), playing(String), failed(String) }

    static let voiceKey = "italk.voice.neural.id", speedKey = "italk.voice.neural.speed"
    static let engineKey = "italk.voice.engine.v4"
    static let meloEngineId = "vits-melo-tts-zh-en"
    static let vitsZhLLEngineId = "vits-zh-ll"
    static let expressiveId = CustomVoiceEngine.id
    static let deliveryKey = "italk.voice.customvoice.style"
    static let expressiveVoices = [
        VoiceOption(id: "q17-serena", name: "Serena", note: "温和轻松 · 普通话", gender: .female),
        VoiceOption(id: "q17-vivian", name: "Vivian", note: "明亮有活力 · 普通话", gender: .female),
        VoiceOption(id: "q17-uncle-fu", name: "傅叔", note: "沉稳亲切 · 普通话", gender: .male)
    ]

    /// v12 device benchmark: 4 threads reduced first PCM and RTF on
    /// iPhone17,2 with the bilingual Melo model. Do not extrapolate to
    /// untested devices or the other voice engine.
    private static func meloThreadCount() -> Int {
        var size = 0
        guard sysctlbyname("hw.machine", nil, &size, nil, 0) == 0, size > 0 else { return 2 }
        var machine = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.machine", &machine, &size, nil, 0) == 0 else { return 2 }
        let hardware = String(decoding: machine.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        let thermal = ProcessInfo.processInfo.thermalState
        return hardware == "iPhone17,2" && thermal != .serious && thermal != .critical ? 4 : 2
    }

    private static let speedMedianKey = "italk.voice.speed.median.v3"
    private static let cleanupKey = "italk.voice.legacy-cleanup.v2"
    private static let obsoleteKeys = [
        "italk.voice.moss.rtf", "italk.voice.engine", "italk.voice.engine.v3",
        "italk.voice.migrated.v2", "italk.voice.system.id", "italk.voice.speed.median.v2",
    ]

    /// MeloTTS bilingual built-in voice (sid 0).
    static let voices: [VoiceOption] = [
        VoiceOption(id: "melo-zh-en", name: "清朗双语", note: "中英自然混合 · 极速流式", gender: .female),
    ]

    /// VITS-zh-ll built-in 5 Chinese speakers (sid 0...4).
    static let vitsZhLLVoices: [VoiceOption] = [
        VoiceOption(id: "vits-ll-0", name: "晓雯", note: "柔和自然 · 中文", gender: .female),
        VoiceOption(id: "vits-ll-1", name: "清欢", note: "清亮活泼 · 中文", gender: .female),
        VoiceOption(id: "vits-ll-2", name: "知秋", note: "沉稳温和 · 中文", gender: .female),
        VoiceOption(id: "vits-ll-3", name: "明远", note: "清晰干练 · 中文", gender: .male),
        VoiceOption(id: "vits-ll-4", name: "语墨", note: "舒缓叙事 · 中文", gender: .female),
    ]

    static func voices(for engineId: String) -> [VoiceOption] {
        switch engineId {
        case vitsZhLLEngineId: vitsZhLLVoices
        case expressiveId: expressiveVoices
        default: voices
        }
    }

    static func displayName(for id: String) -> String {
        for list in [voices, vitsZhLLVoices, expressiveVoices] {
            if let v = list.first(where: { $0.id == id }) { return v.name }
        }
        return voices.first?.name ?? "未选择"
    }

    private static var defaultVoice: String { voices.first?.id ?? "melo-zh-en" }

    let artifact = ModelCatalog.meloTTS
    private(set) var selectedEngineId: String = NeuralVoiceCenter.meloEngineId
    private(set) var engineStates: [String: State] = [:]
    private(set) var engineDiskBytes: [String: Int64] = [:]
    private(set) var enginePartialBytes: [String: Int64] = [:]
    private(set) var loadSeconds: Double?
    private(set) var preview: Preview = .idle
    private(set) var lastCleanup: LegacyCleanupReport?
    private(set) var lastError: String?
    private(set) var synthesis: SynthesisSpeedTracker
    private(set) var firstAudioMs: Double?

    @ObservationIgnored private var store: ModelStore?
    @ObservationIgnored private var root: URL?
    @ObservationIgnored private var speakers: [String: any NeuralSynthesizer] = [:]
    var speaker: SherpaOnnxSpeaker? { speakers[selectedEngineId] as? SherpaOnnxSpeaker }
    @ObservationIgnored private var installTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var warming: Task<Void, Never>?
    @ObservationIgnored private var measuring: Task<Void, Never>?
    @ObservationIgnored private var releaseTask: Task<Void, Never>?
    private static func timingKey(_ id: String) -> String {
        id == meloEngineId ? speedMedianKey : speedMedianKey + "." + id
    }
    @ObservationIgnored private var previewOutput: NeuralSpeechOutput?
    @ObservationIgnored private var meters: [String: DownloadSpeedMeter] = [:]
    @ObservationIgnored private var activeStreams = 0
    // Read by the camera scheduler. The audio queue has priority until all
    // currently requested synthesis is finished.
    @ObservationIgnored private var synthesisCompleteForPlayback = false
    var visualSpeculationSafe: Bool { activeStreams == 0 || synthesisCompleteForPlayback }
    func markSynthesisComplete(_ complete: Bool) { synthesisCompleteForPlayback = complete }
    @ObservationIgnored private var liveResidency = false
    @ObservationIgnored private var lastLiveMemoryWarning: TimeInterval = -.infinity
    @ObservationIgnored private var extraLead = 0.0
    @ObservationIgnored private var memoryWarningObserver: NSObjectProtocol?
    @ObservationIgnored private let log = Logger(subsystem: "com.italk.assistant", category: "neural-voice")

    init() {
        let defaults = UserDefaults.standard
        for key in Self.obsoleteKeys { defaults.removeObject(forKey: key) }
        if let saved = defaults.string(forKey: Self.engineKey),
           [Self.meloEngineId, Self.vitsZhLLEngineId, Self.expressiveId].contains(saved) {
            selectedEngineId = saved
        }
        let seed = defaults.double(forKey: Self.timingKey(defaults.string(forKey: Self.engineKey) ?? Self.meloEngineId))
        synthesis = SynthesisSpeedTracker(seed: seed > 0 ? seed : nil)
        if let bytes = defaults.object(forKey: Self.cleanupKey) as? Int64, bytes > 0 { lastCleanup = LegacyCleanupReport(bytes: bytes, items: 0) }
        migrateSelection()
        guard let root = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("iTalk/Voices", isDirectory: true), let s = try? ModelStore(root: root) else {
            engineStates[Self.meloEngineId] = .unavailable
            return
        }
        store = s
        self.root = root
        memoryWarningObserver = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleMemoryWarning() }
        }
        Task { await refresh() }
    }

    func setLiveResidency(_ enabled: Bool) {
        liveResidency = enabled
        if enabled {
            measuring?.cancel()
            warmUp()
        } else {
            releaseIfIdle()
        }
    }

    private func handleMemoryWarning() {
        let now = ProcessInfo.processInfo.systemUptime
        let repeated = now - lastLiveMemoryWarning < 12
        lastLiveMemoryWarning = now
        let available = os_proc_available_memory()
        let thermal = ProcessInfo.processInfo.thermalState
        let retain = selectedEngineId != Self.expressiveId && liveResidency && !repeated && available >= 700_000_000 && thermal != .serious && thermal != .critical
        if !retain { warming?.cancel(); warming = nil }
        measuring?.cancel(); measuring = nil
        let activeId = selectedEngineId
        let speaking = activeStreams > 0
        for (id, sp) in speakers {
            if id != activeId || (!speaking && !retain) {
                Task { await sp.unload() }
            }
        }
        RuntimeLogStore.shared.log(.warn, category: "neural-tts", retain ? "live_tts_retained" : "收到系统内存警告，已释放空闲语音模型", detail: "active=\(activeId) speaking=\(speaking) availableMB=\(available / 1_000_000) repeated=\(repeated)")
    }

    // MARK: Engine Catalog & Selection

    func artifact(for engineId: String) -> ModelArtifact? {
        ModelCatalog.speech.first { $0.id == engineId }
    }

    func state(for engineId: String) -> State {
        engineStates[engineId] ?? .notInstalled
    }

    func diskBytes(for engineId: String) -> Int64 {
        engineDiskBytes[engineId] ?? 0
    }

    func partialBytes(for engineId: String) -> Int64 {
        enginePartialBytes[engineId] ?? 0
    }

    var engines: [VoiceEngineDescriptor] {
        [
            VoiceEngineDescriptor(
                id: Self.meloEngineId,
                name: "MeloTTS 中英双语",
                subtitle: "极速轻量流式 · 纯 CPU 低发热 · 约 191 MB",
                tags: ["中英双语", "轻量", "流式", "低发热", "melo", "vits"],
                builtInDefault: true,
                availability: state(for: Self.meloEngineId) == .installed ? .installed : .downloadable
            ),
            VoiceEngineDescriptor(
                id: Self.expressiveId,
                name: "Qwen3-TTS 1.7B",
                subtitle: "情感语音 · 手机离线 · 1.97 GB",
                tags: ["中文", "语气", "情感", "qwen", "千问", "mlx"],
                builtInDefault: false,
                availability: state(for: Self.expressiveId) == .installed ? .installed : .downloadable
            ),
            VoiceEngineDescriptor(
                id: Self.vitsZhLLEngineId,
                name: "VITS 中文多音色",
                subtitle: "5 种中文声线 · 纯 CPU 低发热 · 约 135 MB",
                tags: ["中文", "多音色", "轻量", "流式", "vits"],
                builtInDefault: false,
                availability: state(for: Self.vitsZhLLEngineId) == .installed ? .installed : .downloadable
            ),
        ]
    }

    var selectedEngine: VoiceEngineDescriptor {
        engines.first(where: { $0.id == selectedEngineId }) ?? engines[0]
    }

    /// Backwards-compatible state accessors for the default MeloTTS engine.
    var state: State { state(for: Self.meloEngineId) }
    var isInstalled: Bool { state(for: selectedEngineId) == .installed }
    var diskBytes: Int64 { diskBytes(for: selectedEngineId) }
    var partialBytes: Int64 { partialBytes(for: selectedEngineId) }
    @ObservationIgnored weak var audioModels: LocalModelCenter?
    var cloudSelected: Bool { !CallCatalog.currentSpeech.isEmpty }
    var playbackReady: Bool { cloudSelected ? audioModels?.speechRoute(speed: Float(speed)) != nil : canSpeak }
    var canSpeak: Bool { state(for: selectedEngineId) == .installed }
    var speedClass: VoiceSpeedClass { VoiceSpeedClass(rtf: synthesis.median) }
    var isSpeaking: Bool { activeStreams > 0 }
    var isDownloading: Bool {
        engineStates.values.contains {
            if case .downloading = $0 { return true }
            if case .verifying = $0 { return true }
            return false
        }
    }

    private func voicePrefKey(for engineId: String) -> String {
        engineId == Self.meloEngineId ? Self.voiceKey : "italk.voice.engine.\(engineId).voice"
    }

    var voiceID: String {
        get {
            let stored = UserDefaults.standard.string(forKey: Self.voiceKey)
            return LegacyVoiceMigration.resolve(stored: stored, available: activeVoices.map(\.id), fallback: Self.defaultVoice)
        }
        set { UserDefaults.standard.set(newValue, forKey: Self.voiceKey) }
    }

    var activeVoices: [VoiceOption] { Self.voices(for: selectedEngineId) }

    var activeVoiceID: String {
        get {
            let available = activeVoices
            let key = voicePrefKey(for: selectedEngineId)
            let stored = UserDefaults.standard.string(forKey: key) ?? ""
            if available.contains(where: { $0.id == stored }) { return stored }
            return available.first?.id ?? Self.defaultVoice
        }
        set {
            UserDefaults.standard.set(newValue, forKey: voicePrefKey(for: selectedEngineId))
            UserDefaults.standard.set(newValue, forKey: Self.voiceKey)
        }
    }

    var voiceName: String { Self.displayName(for: activeVoiceID) }

    var speed: Double {
        get { CallPlayback.speed(UserDefaults.standard.double(forKey: Self.speedKey)) }
        set { UserDefaults.standard.set(CallPlayback.speed(newValue), forKey: Self.speedKey) }
    }

    private func migrateSelection() {
        let defaults = UserDefaults.standard
        guard let stored = defaults.string(forKey: Self.voiceKey) else { return }
        if Self.vitsZhLLVoices.contains(where: { $0.id == stored }) { return }
        let resolved = LegacyVoiceMigration.resolve(stored: stored, available: Self.voices.map(\.id), fallback: Self.defaultVoice)
        if resolved != stored { defaults.set(resolved, forKey: Self.voiceKey) }
    }

    func selectEngine(_ id: String) {
        guard state(for: id) == .installed else { return }
        stopPreview()
        guard activeStreams == 0 else { lastError = "请在朗读结束后切换语音引擎。"; return }
        lastError = nil
        let seed = UserDefaults.standard.double(forKey: Self.timingKey(id))
        synthesis = SynthesisSpeedTracker(seed: seed > 0 ? seed : nil)
        firstAudioMs = nil; loadSeconds = nil
        warming?.cancel(); warming = nil
        measuring?.cancel(); measuring = nil
        extraLead = 0
        for (otherId, sp) in speakers where otherId != id {
            Task { await sp.unload() }
        }
        selectedEngineId = id
        UserDefaults.standard.set(id, forKey: Self.engineKey)
        UserDefaults.standard.set(activeVoiceID, forKey: Self.voiceKey)
    }

    /// Selects a voice for the active engine and schedules a preview after the current UI frame paints.
    func select(_ id: String) {
        guard activeVoices.contains(where: { $0.id == id }) else { return }
        activeVoiceID = id
        Task { @MainActor [weak self] in
            await Task.yield()
            self?.playPreview(id)
        }
    }

    // MARK: Refresh & Storage

    func clearPartialDownload(engineId: String = NeuralVoiceCenter.meloEngineId) {
        guard let store, installTasks[engineId] == nil, state(for: engineId) != .installed else { return }
        Task { [weak self] in
            try? await store.clearPartialDownloads()
            await self?.refresh()
        }
    }

    func refresh() async {
        guard let store else { return }
        for art in ModelCatalog.speech {
            if case .downloading = engineStates[art.id] { continue }
            if await store.isInstalled(art), await store.validateInstalled(art) {
                if speakers[art.id] == nil, let dir = await store.directory(for: art.id) {
                    if art.id == Self.meloEngineId {
                        let threads = Self.meloThreadCount()
                        speakers[art.id] = SherpaOnnxSpeaker(
                            engineId: art.id,
                            modelDirectory: dir,
                            sampleRate: 44_100,
                            numThreads: threads,
                            voiceMap: ["melo-zh-en": 0]
                        )
                        RuntimeLogStore.shared.log(.info, category: "neural-tts", "melo_thread_configuration", detail: "threads=\(threads)")
                    } else if art.id == Self.expressiveId {
                        speakers[art.id] = PhoneExpressiveSpeaker(folder: dir)
                    } else if art.id == Self.vitsZhLLEngineId {
                        speakers[art.id] = SherpaOnnxSpeaker(
                            engineId: art.id,
                            modelDirectory: dir,
                            sampleRate: 16_000,
                            numThreads: 2,
                            voiceMap: [
                                "vits-ll-0": 0,
                                "vits-ll-1": 1,
                                "vits-ll-2": 2,
                                "vits-ll-3": 3,
                                "vits-ll-4": 4,
                            ]
                        )
                    }
                }
                engineStates[art.id] = .installed
                engineDiskBytes[art.id] = art.totalBytes
                enginePartialBytes[art.id] = 0
            } else {
                if engineStates[art.id] != .verifying { engineStates[art.id] = .notInstalled }
                speakers[art.id] = nil
                engineDiskBytes[art.id] = 0
                enginePartialBytes[art.id] = await store.partialBytes(for: art)
            }
        }
        // If selected engine is not installed, fall back to whichever lightweight engine is installed.
        if state(for: selectedEngineId) != .installed {
            if state(for: Self.meloEngineId) == .installed {
                selectedEngineId = Self.meloEngineId
                UserDefaults.standard.set(Self.meloEngineId, forKey: Self.engineKey)
            } else if state(for: Self.vitsZhLLEngineId) == .installed {
                selectedEngineId = Self.vitsZhLLEngineId
                UserDefaults.standard.set(Self.vitsZhLLEngineId, forKey: Self.engineKey)
            }
        }
        await cleanUpLegacyEngine()
    }

    // MARK: Retired heavy engine cleanup (MOSS, Qwen3-TTS, Pocket-TTS, Kokoro)

    private func cleanUpLegacyEngine() async {
        guard let store, let root else { return }
        var freed: Int64 = 0, items = 0
        for id in LegacyVoiceMigration.artifactIDs {
            if let bytes = try? await store.remove(id), bytes > 0 { freed += bytes; items += 1 }
        }
        let fm = FileManager.default
        // IT-1225-VOICE17. Only the old 0.6B checkpoint is retired. Never match the whole Qwen family.
        let retiredPrefixes = ["kokoro", "moss", "qwen3-tts-0.6b-4bit-mlx", "pocket-tts"]
        let modelsDir = root.appendingPathComponent("models", isDirectory: true)
        let legacyDirs = ((try? fm.contentsOfDirectory(at: modelsDir, includingPropertiesForKeys: nil)) ?? []).filter {
            let name = $0.lastPathComponent.lowercased()
            return LegacyVoiceMigration.directoryNames.contains(name) || retiredPrefixes.contains { name.hasPrefix($0) }
        }
        for dir in legacyDirs {
            freed += Self.directorySize(dir)
            if (try? fm.removeItem(at: dir)) != nil { items += 1 }
        }
        let partial = root.appendingPathComponent("partial", isDirectory: true)
        for dir in ((try? fm.contentsOfDirectory(at: partial, includingPropertiesForKeys: nil)) ?? []) {
            let name = dir.lastPathComponent.lowercased()
            if retiredPrefixes.contains(where: { name.contains($0) }) {
                freed += Self.directorySize(dir)
                if (try? fm.removeItem(at: dir)) != nil { items += 1 }
            }
        }
        guard items > 0 else { return }
        lastCleanup = LegacyCleanupReport(bytes: freed, items: items)
        UserDefaults.standard.set(freed, forKey: Self.cleanupKey)
        RuntimeLogStore.shared.log(.info, category: "neural-tts", "已自动清理旧重型语音模型", detail: "items=\(items) freed=\(ByteCountFormatter.string(fromByteCount: freed, countStyle: .file))")
        log.info("removed retired voice engines: \(items, privacy: .public) items, \(freed, privacy: .public) bytes")
    }

    nonisolated private static func directorySize(_ url: URL) -> Int64 {
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in e {
            let v = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if v?.isRegularFile == true { total += Int64(v?.fileSize ?? 0) }
        }
        return total
    }

    // MARK: Install, pause, delete (per-engine, Mainland China mirror-first)

    private func sources(for a: ModelArtifact) async -> [ModelSource] {
        let policy = ModelSourcePolicy(preferMainlandChina: true, allowCandidates: true)
        let probes = await SourceProber.probe(SourcePlanner.order(a, policy: policy), artifact: a, session: .shared)
        return SourcePlanner.order(a, policy: policy, probes: probes)
    }

    func download(engineId: String = NeuralVoiceCenter.meloEngineId) {
        guard let store, let art = artifact(for: engineId), installTasks[engineId] == nil else { return }
        lastError = nil
        var meter = DownloadSpeedMeter()
        meter.reset()
        meters[engineId] = meter
        let partial = partialBytes(for: engineId)
        engineStates[engineId] = .downloading(DownloadProgress(fraction: Double(partial) / Double(max(art.totalBytes, 1)), bytesDone: partial, bytesTotal: art.totalBytes))
        installTasks[engineId] = Task { [weak self] in
            guard let self else { return }
            let sources = await self.sources(for: art)
            let names = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0.displayName) })
            let relay: @Sendable (DownloadState) -> Void = { [weak self] event in
                Task { @MainActor in self?.apply(event, to: art, names: names) }
            }
            do {
                try await store.install(art, sources: sources, onState: relay)
                self.engineStates[engineId] = .notInstalled
                await self.refresh()
                if engineId == self.selectedEngineId { self.warmUp() }
            } catch is CancellationError {
                self.engineStates[engineId] = .notInstalled
                self.enginePartialBytes[engineId] = await store.partialBytes(for: art)
            } catch ModelStoreError.insufficientStorage(let needed) {
                self.engineStates[engineId] = .failed("存储空间不足，还需要约 \(ByteCountFormatter.string(fromByteCount: needed, countStyle: .file))。")
            } catch {
                self.engineStates[engineId] = .failed("下载没有完成，已保留进度，可以稍后继续。")
                self.enginePartialBytes[engineId] = await store.partialBytes(for: art)
            }
            self.installTasks[engineId] = nil
        }
    }

    private func apply(_ event: DownloadState, to artifact: ModelArtifact, names: [String: String]) {
        switch event {
        case .downloading(_, let fraction, let source):
            let bytes = Int64(fraction * Double(artifact.totalBytes))
            var meter = meters[artifact.id] ?? DownloadSpeedMeter()
            meter.update(bytes: bytes, at: ProcessInfo.processInfo.systemUptime)
            meters[artifact.id] = meter
            engineStates[artifact.id] = .downloading(DownloadProgress(
                fraction: fraction,
                bytesDone: bytes,
                bytesTotal: artifact.totalBytes,
                bytesPerSecond: meter.bytesPerSecond,
                secondsRemaining: meter.secondsRemaining(done: bytes, total: artifact.totalBytes),
                source: names[source] ?? source
            ))
        case .verifying:
            engineStates[artifact.id] = .verifying
        default: break
        }
    }

    func cancelDownload(engineId: String = NeuralVoiceCenter.meloEngineId) {
        installTasks[engineId]?.cancel()
    }

    @discardableResult
    func deleteEngine(engineId: String = NeuralVoiceCenter.meloEngineId) -> Bool {
        guard let store, let art = artifact(for: engineId) else { return false }
        stopPreview()
        guard activeStreams == 0 else { lastError = "正在朗读，请稍后再卸载。"; return false }
        installTasks[engineId]?.cancel()
        if engineId == selectedEngineId { warming?.cancel(); measuring?.cancel() }
        let removedSpeaker = speakers.removeValue(forKey: engineId)
        engineStates[engineId] = .notInstalled
        engineDiskBytes[engineId] = 0
        Task { [weak self] in
            await removedSpeaker?.unload()
            _ = try? await store.remove(art.id)
            self?.enginePartialBytes[engineId] = 0
            if engineId == self?.selectedEngineId { self?.loadSeconds = nil }
            await self?.refresh()
        }
        return true
    }

    func importEngine(from folder: URL) async throws {
        guard let store, let artifact else { return }
        engineStates[artifact.id] = .verifying
        do { try await store.importPackage(artifact, from: folder) } catch { engineStates[artifact.id] = .failed("导入失败：\(error.localizedDescription)"); throw error }
        engineStates[artifact.id] = .notInstalled
        await refresh()
    }


    // MARK: Preview

    func playPreview(_ id: String) {
        let remote = cloudSelected && id == CallCatalog.currentSpeech
        guard remote || activeVoices.contains(where: { $0.id == id }) else { return }
        stopPreview()
        guard remote ? playbackReady : canSpeak else {
            preview = .failed(remote ? "请检查云端朗读权限和 API 设置。" : "请先下载该语音引擎，之后就能试听。")
            return
        }
        preview = .preparing(id)
        let output = previewOutput ?? NeuralSpeechOutput(center: self)
        previewOutput = output
        output.voiceOverride = remote ? nil : id
        output.begin(onLevel: { _ in }, onFirstAudio: { [weak self] in
            guard let self, self.preview == .preparing(id) else { return }
            self.preview = .playing(id)
        }, completed: { [weak self] ok in
            guard let self, self.preview == .preparing(id) || self.preview == .playing(id) else { return }
            self.preview = ok ? .idle : .failed("没能播放，请再试一次。")
        })
        let chunks = remote ? ["你好，我是你的语音助手。今天想聊点什么？"] :
            selectedEngineId == Self.expressiveId ? ["嗯，我在听。你继续说。"] :
            selectedEngineId == Self.vitsZhLLEngineId ? [VoicePreviewText.chinese] : VoicePreviewText.chunks
        output.enqueue(chunks)
        output.finishInput()
    }

    func stopPreview() {
        previewOutput?.stop()
        if preview != .idle { preview = .idle }
    }

    // MARK: Loading and speed

    func warmUp(forConversation: Bool = false) {
        guard canSpeak, let sp = speakers[selectedEngineId], warming == nil else { return }
        if selectedEngineId == Self.expressiveId && !forConversation && !liveResidency && activeStreams == 0 { return }
        releaseTask?.cancel()
        let voice = activeVoiceID
        warming = Task { [weak self] in
            try? await sp.load(voice: voice)
            if let sherpa = sp as? SherpaOnnxSpeaker { self?.loadSeconds = await sherpa.loadSeconds }
            self?.warming = nil
            if sp.engineId == Self.expressiveId { self?.releaseIfIdle() }
        }
    }

    func measureSpeedIfNeeded() {
        guard canSpeak, let sherpa = speakers[selectedEngineId] as? SherpaOnnxSpeaker,
              synthesis.count < 3, measuring == nil, activeStreams == 0, !liveResidency, preview == .idle,
              ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue else { return }
        let voice = activeVoiceID
        measuring = Task { [weak self] in
            defer { self?.measuring = nil }
            do {
                try await sherpa.load(voice: voice)
                try Task.checkCancellation()
                for try await _ in sherpa.stream("好的。", voice: voice, speed: 1, style: nil) {}
                try Task.checkCancellation()
                let start = ContinuousClock.now
                var samples = 0
                for try await pcm in sherpa.stream("你好，今天过得怎么样？我在这里，有什么需要尽管说。", voice: voice, speed: 1, style: nil) { samples += pcm.count }
                try Task.checkCancellation()
                let seconds = Self.seconds(ContinuousClock.now - start)
                let audio = Double(samples) / sherpa.sampleRate
                self?.noteSynthesis(seconds: seconds, audioSeconds: audio)
            } catch {}
        }
    }

    nonisolated private static func seconds(_ d: Duration) -> Double { Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18 }

    func noteSynthesis(seconds: Double, audioSeconds: Double) {
        guard audioSeconds > 0, synthesis.record(rtf: seconds / audioSeconds, audioSeconds: audioSeconds), let median = synthesis.median else { return }
        UserDefaults.standard.set(median, forKey: Self.timingKey(selectedEngineId))
    }

    func noteFirstAudio(ms: Double) {
        guard ms.isFinite, ms > 0 else { return }
        firstAudioMs = firstAudioMs.map { $0 * 0.7 + ms * 0.3 } ?? ms
    }

    // MARK: Routing and playback lead

    func route(voice override: String? = nil) -> NeuralRoute? {
        // IT-1225-CALL-MODELS (CloudAudio.swift). Keep a failed cloud choice explicit.
        if override == nil && cloudSelected { return audioModels?.speechRoute(speed: Float(speed)) }
        guard let sp = speakers[selectedEngineId], state(for: selectedEngineId) == .installed else { return nil }
        let available = activeVoices
        let chosen = override ?? activeVoiceID
        let voice = available.contains { $0.id == chosen } ? chosen : (available.first?.id ?? Self.defaultVoice)
        return NeuralRoute(synth: sp, voice: voice, speed: Float(speed))
    }

    func streamStarted() {
        releaseTask?.cancel()
        measuring?.cancel()
        activeStreams += 1
        synthesisCompleteForPlayback = false
    }
    func streamEnded() {
        activeStreams = max(0, activeStreams - 1)
        releaseIfIdle()
    }

    private func releaseIfIdle() {
        guard activeStreams == 0, !liveResidency, let speaker = speakers[Self.expressiveId] else { return }
        releaseTask?.cancel()
        releaseTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            guard let self, self.activeStreams == 0, !self.liveResidency else { return }
            await speaker.unload()
        }
    }

    func leadSeconds() -> Double { PlaybackLeadPolicy.lead(rtf: synthesis.median, extra: extraLead) }
    func noteUnderrun() { extraLead = min(PlaybackLeadPolicy.maximumExtra, extraLead + 0.25) }
    func noteCleanAnswer() { extraLead = max(0, extraLead - 0.05) }
}
