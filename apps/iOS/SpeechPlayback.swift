import Foundation
import AVFoundation
import UIKit
import os
import AssistantCore
import NeuralSpeech


/// One playback queue for neural speech: text arrives in stable chunks while the answer is still being generated, synthesis
/// streams audio into the queue, and `completed` fires once after `finishInput()` when everything has finished playing.
@MainActor final class NeuralSpeechOutput: StreamingSpeechEngine {
    private let center: NeuralVoiceCenter
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let stretch = AVAudioUnitTimePitch()
    private var connectedRate = 0.0
    private var synthesizedAt = 1.0
    private var playbackRate = 1.0
    private var generation = 0
    private var input: AsyncStream<String>.Continuation?
    private var worker: Task<Void, Never>?
    private var scheduled = 0, played = 0, inputDone = false
    private var synthesisFailed = false
    private var bufferedSeconds = 0.0
    private var playing = false
    private var rebuffering = false
    private var needsFadeIn = true
    private var underruns = 0
    /// Underruns of the most recent answer (diagnostics).
    private(set) var lastUnderruns = 0
    private var leadInPending = false
    private(set) var playedText = ""
    /// Speak with this voice instead of the selected one (the voice page's preview).
    var voiceOverride: String?
    private var streaming = false
    private var realtimePlayback = false
    var usesContinuousSpeech: Bool { center.cloudSelected || center.selectedEngineId == NeuralVoiceCenter.expressiveId }
    private var remoteSpeech = false
    private var continuous = false
    private var delivery = VoiceEmotion.neutral
    private var turnStyle: String?
    private var continuousLead = 0.0
    func setDelivery(_ emotion: VoiceEmotion) { delivery = emotion }
    private var duckRamp: Task<Void, Never>?
    private var synthesizingChunk = false
    private var waitingForText = false
    private var recentChunkWall = 0.0
    private var openingCallbackSeconds: Double?
    private var openingCallbackAudio = 0.0
    private var openingResourcePressure = false
    private var beganAt: ContinuousClock.Instant?
    var onMetric: (@MainActor (VoiceTimeline.Event) -> Void)?
    private var onLevel: (@MainActor (Double) -> Void)?
    private var onFirstAudio: (@MainActor () -> Void)?
    private var completed: (@MainActor (Bool) -> Void)?
    private let log = Logger(subsystem: "com.italk.assistant", category: "neural-tts")

    init(center: NeuralVoiceCenter) {
        self.center = center
        engine.attach(player)
        engine.attach(stretch)
    }

    var isReady: Bool { center.playbackReady }
    func setRealtimePlayback(_ enabled: Bool) { realtimePlayback = enabled }
    // IT-1225-CONTINUITY (AssistantCore/CallStream.swift). Provisional speech reduces gain only.
    // The confirmed barge-in path owns cancellation and the ordinary starvation policy owns rebuffering.
    func setInterruptionDucking(_ enabled: Bool) {
        guard streaming, realtimePlayback else { return }
        duckRamp?.cancel()
        let gen = generation, start = player.volume
        let target: Float = enabled ? 0.5 : 1
        duckRamp = Task { [weak self] in
            for step in 1...5 {
                guard let self, !Task.isCancelled, self.streaming, self.generation == gen else { return }
                self.player.volume = start + (target - start) * Float(step) / 5
                do { try await Task.sleep(for: .milliseconds(12)) } catch { return }
            }
        }
    }
    func warmUp() { if !center.cloudSelected && isReady { center.warmUp(forConversation: true) } }

    // MARK: Session

