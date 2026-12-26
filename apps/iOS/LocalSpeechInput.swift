import AVFoundation
import UIKit
import Speech
import Foundation
import OSLog
import AssistantCore
import NeuralSpeech
import CryptoKit


/// Everything that touches audio hardware runs here, in order, off the main thread.
private enum AudioHardware {
    static let queue = DispatchQueue(label: "com.italk.assistant.capture-session", qos: .userInteractive)
    static func perform<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            queue.async {
                do { continuation.resume(returning: try work()) } catch { continuation.resume(throwing: error) }
            }
        }
    }
}

/// The model is public; only its verified weights are downloaded. A person's
/// enrollment samples and reference embedding live in memory for this call.
enum VideoSpeakerModel {
    static let url = URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/3dspeaker_speech_campplus_sv_zh-cn_16k-common.onnx")!
    static let bytes = 28_281_139
    static let sha256 = "e6af4d4c444f3dab01d991bb9b7d5af98eb979e329f6c8880a19d5553561ed25"
    static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("iTalk/SpeakerVerification/campplus.onnx")
    }
    static var downloaded: Bool {
        (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.intValue == bytes
    }
    static func validate(_ url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count == bytes, SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == sha256 else {
            throw AppFailure.message("声纹模型文件校验失败，请重新下载。")
        }
    }
    static func install() async throws {
        let (temp, response) = try await URLSession.shared.download(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw AppFailure.message("声纹模型下载失败。") }
        defer { try? FileManager.default.removeItem(at: temp) }
        try Task.checkCancellation()
        try validate(temp)
        var directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try? directory.setResourceValues(values)
        try Data(contentsOf: temp).write(to: file, options: [.atomic, .completeFileProtection])
    }
}

struct VideoSpeakerProfile: Sendable {
    let verifier: LocalSpeakerVerifier
    let references: [[Float]]
    func matches(_ samples: [Float]) -> Bool {
        guard let embedding = verifier.embedding(samples) else { return false }
        let scores = references.map { LocalSpeakerVerifier.similarity($0, embedding) }.sorted()
        // Conservative initial threshold; this is not biometric authentication.
        return scores.count >= 2 && scores[scores.count - 2] >= 0.65
    }
}

private final class SpeakerEnrollmentBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    func append(_ buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.floatChannelData?[0] else { return }
        lock.withLock {
            let count = min(Int(buffer.frameLength), max(0, 96_000 - samples.count))
            if count > 0 { samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: count)) }
        }
    }
    func take() -> [Float] { lock.withLock { let result = samples; samples.removeAll(); return result } }
}

/// Strict optional mode: hold a small bounded PCM window, verify the speaker
/// off the audio thread, and feed accepted audio (or equivalent silence) to ASR.
/// No unverified transcript can trigger a tool or interrupt playback. Overlapping
/// voices inside one window are not separated by a speaker embedding model.
private final class SpeakerAudioGate: @unchecked Sendable {
    static let frames = 19_200 // 1.2 seconds at 16 kHz
    private let queue = DispatchQueue(label: "italk.video.speaker-verify", qos: .userInitiated)
    private let lock = NSLock()
    private let profile: VideoSpeakerProfile
    private var pending: [Float] = []
    private var outstanding = 0
    private var lastDiagnostic = -Double.infinity
    private var lastAccepted: Bool?
    private var stopped = false
    init(profile: VideoSpeakerProfile) { self.profile = profile }
    func stop() { lock.withLock { stopped = true; pending.removeAll() } }
    func accept(_ buffer: AVAudioPCMBuffer, deliver: @escaping @Sendable ([Float], Bool, Double) -> Void) {
        guard let channel = buffer.floatChannelData?[0] else { return }
        let window: [Float]? = lock.withLock {
            guard !stopped else { return nil }
            pending.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
            guard pending.count >= Self.frames else { return nil }
            let window = Array(pending.prefix(Self.frames))
            pending.removeFirst(Self.frames)
            // Never allow slow CPU inference to build an unbounded audio queue.
            guard outstanding < 2 else { return nil }
            outstanding += 1
            return window
        }
        guard let window else { return }
        let submitted = ProcessInfo.processInfo.systemUptime
        queue.async { [self] in
            let started = ProcessInfo.processInfo.systemUptime
            defer { lock.withLock { outstanding -= 1 } }
            guard !lock.withLock({ stopped }) else { return }
            let db = 20 * log10(max(Double(sqrt(window.reduce(Float(0)) { $0 + $1 * $1 } / Float(window.count))), 0.00001))
            let accepted = db > -48 && profile.matches(window)
            let ended = ProcessInfo.processInfo.systemUptime
            guard !lock.withLock({ stopped }) else { return }
            let diagnostic = lock.withLock { () -> Bool in
                guard ended - lastDiagnostic >= 2 || lastAccepted != accepted else { return false }
                lastDiagnostic = ended; lastAccepted = accepted; return true
            }
            if diagnostic {
                let queueMS = Int((started - submitted) * 1000)
                let cpuMS = Int((ended - started) * 1000)
                Task { @MainActor in
                    RuntimeLogStore.shared.log(.info, category: "live-voice", "speaker_window_timing", detail: "windowMs=1200 queueMs=\(queueMS) cpuMs=\(cpuMS) accepted=\(accepted) db=\(Int(db))")
                }
            }
            deliver(accepted ? window : Array(repeating: 0, count: window.count), accepted, min(1, max(0, (db + 55) / 45)))
        }
    }
}

