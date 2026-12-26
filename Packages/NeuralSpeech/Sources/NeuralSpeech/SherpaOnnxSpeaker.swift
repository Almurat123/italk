import Foundation
import os
import SherpaOnnx

/// Lightweight on-device streaming TTS engine backed by `sherpa-onnx` VITS models
/// (e.g. `vits-melo-tts-zh-en` bilingual, `vits-zh-ll` multi-speaker Chinese).
/// CPU inference with native speed control and sentence-level C-callback streaming.
/// Cancellation is cooperative at callback boundaries, not during the first inference.
public actor SherpaOnnxSpeaker: NeuralSynthesizer {
    public nonisolated let engineId: String
    public nonisolated let sampleRate: Double
    public nonisolated let supportsNativeSpeed: Bool = true

    private let directory: URL
    private let numThreads: Int
    private let voiceMap: [String: Int]
    private var tts: SherpaOnnxOfflineTtsWrapper?
    private var actualSampleRate: Double?
    public private(set) var loadSeconds: Double?
    public struct SynthesisProfile: Codable, Sendable {
        public let threads: Int
        public let requestToInferenceMs: Double
        public let firstCallbackMs: Double?
        public let firstYieldMs: Double?
        public let inferenceMs: Double
        public let callbacks: Int
        public let samples: Int
        public let sourceRate: Double
        public let targetRate: Double
    }
    public private(set) var lastProfile: SynthesisProfile?

    /// For the explicit device probe only. The caller must unload each candidate
    /// before loading the next one; production defaults remain unchanged.
    public func benchmarkCandidate(threads: Int) -> SherpaOnnxSpeaker {
        SherpaOnnxSpeaker(engineId: engineId, modelDirectory: directory,
                         sampleRate: sampleRate, numThreads: threads, voiceMap: voiceMap)
    }

    public init(
        engineId: String,
        modelDirectory: URL,
        sampleRate: Double = 44_100,
        numThreads: Int = 2,
        voiceMap: [String: Int] = [:]
    ) {
        self.engineId = engineId
        self.directory = modelDirectory
        self.sampleRate = sampleRate
        self.numThreads = max(1, numThreads)
        self.voiceMap = voiceMap
    }

    public func load(voice: String) async throws {
        try Task.checkCancellation()
        if tts != nil { return }
        let start = ContinuousClock.now
        let fm = FileManager.default
        let modelPath = directory.appendingPathComponent("model.onnx").path
        let lexiconPath = directory.appendingPathComponent("lexicon.txt").path
        let tokensPath = directory.appendingPathComponent("tokens.txt").path
        let dictURL = directory.appendingPathComponent("dict", isDirectory: true)
        let dictPath = fm.fileExists(atPath: dictURL.path) ? dictURL.path : ""

        let candidateFsts = ["phone.fst", "date.fst", "number.fst", "new_heteronym.fst"]
        let ruleFsts = candidateFsts
            .map { directory.appendingPathComponent($0).path }
            .filter { fm.fileExists(atPath: $0) }
            .joined(separator: ",")

        guard fm.fileExists(atPath: modelPath), fm.fileExists(atPath: tokensPath) else {
            throw NSError(domain: "SherpaOnnxSpeaker", code: 1, userInfo: [NSLocalizedDescriptionKey: "语音模型文件不完整"])
        }

        let vitsConfig = sherpaOnnxOfflineTtsVitsModelConfig(
            model: modelPath,
            lexicon: fm.fileExists(atPath: lexiconPath) ? lexiconPath : "",
            tokens: tokensPath,
            noiseScale: 0.667,
            noiseScaleW: 0.8,
            lengthScale: 1.0,
            dictDir: dictPath
        )
        let modelConfig = sherpaOnnxOfflineTtsModelConfig(
            vits: vitsConfig,
            numThreads: numThreads,
            debug: 0,
            provider: "cpu"
        )
        var config = sherpaOnnxOfflineTtsConfig(
            model: modelConfig,
            ruleFsts: ruleFsts,
            maxNumSentences: 1,
            silenceScale: 0.2
        )
        let wrapper = withUnsafePointer(to: &config) { SherpaOnnxOfflineTtsWrapper(config: $0) }
        guard wrapper.tts != nil else {
            throw NSError(domain: "SherpaOnnxSpeaker", code: 2, userInfo: [NSLocalizedDescriptionKey: "无法初始化 sherpa-onnx 语音引擎"])
        }
        tts = wrapper
        let rate = Double(wrapper.sampleRate)
        if rate > 0 { actualSampleRate = rate }
        let d = ContinuousClock.now - start
        loadSeconds = Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }

    public func unload() {
        tts = nil
        actualSampleRate = nil
    }

    private final class StreamContext: @unchecked Sendable {
        struct CallbackMetrics {
            var firstCallback: ContinuousClock.Instant?
            var firstYield: ContinuousClock.Instant?
            var callbacks = 0
            var samples = 0
        }
        let continuation: AsyncThrowingStream<[Float], Error>.Continuation
        let sourceRate: Double
        let targetRate: Double
        let requestedAt: ContinuousClock.Instant
        let metrics = OSAllocatedUnfairLock(initialState: CallbackMetrics())
        private let cancelledLock = OSAllocatedUnfairLock(initialState: false)

        init(continuation: AsyncThrowingStream<[Float], Error>.Continuation, sourceRate: Double, targetRate: Double, requestedAt: ContinuousClock.Instant) {
            self.continuation = continuation
            self.sourceRate = sourceRate
            self.targetRate = targetRate
            self.requestedAt = requestedAt
        }

        var isCancelled: Bool { cancelledLock.withLock { $0 } }
        func cancel() { cancelledLock.withLock { $0 = true } }
    }

    private func synthesize(
        text: String,
        voice: String,
        speed: Float,
        context: StreamContext
    ) async throws {
        try await load(voice: voice)
        guard let wrapper = tts else { throw CancellationError() }
        if context.isCancelled || Task.isCancelled { throw CancellationError() }
        lastProfile = nil

        let maxSid = max(0, Int(wrapper.numSpeakers) - 1)
        let sid = min(maxSid, max(0, voiceMap[voice] ?? Int(voice) ?? 0))
        let clampedSpeed = min(2.0, max(0.5, speed))

        let unmanaged = Unmanaged.passRetained(context)
        defer { unmanaged.release() }

        let callback: TtsCallbackWithArg = { samplesPtr, count, rawArg in
            guard let rawArg else { return 0 }
            let ctx = Unmanaged<StreamContext>.fromOpaque(rawArg).takeUnretainedValue()
            if ctx.isCancelled { return 0 }
            guard let samplesPtr, count > 0 else { return 1 }
            let arrived = ContinuousClock.now
            ctx.metrics.withLock {
                if $0.firstCallback == nil { $0.firstCallback = arrived }
                $0.callbacks += 1
            }
            let raw = Array(UnsafeBufferPointer(start: samplesPtr, count: Int(count)))
            let out = SherpaOnnxSpeaker.resampleIfNeeded(raw, from: ctx.sourceRate, to: ctx.targetRate)
            if !out.isEmpty && !ctx.isCancelled {
                let yielding = ContinuousClock.now
                ctx.metrics.withLock {
                    if $0.firstYield == nil { $0.firstYield = yielding }
                    $0.samples += out.count
                }
                ctx.continuation.yield(out)
            }
            return ctx.isCancelled ? 0 : 1
        }

        let inferenceStart = ContinuousClock.now
        _ = wrapper.generateWithCallbackWithArg(
            text: text,
            callback: callback,
            arg: unmanaged.toOpaque(),
            sid: sid,
            speed: clampedSpeed
        )
        let ended = ContinuousClock.now
        let m = context.metrics.withLock { $0 }
        lastProfile = SynthesisProfile(
            threads: numThreads,
            requestToInferenceMs: Self.ms(inferenceStart - context.requestedAt),
            firstCallbackMs: m.firstCallback.map { Self.ms($0 - inferenceStart) },
            firstYieldMs: m.firstYield.map { Self.ms($0 - inferenceStart) },
            inferenceMs: Self.ms(ended - inferenceStart),
            callbacks: m.callbacks, samples: m.samples,
            sourceRate: context.sourceRate, targetRate: context.targetRate)
        if context.isCancelled || Task.isCancelled { throw CancellationError() }
    }

    public nonisolated func stream(_ text: String, voice: String, speed: Float, style: String?) -> AsyncThrowingStream<[Float], Error> {
        AsyncThrowingStream { continuation in
            let requestedAt = ContinuousClock.now
            let targetRate = self.sampleRate
            let task = Task.detached(priority: .userInitiated) {
                do {
                    try await self.load(voice: voice)
                    try Task.checkCancellation()
                    let srcRate = await self.actualSampleRate ?? targetRate
                    let ctx = StreamContext(continuation: continuation, sourceRate: srcRate, targetRate: targetRate, requestedAt: requestedAt)
                    try await withTaskCancellationHandler {
                        try await self.synthesize(text: text, voice: voice, speed: speed, context: ctx)
                        continuation.finish()
                    } onCancel: {
                        ctx.cancel()
                    }
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }

    private nonisolated static func ms(_ d: Duration) -> Double {
        (Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18) * 1000
    }

    nonisolated static func resampleIfNeeded(_ samples: [Float], from srcRate: Double, to dstRate: Double) -> [Float] {
        guard !samples.isEmpty, srcRate > 0, dstRate > 0, abs(srcRate - dstRate) > 1 else { return samples }
        let ratio = srcRate / dstRate
        let outCount = max(1, Int((Double(samples.count) / ratio).rounded()))
        var out = [Float](repeating: 0, count: outCount)
        let last = samples.count - 1
        for i in 0..<outCount {
            let pos = Double(i) * ratio
            let idx = min(last, Int(pos))
            let next = min(last, idx + 1)
            let frac = Float(pos - Double(idx))
            out[i] = samples[idx] + (samples[next] - samples[idx]) * frac
        }
        return out
    }
}