    func begin(onLevel: @escaping @MainActor (Double) -> Void, onFirstAudio: @escaping @MainActor () -> Void, completed: @escaping @MainActor (Bool) -> Void) {
        stop()
        generation += 1
        let gen = generation
        self.onLevel = onLevel; self.completed = completed; self.onFirstAudio = onFirstAudio
        scheduled = 0; played = 0; inputDone = false; synthesisFailed = false; playedText = ""
        playing = false; rebuffering = false; needsFadeIn = true; bufferedSeconds = 0; underruns = 0
        synthesizingChunk = false; waitingForText = false; recentChunkWall = 0
        openingCallbackSeconds = nil; openingCallbackAudio = 0; openingResourcePressure = false
        delivery = .neutral
        turnStyle = nil; continuousLead = 0
        streaming = true; center.streamStarted(); beganAt = .now
        // If iTalk is currently backgrounded, iOS rejects starting a new playback AVAudioSession. Finish quietly.
        if UIApplication.shared.applicationState == .background && AVAudioSession.sharedInstance().category != .playAndRecord {
            RuntimeLogStore.shared.log(.info, category: "neural-tts", "后台跳过自动朗读", detail: "appState=background")
            let done = self.completed; self.completed = nil
            finishStream()
            done?(true)
            return
        }
        // The engine is not installed: nothing is spoken (the caller keeps the text and says why). No other voice takes over.
        guard let route = center.route(voice: voiceOverride) else {
            RuntimeLogStore.shared.log(.warn, category: "neural-tts", "语音引擎未就绪", detail: "selected=\(center.selectedEngineId)")
            fail(gen)
            return
        }
        remoteSpeech = route.synth is CloudSpeaker
        continuous = remoteSpeech || route.synth.engineId == NeuralVoiceCenter.expressiveId
        let rate = route.synth.sampleRate
        let session = AVAudioSession.sharedInstance()
        let outputs = session.currentRoute.outputs.map(\.portType.rawValue).joined(separator: ",")
        RuntimeLogStore.shared.log(.info, category: "neural-tts", "开始语音朗读", detail: "gen=\(gen) engine=\(route.synth.engineId) voice=\(route.voice) rate=\(Int(rate)) speed=\(String(format: "%.2f", route.speed)) cat=\(session.category.rawValue) out=\(outputs)")
        do {
            // During a voice session the echo-cancelled capture owns a .playAndRecord session: never switch categories
            // under it (that would stop the microphone and cost a route change per answer).
            if session.category != .playAndRecord {
                try session.setCategory(.playback, mode: .spokenAudio)
                try session.setActive(true)
            }
            synthesizedAt = route.synth.supportsNativeSpeed ? Double(route.speed) : 1
            try connect(rate: rate, speed: route.speed)
            installLevelTap(gen: gen)
            // The engine runs while the first sentence is synthesized, so the output route is awake when audio is ready.
            try engine.start()
        } catch {
            log.error("audio start failed: \(error.localizedDescription, privacy: .public)")
            RuntimeLogStore.shared.log(.error, category: "neural-tts", "音频引擎启动失败", detail: error.localizedDescription)
            fail(gen)
            return
        }
        leadInPending = Self.routeNeedsLeadIn
        let (stream, continuation) = AsyncStream<String>.makeStream()
        input = continuation
        worker = Task { [weak self] in await self?.run(stream, route: route, gen: gen) }
    }

    private func fail(_ gen: Int) {
        let done = completed; completed = nil
        guard generation == gen else { return }
        finishStream()
        done?(false)
    }

    private func finishStream() {
        guard streaming else { return }
        streaming = false
        center.streamEnded()
    }

    func enqueue(_ chunks: [String]) {
        // IT-1225-PROSODY. Only the source-aware splitter owns utterance boundaries.
        let nonEmpty = chunks.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if continuous, turnStyle == nil, !nonEmpty.isEmpty {
            let chosen = UserDefaults.standard.string(forKey: NeuralVoiceCenter.deliveryKey) ?? "auto"
            turnStyle = chosen == "auto" ? delivery.rawValue : chosen
        }
        if !nonEmpty.isEmpty {
            let preview = "chars=\(nonEmpty.reduce(0) { $0 + $1.count })"
            RuntimeLogStore.shared.log(.info, category: "neural-tts", "入队 \(nonEmpty.count) 段文本", detail: preview)
        }
        for c in nonEmpty { input?.yield(c) }
    }
    func finishInput() { input?.finish(); input = nil }

    func stop() {
        generation += 1
        input?.finish(); input = nil
        worker?.cancel(); worker = nil
        duckRamp?.cancel(); duckRamp = nil
        player.stop(); player.volume = 1
        if engine.isRunning { engine.mainMixerNode.removeTap(onBus: 0); engine.stop() }
        onLevel?(0); onLevel = nil
        completed = nil; onFirstAudio = nil
        playing = false; rebuffering = false; bufferedSeconds = 0
        synthesizingChunk = false; waitingForText = false
        finishStream()
    }