/// Microphone → 16 kHz mono float buffers, kept in a pre-roll ring until a consumer attaches.
final class MicCapture: @unchecked Sendable {
    struct Started: Sendable { var echoCancelled: Bool; var inputRate: Double; var route: String? }
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private let engine = AVAudioEngine()
    /// Up to 90 s of 16 kHz audio waiting for a recognizer (see PreRollBuffer for the no-loss guarantee).
    private let preRoll = PreRollBuffer<AVAudioPCMBuffer>(maxFrames: 16_000 * 90) { Int($0.frameLength) }
    private var converter: AVAudioConverter?
    private var vad = EnergyVAD()
    private var reportedFirst = false
    private var lastAudioDiagnostic = -Double.infinity
    private var lastDiagnosticVoice = false
    private var lastDiagnosticTransition = -Double.infinity
    private var tapped = false
    private var stopped = false
    private let activity: @Sendable (Double, Bool, Double) -> Void
    private let firstBuffer: @Sendable (Int) -> Void
    private let speakerGate: SpeakerAudioGate?
    private let diagnostics: Bool
    private let verifiedActivity: @Sendable (Double, Double) -> Void

    init(activity: @escaping @Sendable (Double, Bool, Double) -> Void, firstBuffer: @escaping @Sendable (Int) -> Void,
         speakerProfile: VideoSpeakerProfile? = nil, diagnostics: Bool = false, verifiedActivity: @escaping @Sendable (Double, Double) -> Void = { _, _ in }) {
        self.activity = activity; self.firstBuffer = firstBuffer; self.diagnostics = diagnostics
        self.speakerGate = speakerProfile.map { SpeakerAudioGate(profile: $0) }
        self.verifiedActivity = verifiedActivity
    }

    /// Configures the session, installs the tap and starts the engine. Returns as soon as audio is flowing.
    func start(duplex: Bool, preferEchoCancellation: Bool = true) async throws -> Started {
        try await AudioHardware.perform { [self] in
            let audio = AVAudioSession.sharedInstance()
            if duplex {
                // Mode must be .default for system echo cancellation. A2DP keeps AirPods output in high quality (the built-in
                // mic records); defaultToSpeaker avoids the quiet receiver.
                try audio.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
                if #available(iOS 18.2, *), audio.isEchoCancelledInputAvailable { try? audio.setPrefersEchoCancelledInput(preferEchoCancellation) }
            } else if audio.category != .record || audio.mode != .measurement {
                try audio.setCategory(.record, mode: .measurement, options: [])
            }
            try audio.setActive(true)
            let source = engine.inputNode.outputFormat(forBus: 0)
            guard source.sampleRate > 0, source.channelCount > 0, let converter = AVAudioConverter(from: source, to: Self.format) else {
                throw AppFailure.message("当前音频输入不可用，请检查耳机和麦克风。")
            }
            self.converter = converter
            engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: source) { [self] buffer, _ in ingest(buffer) }
            tapped = true
            engine.prepare()
            do { try engine.start() }
            catch {
                engine.inputNode.removeTap(onBus: 0)
                tapped = false
                throw error
            }
            var aec = false
            if #available(iOS 18.2, *) { aec = duplex && audio.isEchoCancelledInputEnabled }
            return Started(echoCancelled: aec, inputRate: source.sampleRate, route: audio.currentRoute.inputs.first?.portType.rawValue)
        }
    }

    /// Runs on the audio thread.
    private func ingest(_ buffer: AVAudioPCMBuffer) {
        if !reportedFirst { reportedFirst = true; firstBuffer(Int(buffer.frameLength)) }
        if let data = buffer.floatChannelData?[0], buffer.frameLength > 0 {
            var sum: Float = 0
            for i in 0..<Int(buffer.frameLength) { sum += data[i] * data[i] }
            let db = 20 * log10(max(Double(sqrt(sum / Float(buffer.frameLength))), 0.00001))
            let voiced = vad.process(levelDB: db)
            let now = ProcessInfo.processInfo.systemUptime
            if diagnostics, now - lastAudioDiagnostic >= 1 || (voiced != lastDiagnosticVoice && now - lastDiagnosticTransition >= 0.25) {
                lastAudioDiagnostic = now
                if voiced != lastDiagnosticVoice { lastDiagnosticTransition = now; lastDiagnosticVoice = voiced }
                let floor = vad.noiseFloorDB
                let gated = speakerGate != nil
                let frames = Int(buffer.frameLength)
                Task { @MainActor in
                    RuntimeLogStore.shared.log(.info, category: "voice-input", "mic_vad", detail: "at=\(Int(now * 1000)) db=\(Int(db)) floorDB=\(Int(floor)) voiced=\(voiced) identityGate=\(gated) frames=\(frames)")
                }
            }
            activity(min(1, max(0, (db + 55) / 45)), voiced && speakerGate == nil,
                     Double(buffer.frameLength) / buffer.format.sampleRate)
        }
        guard let converter else { return }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * Self.format.sampleRate / buffer.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: capacity) else { return }
        var supplied = false, error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true; status.pointee = .haveData; return buffer
        }
        guard error == nil, out.frameLength > 0 else { return }
        if let speakerGate {
            speakerGate.accept(out) { [weak self] samples, accepted, level in
                guard let self, let gated = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: AVAudioFrameCount(samples.count)),
                      let target = gated.floatChannelData?[0] else { return }
                gated.frameLength = AVAudioFrameCount(samples.count)
                samples.withUnsafeBufferPointer { ptr in if let base = ptr.baseAddress { target.update(from: base, count: samples.count) } }
                if accepted { self.verifiedActivity(level, Double(samples.count) / 16_000) }
                self.preRoll.push(gated)
            }
        } else { preRoll.push(out) }
    }

    /// Hands every buffered buffer to `consumer` in order, then every later one as it arrives (atomically: nothing is lost
    /// between the backlog and live audio).
    func attach(_ consumer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) { preRoll.attach(consumer) }

    /// Seconds of audio waiting for a consumer.
    var backlogSeconds: Double { Double(preRoll.pendingFrames) / 16_000 }
    var lostBeginning: Bool { preRoll.droppedFrames > 0 }

    func stop(deactivate: Bool = false) {
        speakerGate?.stop()
        AudioHardware.queue.async { [self] in
            guard !stopped else { return }
            stopped = true
            engine.stop()
            if tapped { engine.inputNode.removeTap(onBus: 0); tapped = false }
            if deactivate { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        }
    }

    /// Debug: the exact tap block the engine uses, for the isolation check.
    func makeTapBlock() -> AVAudioNodeTapBlock { { @Sendable [self] buffer, _ in ingest(buffer) } }
    func prepareForTesting(source: AVAudioFormat) { converter = AVAudioConverter(from: source, to: Self.format) }
}

/// A prepared speech recognizer: transcriber + detector + analyzer loaded for one capture. Single use.
@MainActor private final class RecognizerKit {
    let modules: [any SpeechModule]
    let detector: SpeechDetector
    let analyzer: SpeechAnalyzer
    let target: AVAudioFormat
    let readResults: (@escaping @MainActor (String, Bool, Double, Double) -> Void, @escaping @MainActor (Error) -> Void) -> Task<Void, Never>
    let createdAt = Date.now
    let terms: [String]

    init(terms: [String], modules: [any SpeechModule], detector: SpeechDetector, analyzer: SpeechAnalyzer, target: AVAudioFormat,
         readResults: @escaping (@escaping @MainActor (String, Bool, Double, Double) -> Void, @escaping @MainActor (Error) -> Void) -> Task<Void, Never>) {
        self.terms = terms
        self.modules = modules; self.detector = detector; self.analyzer = analyzer; self.target = target; self.readResults = readResults
    }