    private func connect(rate: Double, speed: Float) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else { throw AppFailure.message("无法建立语音播放。") }
        if connectedRate != rate {
            engine.connect(player, to: stretch, format: format)
            engine.connect(stretch, to: engine.mainMixerNode, format: format)
            connectedRate = rate
        }
        updatePlaybackSpeed(Double(speed))
    }

    // IT-1224-VOICE (SpeechCorrection.swift). Retune queued PCM without restarting
    // the synth or microphone. The immutable route already includes any native speed.
    func updatePlaybackSpeed(_ speed: Double) {
        guard streaming else { return }
        playbackRate = CallPlayback.rate(requested: speed, synthesizedAt: synthesizedAt)
        let clampedSpeed = Float(playbackRate)
        stretch.rate = clampedSpeed
        // Bypass AVAudioUnitTimePitch at 1.0x speed so CPU synthesis jitter / underruns never produce metallic phase-vocoder artifacts.
        stretch.bypass = abs(clampedSpeed - 1.0) < 0.01
    }

    /// Bluetooth routes wake up slowly and clip the first syllable; a short run of silence in front absorbs it.
    private static var routeNeedsLeadIn: Bool {
        let wireless: Set<AVAudioSession.Port> = [.bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .airPlay]
        return AVAudioSession.sharedInstance().currentRoute.outputs.contains { wireless.contains($0.portType) }
    }

    // MARK: Synthesis → queue


    private func run(_ stream: AsyncStream<String>, route: NeuralRoute, gen: Int) async {
        var first = true
        var chunkIndex = 0
        for await text in stream {
            guard generation == gen, !Task.isCancelled else { return }
            chunkIndex += 1
            synthesizingChunk = true
            do { try await speak(text, route: route, gen: gen, first: first, index: chunkIndex) }
            catch is CancellationError { return }
            catch {
                guard generation == gen else { return }
                synthesisFailed = true
                log.error("synthesis failed: \(error.localizedDescription, privacy: .public)")
                RuntimeLogStore.shared.log(.error, category: "neural-tts", "分段朗读合成失败（第 \(chunkIndex) 段）", detail: "engine=\(route.synth.engineId) error=\(error.localizedDescription) chars=\(text.count)")
                if continuous { input?.finish(); input = nil; break }
            }
            guard generation == gen else { return }
            synthesizingChunk = false
            first = false
        }
        guard generation == gen else { return }
        synthesizingChunk = false
        inputDone = true
        center.markSynthesisComplete(true)
        startPlayback(gen: gen, force: true)
        checkDone(gen: gen)
    }

    /// Streams one chunk of text through the engine into the player queue.
    private func speak(_ text: String, route: NeuralRoute, gen: Int, first: Bool, index: Int) async throws {
        if first { onMetric?(.tts_synthesis_started) }
        let rate = route.synth.sampleRate
        let tail = Int(rate * (realtimePlayback ? 0.06 : 0.16))
        var pending: [Float] = []
        var started = false, produced = 0
        var pace = ExpressivePlayout.Pace()
        let begun = ContinuousClock.now
        var firstDeliveryMs: Double?
        var callbackCount = 0
        let thermalStart = ProcessInfo.processInfo.thermalState.rawValue
        let availableStart = os_proc_available_memory() / 1_000_000
        // One style is locked at the first committed text, not sampled again between packets.
        let style = turnStyle
        for try await pcm in route.synth.stream(text, voice: route.voice, speed: route.speed, style: style) {
            guard generation == gen else { throw CancellationError() }
            callbackCount += 1
            if firstDeliveryMs == nil {
                let d = ContinuousClock.now - begun
                firstDeliveryMs = (Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18) * 1000
                if first {
                    openingCallbackSeconds = (firstDeliveryMs ?? 0) / 1000
                    openingCallbackAudio = Double(pcm.count) / rate
                    openingResourcePressure = thermalStart >= ProcessInfo.ThermalState.serious.rawValue || availableStart < 700
                }
            }
            produced += pcm.count
            pending += pcm
            if !started {
                guard let silent = AudioTrim.leadingSilence(pending, rate: rate) else { continue }   // still silence: wait for speech
                pending.removeFirst(max(0, silent - Int(rate * 0.02)))
                started = true
                needsFadeIn = true
            }
            var hold = tail
            if continuous {
                let original = pending.count
                AudioTrim.compactLongPauses(&pending, rate: rate, speed: playbackRate)
                produced -= original - pending.count
                hold += AudioTrim.trailingSilence(pending, rate: rate)
                let elapsed = Self.milliseconds(ContinuousClock.now - begun) / 1000
                let thermal = ProcessInfo.processInfo.thermalState
                continuousLead = pace.lead(characters: text.count,
                    generated: Double(produced) / rate, elapsed: elapsed, speed: playbackRate,
                    warming: thermal == .fair, hot: thermal.rawValue >= ProcessInfo.ThermalState.serious.rawValue,
                    recovering: rebuffering || underruns > 0)
                if streaming && realtimePlayback && (callbackCount == 1 || callbackCount.isMultiple(of: 4)) {
                    RuntimeLogStore.shared.log(.info, category: "neural-tts", "speech_packet_timing",
                        detail: "packet=\(callbackCount) wallMs=\(Int(elapsed * 1000)) audioMs=\(Int(Double(produced) * 1000 / rate)) thermal=\(thermal.rawValue) targetMs=\(Int(continuousLead * 1000))")
                }
            }
            let ready = pending.count - hold
            // A partially generated next phrase can keep the player alive;
            // do not hide that PCM behind the long steady-state slice size
            // when the already queued audio is about to run out.
            let minSlice = Int(rate * (realtimePlayback
                ? LivePlaybackPolicy.sliceSeconds(first: first, buffered: bufferedSeconds / playbackRate, recovering: rebuffering)
                : (first ? 0.80 : 1.20)))
            if ready >= minSlice {
                var slice = Array(pending.prefix(ready))
                if needsFadeIn {
                    AudioTrim.fade(&slice, rate: rate, inMs: 6, outMs: 0)
                    needsFadeIn = false
                }
                schedule(slice, rate: rate, gen: gen, spokenText: nil)
                pending.removeFirst(ready)
            }
        }
        guard generation == gen else { return }
        guard started else {
            synthesisFailed = true
            RuntimeLogStore.shared.log(.warn, category: "neural-tts", "分段合成无有效人声（第 \(index) 段已跳过）", detail: "engine=\(route.synth.engineId) samples=\(produced) chars=\(text.count)")
            return
        }
        let trailing = AudioTrim.trailingSilence(pending, rate: rate)
        if trailing > 0 { pending.removeLast(min(pending.count, trailing)) }
        AudioTrim.fade(&pending, rate: rate, inMs: needsFadeIn ? 6 : 0, outMs: 8)
        needsFadeIn = false
        // The chunk's text counts as heard when its last speech buffer has played.
        if !pending.isEmpty { schedule(pending, rate: rate, gen: gen, spokenText: text) }
        else { markHeardOnLastBuffer(text, gen: gen) }
        // IT-1225-CONTINUITY (AssistantCore/CallStream.swift). An arbitrary streaming split is not a spoken pause.
        let natural = AudioTrim.pause(after: text)
        let pause = realtimePlayback ? (natural <= 0.05 ? 0 : min(natural, 0.12)) : natural
        schedule([Float](repeating: 0, count: Int(rate * pause)), rate: rate, gen: gen, spokenText: nil)
        // Only end-of-input can force a short fragment to play; otherwise
        // preserve enough lead for the next synthesis call.
        let elapsed = ContinuousClock.now - begun
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        let audioSec = Double(produced) / rate
        let rtf = audioSec > 0 ? seconds / audioSec : 0
        if realtimePlayback {
            RuntimeLogStore.shared.log(.info, category: "neural-tts", "live_synthesis_profile", detail: "chunk=\(index) firstDeliveryMs=\(Int(firstDeliveryMs ?? -1)) callbacks=\(callbackCount) thermalStart=\(thermalStart) thermalEnd=\(ProcessInfo.processInfo.thermalState.rawValue) availableStartMB=\(availableStart) availableEndMB=\(os_proc_available_memory() / 1_000_000)")
        }
        recentChunkWall = recentChunkWall == 0 ? seconds : 0.65 * recentChunkWall + 0.35 * seconds
        RuntimeLogStore.shared.log(.info, category: "neural-tts", "第 \(index) 段合成完成", detail: "audio=\(String(format: "%.2f", audioSec))s wall=\(String(format: "%.2f", seconds))s rtf=\(String(format: "%.2f", rtf)) buf=\(String(format: "%.2f", bufferedSeconds))s played=\(played)/\(scheduled) underruns=\(underruns) chars=\(text.count)")
        if !remoteSpeech { center.noteSynthesis(seconds: seconds, audioSeconds: audioSec) }
        startPlayback(gen: gen, force: false)
    }

    private func markHeardOnLastBuffer(_ text: String, gen: Int) {
        // Everything of this chunk was already scheduled in earlier slices: attach the text to a zero-length marker.
        guard let format = connectedFormat, let marker = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1) else { return }
        marker.frameLength = 1
        marker.floatChannelData?[0][0] = 0
        scheduled += 1
        player.scheduleBuffer(marker, completionCallbackType: .dataPlayedBack,
                              completionHandler: Self.playedCallback { [weak self] in Task { @MainActor in self?.bufferPlayed(gen: gen, text: text, duration: 0) } })
    }

    private var connectedFormat: AVAudioFormat? { connectedRate > 0 ? AVAudioFormat(standardFormatWithSampleRate: connectedRate, channels: 1) : nil }

    private func schedule(_ samples: [Float], rate: Double, gen: Int, spokenText: String?) {
        guard generation == gen, !samples.isEmpty else { return }
        guard let format = connectedFormat else { return }
        var body = samples
        if leadInPending {
            leadInPending = false
            body = [Float](repeating: 0, count: Int(rate * 0.25)) + body
        }
        guard body.count <= Int(UInt32.max), let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(body.count)),
              let destination = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(body.count)
        body.withUnsafeBufferPointer { src in if let base = src.baseAddress { destination.update(from: base, count: src.count) } }
        let duration = Double(body.count) / rate
        if scheduled == 0 { onMetric?(.first_pcm_ready) }
        scheduled += 1
        bufferedSeconds += duration
        let text = spokenText
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack,
                              completionHandler: Self.playedCallback { [weak self] in Task { @MainActor in self?.bufferPlayed(gen: gen, text: text, duration: duration) } })
        startPlayback(gen: gen, force: false)
    }

    /// Starts (or resumes after rebuffering) the player once enough speech is queued to stay ahead of synthesis.
    private func startPlayback(gen: Int, force: Bool) {
        guard generation == gen, scheduled > played else { return }
        if playing && !rebuffering {
            if !engine.isRunning { try? engine.start() }
            if !player.isPlaying { player.play() }
            return
        }
        let baseTarget = rebuffering ? 1.60 : 1.00
        let predicted = max(0.80, recentChunkWall + 0.20, center.leadSeconds() * 0.65)
        let target: Double
        if remoteSpeech {
            target = rebuffering ? 0.65 : 0.35
        } else if continuous {
            target = continuousLead
        } else if realtimePlayback {
            if waitingForText { target = 0.55 }
            else if rebuffering { target = min(1.8, max(1.25, predicted)) }
            else {
                target = LivePlaybackPolicy.startTarget(rtf: center.synthesis.median,
                    lead: center.leadSeconds(), firstDelivery: openingCallbackSeconds,
                    firstAudio: openingCallbackAudio, thermalPressure: openingResourcePressure)
            }
        } else { target = min(2.80, max(baseTarget, center.leadSeconds())) }
        guard force || bufferedSeconds / playbackRate >= target else { return }
        if !engine.isRunning { try? engine.start() }
        let wasRebuffering = rebuffering
        playing = true
        rebuffering = false
        waitingForText = false
        player.play()
        if wasRebuffering {
            RuntimeLogStore.shared.log(.info, category: "neural-tts", "补缓冲完成，恢复播放", detail: "buf=\(String(format: "%.2f", bufferedSeconds))s target=\(String(format: "%.2f", target))s")
        }
        if let beganAt {
            if !remoteSpeech { center.noteFirstAudio(ms: Self.milliseconds(ContinuousClock.now - beganAt)) }
            self.beganAt = nil
            RuntimeLogStore.shared.log(.info, category: "neural-tts", "first_playback_start", detail: "gen=\(gen) queued=\(bufferedSeconds) target=\(target) predictedNext=\(recentChunkWall) forced=\(force)")
        }
        if !wasRebuffering { onFirstAudio?() }
    }

    private func bufferPlayed(gen: Int, text: String?, duration: Double) {
        guard gen == generation else { return }
        played += 1
        bufferedSeconds = max(0, bufferedSeconds - duration)
        if let text { playedText += text }
        // If the queue runs dry while more speech is still being synthesized, pause and re-accumulate
        // a full safety cushion instead of stuttering slice-by-slice for the rest of the answer.
        if playing, !rebuffering, !inputDone, played >= scheduled {
            if realtimePlayback && !synthesizingChunk {
                // An intentional gap while waiting for the next text delta is
                // not a slow synthesizer; don't inflate future lead buffers.
                player.pause(); rebuffering = true; waitingForText = true
                RuntimeLogStore.shared.log(.info, category: "neural-tts", "playback_waiting_text", detail: "gen=\(gen) played=\(played)/\(scheduled)")
                needsFadeIn = true
                return
            }
            underruns += 1
            if !remoteSpeech { center.noteUnderrun() }
            player.pause()
            rebuffering = true
            needsFadeIn = true
            log.notice("playback underrun #\(self.underruns, privacy: .public)")
            RuntimeLogStore.shared.log(.warn, category: "neural-tts", "音频欠载，暂停补缓冲 #\(underruns)", detail: "played=\(played)/\(scheduled) nextLead=\(String(format: "%.2f", max(1.50, center.leadSeconds())))s")
        }
        checkDone(gen: gen)
    }

    private func checkDone(gen: Int) {
        guard gen == generation, inputDone, played >= scheduled else { return }
        duckRamp?.cancel(); duckRamp = nil; player.volume = 1
        let done = completed; completed = nil
        lastUnderruns = underruns
        RuntimeLogStore.shared.log(.info, category: "neural-tts", "语音朗读结束", detail: "gen=\(gen) scheduled=\(scheduled) played=\(played) underruns=\(underruns) synthFailed=\(synthesisFailed) chars=\(playedText.count)")
        if !remoteSpeech && underruns == 0 { center.noteCleanAnswer() }
        player.stop()
        if engine.isRunning { engine.mainMixerNode.removeTap(onBus: 0); engine.stop() }
        onLevel?(0)
        // Keep the voice session's capture alive; only a playback-only session is released.
        if AVAudioSession.sharedInstance().category != .playAndRecord {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        finishStream()
        done?(scheduled > 0 && !synthesisFailed)
    }

    // MARK: Level metering

    /// Real output level (what is actually being played), throttled to ~15 Hz so it never contends with synthesis on MainActor.
    private func installLevelTap(gen: Int) {
        engine.mainMixerNode.removeTap(onBus: 0)
        engine.mainMixerNode.installTap(onBus: 0, bufferSize: 4096, format: nil,
                                        block: Self.levelTap { [weak self] level in Task { @MainActor in guard let self, self.generation == gen else { return }; self.onLevel?(level) } })
    }

    // Audio-thread callbacks are built outside MainActor isolation: a closure created in this @MainActor class would
    // inherit the isolation and trap on the render thread (same crash class as the microphone tap).
    nonisolated private static func levelTap(_ report: @escaping @Sendable (Double) -> Void) -> AVAudioNodeTapBlock {
        let lastSent = OSAllocatedUnfairLock(initialState: UInt64(0))
        return { buffer, _ in
            let now = DispatchTime.now().uptimeNanoseconds
            let shouldSend = lastSent.withLock { prev -> Bool in
                if now >= prev &+ 66_000_000 { prev = now; return true }
                return false
            }
            guard shouldSend, let data = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
            var sum: Float = 0
            for i in 0..<Int(buffer.frameLength) { sum += data[i] * data[i] }
            let db = 20 * log10(max(Double(sqrt(sum / Float(buffer.frameLength))), 0.00001))
            report(min(1, max(0, (db + 50) / 44)))
        }
    }
    nonisolated private static func milliseconds(_ d: Duration) -> Double { (Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18) * 1000 }
    nonisolated private static func playedCallback(_ done: @escaping @Sendable () -> Void) -> AVAudioPlayerNodeCompletionHandler {
        { _ in done() }
    }
}