    /// Creates the transcriber for Mandarin, installs language assets if needed (reporting it), and loads the analyzer.
    // IT-1224-VOICE (SpeechCorrection.swift). Dictation can wait for acoustic alternatives.
    // Continuous speech must keep raw segment lengths for echo rejection and barge-in.
    static func prepare(duplex: Bool = false, onDownloading: @MainActor (Bool) -> Void) async throws -> RecognizerKit {
        let terms = SpeechCorrection.enabled ? SpeechCorrection.vocabulary : []
        let alternatives = !duplex && !terms.isEmpty
        let segment: (AttributedString, [AttributedString], Bool) -> String = { primary, others, final in
            let text = String(primary.characters)
            guard final, alternatives else { return text }
            return SpeechCorrection.dictationSegment(text, alternatives: others.prefix(4).map { String($0.characters) }, terms: terms)
        }
        let locale = Locale(identifier: "zh-CN")
        let module: any SpeechModule
        let reader: (@escaping @MainActor (String, Bool, Double, Double) -> Void, @escaping @MainActor (Error) -> Void) -> Task<Void, Never>
        if SpeechTranscriber.isAvailable, let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
            var preset = SpeechTranscriber.Preset.progressiveTranscription
            if !duplex { preset.reportingOptions.remove(.fastResults) }
            if alternatives { preset.reportingOptions.insert(.alternativeTranscriptions) }
            let transcriber = SpeechTranscriber(locale: supported, preset: preset)
            module = transcriber
            reader = { callback, onError in Task { @MainActor in
                var committed = ""
                do { for try await result in transcriber.results {
                    let text = segment(result.text, result.alternatives, result.isFinal)
                    if result.isFinal { committed += text }
                    callback(result.isFinal ? committed : committed + text, result.isFinal, result.range.start.seconds, result.range.duration.seconds)
                } } catch { if !Task.isCancelled { onError(error) } }
            } }
        } else if let supported = await DictationTranscriber.supportedLocale(equivalentTo: locale) {
            var preset = duplex ? DictationTranscriber.Preset.progressiveShortDictation : .progressiveLongDictation
            if !duplex { preset.transcriptionOptions.insert(.punctuation) }
            if alternatives { preset.reportingOptions.insert(.alternativeTranscriptions) }
            let transcriber = DictationTranscriber(locale: supported, preset: preset)
            module = transcriber
            reader = { callback, onError in Task { @MainActor in
                var committed = ""
                do { for try await result in transcriber.results {
                    let text = segment(result.text, result.alternatives, result.isFinal)
                    if result.isFinal { committed += text }
                    callback(result.isFinal ? committed : committed + text, result.isFinal, result.range.start.seconds, result.range.duration.seconds)
                } } catch { if !Task.isCancelled { onError(error) } }
            } }
        } else { throw AppFailure.message("此设备的本地普通话识别暂不可用，可使用文字输入。") }
        // iOS 26 on-device voice activity detector (no download). Runs in the same analyzer as the transcriber.
        let detector = SpeechDetector(detectionOptions: .init(sensitivityLevel: .medium), reportResults: true)
        let modules: [any SpeechModule] = [module, detector]
        if let installation = try await AssetInventory.assetInstallationRequest(supporting: modules) {
            onDownloading(true)
            try await installation.downloadAndInstall()
            onDownloading(false)
        }
        guard let target = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules) else {
            throw AppFailure.message("当前音频输入不可用，请检查耳机和麦克风。")
        }
        let analyzer = SpeechAnalyzer(modules: modules, options: .init(priority: .userInitiated, modelRetention: .whileInUse))
        if !terms.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings = [.general: terms]
            try? await analyzer.setContext(context)
        }
        try await analyzer.prepareToAnalyze(in: target)
        return RecognizerKit(terms: terms, modules: modules, detector: detector, analyzer: analyzer, target: target, readResults: reader)
    }
}

/// Converts the capture format (16 kHz mono float) to what the analyzer wants; a no-op when they already match.
private final class AnalyzerFeed: @unchecked Sendable {
    private let converter: AVAudioConverter?
    private let target: AVAudioFormat
    private let continuation: AsyncStream<AnalyzerInput>.Continuation
    init(target: AVAudioFormat, continuation: AsyncStream<AnalyzerInput>.Continuation) {
        self.target = target; self.continuation = continuation
        converter = target == MicCapture.format ? nil : AVAudioConverter(from: MicCapture.format, to: target)
    }
    func yield(_ buffer: AVAudioPCMBuffer) {
        guard let converter else { continuation.yield(AnalyzerInput(buffer: buffer)); return }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * target.sampleRate / MicCapture.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
        var supplied = false, error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true; status.pointee = .haveData; return buffer
        }
        if error == nil, out.frameLength > 0 { continuation.yield(AnalyzerInput(buffer: out)) }
    }
}

@MainActor final class SpeechInput {
    private var capture: MicCapture?
    var speakerProfile: VideoSpeakerProfile?
    var onVerifiedSpeech: (@MainActor (Double, Double) -> Void)?
    private var kit: RecognizerKit?
    private var warmKit: RecognizerKit?
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var recognizerTask: Task<Void, Never>?
    private var resultsTask: Task<Void, Never>?
    private var analysisTask: Task<Void, Never>?
    private var detectorTask: Task<Void, Never>?
    private var liveFinalizeTask: Task<Void, Never>?
    private(set) var lastResultFinal = false
    private(set) var lastResultRangeEnd = 0.0
    private var deactivation: Task<Void, Never>?
    private var warmTask: Task<Void, Never>?
    private var sessionHeld = false
    private var run = UUID()
    private var lastDelayedDiagnostic = -Double.infinity
    private let log = Logger(subsystem: "com.italk.assistant", category: "audio")
    /// The running capture is echo-cancelled (assistant speech removed from the microphone signal), so it may keep
    /// listening while the assistant talks on the speaker.
    private(set) var echoCancelled = false
    private(set) var duplex = false
    private(set) var activityFrameDuration: Double = 0
    /// The recognizer is consuming audio (the backlog has been handed over).
    private(set) var recognizerReady = false

    func warmDictationAssets() {
        guard warmTask == nil, warmKit == nil || Date.now.timeIntervalSince(warmKit!.createdAt) > 90 else { return }
        warmTask = Task { [weak self] in
            defer { self?.warmTask = nil }
            guard let kit = try? await RecognizerKit.prepare(onDownloading: { _ in }) else { return }
            self?.warmKit = kit
            // An unused prepared recognizer holds speech models in memory: let it go after it has expired.
            try? await Task.sleep(for: .seconds(95))
            if let self, self.warmKit === kit { self.warmKit = nil; await kit.analyzer.cancelAndFinishNow() }
        }
    }

    /// `duplex`: one continuous capture for a whole voice session that keeps running while the assistant speaks
    /// (`.playAndRecord` + system echo cancellation). Otherwise a one-shot `.record` capture (dictation).
    ///
    /// Returns as soon as the microphone is delivering audio. Recognition attaches afterwards (it receives everything captured
    /// since the call), so slow language assets or analyzer loading delay text, never words. Failures after that point arrive
    /// through `onError`.
    func start(duplex: Bool = false, preferEchoCancellation: Bool = true, onText: @escaping @MainActor (String) -> Void, onActivity: @escaping @MainActor () -> Void,
               onError: @escaping @MainActor (Error) -> Void, onLevel: @escaping @MainActor (Double) -> Void = { _ in },
               onStage: @escaping @MainActor (CaptureStage) -> Void = { _ in }) async throws {
        teardownRecognizer()
        capture?.stop(); capture = nil
        let id = UUID(); run = id
        deactivation?.cancel(); deactivation = nil
        onStage(.requested)
        switch AVAudioApplication.shared.recordPermission {
        case .granted: break
        case .denied: throw AppFailure.message("请在系统设置中允许麦克风访问。")
        default: guard await AVAudioApplication.requestRecordPermission() else { throw AppFailure.message("请在系统设置中允许麦克风访问。") }
        }
        guard run == id else { throw CancellationError() }

        // 1. The microphone first. From here on every sample is kept.
        let identity = duplex ? speakerProfile : nil
        let verified = onVerifiedSpeech
        let capture = MicCapture(activity: { [weak self] level, voiced, duration in
            let capturedAt = ProcessInfo.processInfo.systemUptime
            Task { @MainActor in
                guard self?.run == id else { return }
                onLevel(level)
                // Discard callbacks that waited behind UI or inference work.
                // They describe old audio, not speech occurring now.
                let delay = ProcessInfo.processInfo.systemUptime - capturedAt
                if voiced && delay < 0.20 {
                    self?.activityFrameDuration = duration
                    onActivity()
                }
                else if voiced && delay >= 0.20, let self, capturedAt - self.lastDelayedDiagnostic >= 1 {
                    self.lastDelayedDiagnostic = capturedAt
                    RuntimeLogStore.shared.log(.warn, category: "voice-input", "mic_callback_delayed", detail: "delayMs=\(Int(delay * 1000))")
                }
            }
        }, firstBuffer: { frames in Task { @MainActor in
            guard self.run == id else { return }
            onStage(.firstBuffer(frames: frames))
        } }, speakerProfile: identity, diagnostics: duplex, verifiedActivity: { [weak self] level, seconds in
            let at = ProcessInfo.processInfo.systemUptime
            Task { @MainActor in
                guard self?.run == id, ProcessInfo.processInfo.systemUptime - at < 0.25 else { return }
                verified?(level, seconds)
            }
        })
        self.capture = capture
        sessionHeld = true
        let started: MicCapture.Started
        // IT-1222: transient !int on a rapid hang-up/reopen. Do not steal
        // another session, install a second tap or resurrect a cancelled run.
        do {
            do { started = try await capture.start(duplex: duplex, preferEchoCancellation: preferEchoCancellation) }
            catch let error as NSError where error.domain == NSOSStatusErrorDomain && error.code == 560557684 {
                try await Task.sleep(for: .milliseconds(300))
                guard run == id, UIApplication.shared.applicationState == .active,
                      !AVAudioSession.sharedInstance().isOtherAudioPlaying else { throw error }
                started = try await capture.start(duplex: duplex, preferEchoCancellation: preferEchoCancellation)
            }
        }
        catch { if run == id { capture.stop(); self.capture = nil; sessionHeld = false; scheduleDeactivation() }; throw error }
        guard run == id else { capture.stop(); throw CancellationError() }
        self.duplex = duplex; echoCancelled = started.echoCancelled
        log.info("capture duplex=\(duplex, privacy: .public) aec=\(started.echoCancelled, privacy: .public) rate=\(started.inputRate, privacy: .public) route=\(started.route ?? "-", privacy: .public)")
        RuntimeLogStore.shared.log(.info, category: "voice-input", "capture_started", detail: "run=\(id.uuidString.prefix(8)) duplex=\(duplex) aec=\(started.echoCancelled) rate=\(Int(started.inputRate)) identity=\(identity != nil) route=\(started.route ?? "-")")
        onStage(.micRunning)

        // 2. The recognizer prepares while audio is already being kept, then receives the backlog and live audio.
        recognizerReady = false
        recognizerTask = Task { @MainActor [weak self] in
            await self?.attachRecognizer(id: id, capture: capture, onText: onText, onActivity: onActivity, onError: onError, onStage: onStage)
        }
    }

    private func attachRecognizer(id: UUID, capture: MicCapture, onText: @escaping @MainActor (String) -> Void,
                                  onActivity: @escaping @MainActor () -> Void, onError: @escaping @MainActor (Error) -> Void,
                                  onStage: @escaping @MainActor (CaptureStage) -> Void) async {
        do {
            let kit: RecognizerKit
            if !duplex, let warm = warmKit, Date.now.timeIntervalSince(warm.createdAt) < 90,
               warm.terms == (SpeechCorrection.enabled ? SpeechCorrection.vocabulary : []) {
                kit = warm; warmKit = nil
            }
            else {
                onStage(.recognizerPreparing(downloading: false))
                kit = try await RecognizerKit.prepare(duplex: duplex, onDownloading: { onStage(.recognizerPreparing(downloading: $0)) })
            }
            try Task.checkCancellation()
            guard run == id else { return }
            self.kit = kit
            let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .unbounded)
            self.continuation = continuation
            var sawText = false
            var lastTextCount = 0
            resultsTask = kit.readResults({ [weak self] text, final, start, duration in
                guard let self, self.run == id else { return }
                self.lastResultFinal = final
                self.lastResultRangeEnd = start + duration
                if !sawText && !text.isEmpty { sawText = true; onStage(.firstText) }
                if self.duplex {
                    let count = MandarinCompletion.words(text).count
                    RuntimeLogStore.shared.log(.info, category: "voice-input", "asr_result", detail: "run=\(id.uuidString.prefix(8)) chars=\(count) delta=\(count - lastTextCount) final=\(final) audioStart=\(start) audioDuration=\(duration)")
                    lastTextCount = count
                }
                onText(text)
            }, { [weak self] error in
                if self?.run == id {
                    let e = error as NSError
                    RuntimeLogStore.shared.log(.error, category: "voice-input", "asr_error", detail: "domain=\(e.domain) code=\(e.code)")
                    onError(error)
                }
            })
            let detector = kit.detector
            detectorTask = Task { @MainActor in
                // Drain the analyzer's asynchronous VAD results, but never
                // refresh the live silence clock with backlogged audio. Actual
                // microphone activity and new transcript words drive endpointing.
                var previous: Bool?
                var lastLog = -Double.infinity
                do {
                    for try await result in detector.results {
                        if Task.isCancelled { break }
                        let now = ProcessInfo.processInfo.systemUptime
                        if previous != result.speechDetected || now - lastLog >= 2 {
                            RuntimeLogStore.shared.log(.info, category: "voice-input", "system_speech_detector", detail: "run=\(id.uuidString.prefix(8)) speech=\(result.speechDetected) rangeStart=\(result.range.start.seconds) duration=\(result.range.duration.seconds)")
                            previous = result.speechDetected; lastLog = now
                        }
                    }
                } catch { if !Task.isCancelled { RuntimeLogStore.shared.log(.warn, category: "voice-input", "system_detector_error", detail: "code=\((error as NSError).code)") } }
            }
            let analyzer = kit.analyzer
            analysisTask = Task {
                do {
                    try await analyzer.start(inputSequence: stream)
                    if !Task.isCancelled { RuntimeLogStore.shared.log(.info, category: "voice-input", "analyzer_input_attached", detail: "run=\(id.uuidString.prefix(8))") }
                } catch {
                    if !Task.isCancelled {
                        let e = error as NSError
                        RuntimeLogStore.shared.log(.error, category: "voice-input", "analyzer_error", detail: "domain=\(e.domain) code=\(e.code)")
                        onError(error)
                    }
                }
            }
            let feed = AnalyzerFeed(target: kit.target, continuation: continuation)
            let backlog = capture.backlogSeconds
            capture.attach { feed.yield($0) }
            recognizerReady = true
            log.info("recognizer attached backlog=\(backlog, privacy: .public)s")
            onStage(.recognizerReady)
        } catch {
            if run == id, !(error is CancellationError) { onError(error) }
        }
    }

    func enrollVideoSpeaker(onRecording: @MainActor () -> Void) async throws -> VideoSpeakerProfile {
        try VideoSpeakerModel.validate(VideoSpeakerModel.file)
        let verifier = try await Task.detached(priority: .userInitiated) {
            try LocalSpeakerVerifier(modelURL: VideoSpeakerModel.file)
        }.value
        try Task.checkCancellation()
        await cancel()
        let id = UUID(); run = id
        deactivation?.cancel(); deactivation = nil
        switch AVAudioApplication.shared.recordPermission {
        case .granted: break
        case .denied: throw AppFailure.message("请允许麦克风访问。")
        default: guard await AVAudioApplication.requestRecordPermission() else { throw AppFailure.message("请允许麦克风访问。") }
        }
        try Task.checkCancellation()
        guard run == id else { throw CancellationError() }
        let buffer = SpeakerEnrollmentBuffer()
        let mic = MicCapture(activity: { _, _, _ in }, firstBuffer: { _ in })
        capture = mic; sessionHeld = true
        do {
            _ = try await mic.start(duplex: false)
            try Task.checkCancellation()
            guard run == id else { throw CancellationError() }
            mic.attach { buffer.append($0) }
            onRecording()
            try await Task.sleep(for: .seconds(6))
            guard run == id else { throw CancellationError() }
            await cancel()
            let pcm = buffer.take()
            let references = await Task.detached(priority: .userInitiated) { () -> [[Float]] in
                var result: [[Float]] = []
                for start in stride(from: 0, to: pcm.count, by: 32_000) {
                    let end = min(start + 32_000, pcm.count)
                    guard end - start >= 25_600 else { continue }
                    let chunk = Array(pcm[start..<end])
                    let rms = sqrt(chunk.reduce(Float(0)) { $0 + $1 * $1 } / Float(chunk.count))
                    guard rms > 0.008, let embedding = verifier.embedding(chunk) else { continue }
                    result.append(embedding)
                }
                return result
            }.value
            try Task.checkCancellation()
            guard references.count >= 2,
                  references.indices.allSatisfy({ i in references.indices.allSatisfy { j in
                      i == j || LocalSpeakerVerifier.similarity(references[i], references[j]) >= 0.65
                  } }) else { throw AppFailure.message("录入的人声不足或不一致，请在安静环境连续说话后重试。") }
            return VideoSpeakerProfile(verifier: verifier, references: references)
        } catch {
            mic.stop()
            if run == id { await cancel() }
            throw error
        }
    }

    /// Flush only audio already consumed by the running analyzer. Do not
    /// finish its stream, reopen the mic, or start a competing recognizer.
    func requestLiveFinalization(reason: String) {
        guard duplex, recognizerReady, liveFinalizeTask == nil, let analyzer = kit?.analyzer else { return }
        let id = run
        liveFinalizeTask = Task { [weak self] in
            let start = ProcessInfo.processInfo.systemUptime
            RuntimeLogStore.shared.log(.info, category: "voice-input", "asr_flush_requested", detail: "reason=\(reason)")
            defer { if self?.run == id { self?.liveFinalizeTask = nil } }
            do {
                try await analyzer.finalize(through: nil)
                guard self?.run == id, !Task.isCancelled else { return }
                RuntimeLogStore.shared.log(.info, category: "voice-input", "asr_flush_completed", detail: "wallMs=\(Int((ProcessInfo.processInfo.systemUptime - start) * 1000))")
            } catch {
                if self?.run == id, !Task.isCancelled {
                    RuntimeLogStore.shared.log(.warn, category: "voice-input", "asr_flush_failed", detail: "domain=\((error as NSError).domain) code=\((error as NSError).code)")
                }
            }
        }
    }

    private func teardownRecognizer() {
        liveFinalizeTask?.cancel(); liveFinalizeTask = nil
        lastResultFinal = false; lastResultRangeEnd = 0
        recognizerTask?.cancel(); recognizerTask = nil
        resultsTask?.cancel(); resultsTask = nil
        analysisTask?.cancel(); analysisTask = nil
        detectorTask?.cancel(); detectorTask = nil
        continuation?.finish(); continuation = nil
        recognizerReady = false
    }

    /// Stops listening and returns the final text through the callbacks already installed. Everything captured is recognized
    /// before this returns (the caller bounds the wait).
    @discardableResult func finish() async throws -> Bool {
        let id = run
        capture?.stop()
        // Wait for the last tap on the hardware queue before closing the analyzer stream.
        try await AudioHardware.perform {}
        guard run == id, !Task.isCancelled else { throw CancellationError() }
        await recognizerTask?.value                    // waits until the backlog has been handed to the analyzer
        guard run == id else { throw CancellationError() }
        let pendingResults = resultsTask
        continuation?.finish(); continuation = nil
        try await kit?.analyzer.finalizeAndFinishThroughEndOfInput()
        await pendingResults?.value
        guard run == id else { throw CancellationError() }
        let complete = lastResultFinal && capture?.lostBeginning == false
        kit = nil; capture = nil; teardownRecognizer(); echoCancelled = false; duplex = false
        sessionHeld = false
        scheduleDeactivation()
        return complete
    }

    func cancel() async {
        run = UUID()
        capture?.stop(); capture = nil
        let previous = kit?.analyzer; kit = nil
        teardownRecognizer()
        echoCancelled = false; duplex = false
        sessionHeld = false
        scheduleDeactivation()
        await previous?.cancelAndFinishNow()
    }

    /// Await the same hardware queue used by capture teardown before handing media to another app.
    func releaseForExternalMedia() async {
        await cancel()
        deactivation?.cancel(); deactivation = nil
        _ = try? await AudioHardware.perform {
            try AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        }
    }

    /// Releases the audio session shortly after capture ends, unless capture restarts first (consecutive captures keep the
    /// session) or another component has taken it over (playback must never be cut off by this).
    private func scheduleDeactivation() {
        deactivation?.cancel()
        deactivation = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled, let self, !self.sessionHeld else { return }
            _ = try? await AudioHardware.perform {
                let audio = AVAudioSession.sharedInstance()
                guard audio.category == .record else { return }          // playback or a voice session owns it now
                try audio.setActive(false, options: [.notifyOthersOnDeactivation])
            }
        }
    }

}
