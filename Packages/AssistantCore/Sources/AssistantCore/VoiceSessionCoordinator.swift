import Foundation

/// The one authoritative voice-conversation state. A session spans many turns: listening → endOfTurn → processing →
/// speaking → listening …, until the user ends it, the OS interrupts it, or it idles out. Individual agent runs and TTS
/// utterances never end the session by finishing.
public struct VoiceSessionCoordinator: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case idle
        case listening(turn: Int)
        case detectingEndOfTurn(turn: Int)
        case processing(turn: Int)
        case speaking(turn: Int)
        /// Session kept but microphone off (no speech for a while, app backgrounded). Tap to resume.
        case paused(PauseReason)
        /// Audio interruption (call, Siri, another app). Never auto-resumes the microphone.
        case interrupted
        case error(String)
    }
    public enum PauseReason: String, Sendable, Equatable { case noSpeech, background, user, routeChange }

    public enum Event: Sendable, Equatable {
        case start
        case userStop
        case speechDetected
        case endOfTurnCandidate
        case turnCommitted
        case noSpeech
        case answerReady(willSpeak: Bool)
        case playbackFinished
        case processingFailed(String)
        case interruptionBegan
        case interruptionEnded
        case routeChanged
        case backgrounded
        case resume
        case tapWhileSpeaking
        /// The user paused the session (central control). Everything stops; the next tap resumes.
        case userPause
        /// Genuine user speech while the assistant was thinking or speaking: the old answer is abandoned, a new turn begins
        /// on the same (already running) capture.
        case bargeIn
    }

    public enum Effect: Sendable, Equatable {
        case startListening(session: UUID, turn: Int)
        case stopListening
        case commitTurn(session: UUID, turn: Int)
        case stopSpeaking
        case none
    }

    public private(set) var state: State = .idle
    public private(set) var sessionId = UUID()
    public private(set) var turn = 0
    /// Consecutive listens that heard nothing; two in a row pause the session (battery, privacy).
    public private(set) var emptyListens = 0
    public static let maxEmptyListens = 2

    public init() {}

    public var isActive: Bool {
        switch state { case .idle, .paused, .interrupted, .error: false; default: true }
    }

    /// Applies an event and returns the side effect the host must perform. Pure: no audio, no timers.
    public mutating func handle(_ event: Event) -> Effect {
        switch (event, state) {
        case (.start, _), (.resume, .paused), (.resume, .interrupted):
            // Start is always honoured (also from a state left behind by an external cancel); a new session id only when
            // there was no live session, so in-flight callbacks of an active session still match.
            switch state { case .idle, .error: sessionId = UUID(); default: break }
            emptyListens = 0
            return listen()
        case (.userPause, _) where isActive || state == .interrupted:
            state = .paused(.user); return .stopListening
        case (.bargeIn, .processing), (.bargeIn, .speaking):
            return listen()
        case (.userStop, _):
            let wasSpeaking: Bool = if case .speaking = state { true } else { false }
            state = .idle
            return wasSpeaking ? .stopSpeaking : .stopListening
        case (.speechDetected, .listening(let t)):
            emptyListens = 0; state = .listening(turn: t); return .none
        case (.endOfTurnCandidate, .listening(let t)):
            state = .detectingEndOfTurn(turn: t); return .none
        case (.speechDetected, .detectingEndOfTurn(let t)):
            state = .listening(turn: t); return .none                      // the user went on talking
        case (.turnCommitted, .listening(let t)), (.turnCommitted, .detectingEndOfTurn(let t)):
            emptyListens = 0; state = .processing(turn: t); return .commitTurn(session: sessionId, turn: t)
        case (.noSpeech, .listening), (.noSpeech, .detectingEndOfTurn):
            emptyListens += 1
            if emptyListens >= Self.maxEmptyListens { state = .paused(.noSpeech); return .stopListening }
            return listen()
        case (.answerReady(let willSpeak), .processing(let t)):
            if willSpeak { state = .speaking(turn: t); return .none }
            return listen()                                                // text-only answer: straight back to listening
        case (.playbackFinished, .speaking):
            return listen()                                                // the core rule: playback end re-arms the mic
        case (.tapWhileSpeaking, .speaking), (.tapWhileSpeaking, .processing):
            return listen()                                                // host stops audio/run first: starting to listen always cancels output
        case (.processingFailed(let m), .processing):
            state = .error(m); return .stopListening
        case (.interruptionBegan, _) where isActive:
            state = .interrupted; return .stopListening
        case (.interruptionEnded, .interrupted):
            return .none                                                   // stay interrupted: the user taps to continue
        case (.routeChanged, _) where isActive:
            state = .paused(.routeChange); return .stopListening
        case (.backgrounded, _) where isActive:
            state = .paused(.background); return .stopListening
        default:
            return .none                                                   // stale or irrelevant event: ignored
        }
    }

    private mutating func listen() -> Effect {
        turn += 1
        state = .listening(turn: turn)
        return .startListening(session: sessionId, turn: turn)
    }

    /// True when a callback tagged with (session, turn) still belongs to the current turn.
    public func isCurrent(session: UUID, turn t: Int) -> Bool { session == sessionId && t == turn }
}

/// Which action the central voice control performs right now. Codex renders icon/label from this; the model performs it.
public enum VoiceControlAction: String, Sendable, Equatable {
    case start      // idle / paused / interrupted / failed → start or resume the voice session
    case submit     // listening with words → commit this turn now
    case pause      // listening, nothing said yet → pause the session (mic off)
    case stop       // thinking / speaking / preparing → stop everything immediately and pause the session
}

/// Per-turn event log with monotonic timestamps (`ProcessInfo.systemUptime`). Numbers and event names only; no text, no audio.
public struct VoiceTimeline: Sendable, Equatable {
    public enum Event: String, Sendable, CaseIterable {
        case listen_started, last_user_speech, turn_committed, llm_started, first_llm_token, first_stable_phrase, tts_synthesis_started,
             first_pcm_ready, first_audio_played, llm_completed, playback_completed, user_barge_in_detected, old_audio_stopped,
             new_asr_partial, stop_button_tapped, session_ui_stopped, inference_cancel_completed,
             capture_requested, mic_running, first_audio_buffer, recognizer_ready, first_text,
             camera_frame_selected, camera_observation_ready, camera_fallback_required, camera_frame_unavailable,
             endpoint_automatic, endpoint_manual, endpoint_max_duration
    }
    public var sessionId: UUID?
    public var turn: Int = 0
    public private(set) var events: [String: Double] = [:]
    public var footprintMB: Int?
    public var echoCancellation: Bool?
    public var route: String?
    public init() {}

    /// Records the first occurrence of an event (later ones are ignored unless `overwrite`).
    public mutating func mark(_ e: Event, at t: Double = ProcessInfo.processInfo.systemUptime, overwrite: Bool = false) {
        if overwrite || events[e.rawValue] == nil { events[e.rawValue] = t }
    }
    public func time(_ e: Event) -> Double? { events[e.rawValue] }

    /// One JSON line: milliseconds relative to `last_user_speech` (or the earliest event), plus ids and context.
    public func jsonLine() -> String? {
        guard let ref = time(.last_user_speech) ?? events.values.min() else { return nil }
        var parts = ["\"session\":\"\(sessionId?.uuidString.prefix(8) ?? "-")\"", "\"turn\":\(turn)", "\"uptime\":\(Int(ref))"]
        for e in Event.allCases { if let t = time(e) { parts.append("\"\(e.rawValue)\":\(Int(((t - ref) * 1000).rounded()))") } }
        if let footprintMB { parts.append("\"footprintMB\":\(footprintMB)") }
        if let echoCancellation { parts.append("\"echoCancellation\":\(echoCancellation)") }
        if let route { parts.append("\"route\":\"\(route)\"") }
        return "{" + parts.joined(separator: ",") + "}"
    }
}

/// Splits one continuous session transcript (capture keeps running across turns) into per-turn text.
public struct TranscriptSegmenter: Sendable, Equatable {
    /// Offset in spoken characters, never in ASR-inserted punctuation.
    public private(set) var offset = 0
    public init() {}

    private static func isSpoken(_ c: Character) -> Bool {
        !c.isPunctuation && !c.isWhitespace && !"…—".contains(c)
    }

    public func position(in full: String) -> Int {
        full.reduce(into: 0) { if Self.isSpoken($1) { $0 += 1 } }
    }

    public mutating func beginTurn(full: String) { offset = position(in: full) }
    public mutating func beginTurn(at position: Int) { offset = max(0, position) }

    public func turnText(_ full: String) -> String { text(full, after: offset) }

    /// Map the stable spoken-coordinate boundary back into the current raw
    /// result. Keep punctuation within the NEW question; ignore old trailing
    /// punctuation that ASR can add/remove/rewrite after the previous turn.
    public func text(_ full: String, after position: Int) -> String {
        var i = full.startIndex
        var remaining = max(0, position)
        while i < full.endIndex && remaining > 0 {
            if Self.isSpoken(full[i]) { remaining -= 1 }
            i = full.index(after: i)
        }
        guard remaining == 0 else { return "" }
        while i < full.endIndex && !Self.isSpoken(full[i]) {
            i = full.index(after: i)
        }
        return String(full[i...])
    }
}

/// Acoustic evidence for a live conversation. This is a loudness/duration heuristic, not speaker identity.
/// Only voiced, current microphone frames count; a delayed ASR result cannot manufacture a speech onset.
public struct LiveSpeechEvidence: Sendable {
    public private(set) var referenceLevel: Double?
    private var lastStrong: Double?
    private var strongDuration = 0.0
    private var blockedLastActivity: Double?
    private var levelSum = 0.0
    private var samples = 0
    public init() {}

    @discardableResult
    public mutating func observe(at time: Double, level: Double, learn: Bool, frameDuration: Double = 0) -> Bool {
        guard time.isFinite, level.isFinite else { return false }
        if let blockedLastActivity {
            if time - blockedLastActivity <= 0.60 {
                // IT-1222: include the tail of the rejected utterance after
                // rearming. Keep a fixed deadline even under constant noise.
                return false
            }
            self.blockedLastActivity = nil
        }
        let level = min(1, max(0, level))
        // The meter spans 45 dB: 0.18 is approximately 8 dB below the previous speech reference.
        let threshold = referenceLevel.map { max(0.08, $0 - 0.14) } ?? 0.08
        if level >= threshold {
            if let lastStrong, time - lastStrong <= 0.32, time >= lastStrong {
                // Retain the candidate through short gaps, but don't count silence as voiced time.
                // iOS currently delivers 100ms buffers with small callback jitter.
                // Count actual adjacent voiced frames, not just sub-100ms callbacks.
                if time - lastStrong <= 0.16 { strongDuration += min(0.12, time - lastStrong) }
            } else {
                // Include the first genuinely voiced PCM buffer. The tap
                // may deliver 100 ms at a time even if 1024 was requested.
                // Keep the old behavior for clients without measured PCM.
                strongDuration = frameDuration.isFinite ? min(0.12, max(0, frameDuration)) : 0
            }
            lastStrong = time
            if learn { levelSum += level; samples += 1 }
            return true
        }
        return false // weak frames must not extend the end-of-speech clock
    }

    /// A local speaker model has accepted a complete PCM window. The window
    /// was checked before ASR; do not treat unverified room activity as speech.
    public mutating func observeVerified(at time: Double, duration: Double) {
        guard time.isFinite, duration.isFinite, duration > 0 else { return }
        blockedLastActivity = nil
        lastStrong = time
        strongDuration = min(duration, 2)
    }

    public var diagnosticStrongDuration: Double { strongDuration }
    public var diagnosticLastStrong: Double? { lastStrong }

    public func isRecent(at time: Double, within window: Double = 0.45) -> Bool {
        guard let lastStrong else { return false }
        return time >= lastStrong && time - lastStrong <= window
    }

    public func sustained(at time: Double, minimum: Double, within window: Double = 0.45) -> Bool {
        return isRecent(at: time, within: window) && strongDuration >= minimum
    }

    /// Learn from a committed listening turn, never from sound heard while the assistant replies.
    public mutating func finishTurn() {
        if samples >= 8 {
            let mean = levelSum / Double(samples)
            referenceLevel = referenceLevel.map { 0.7 * $0 + 0.3 * mean } ?? mean
        }
        resetCandidate()
    }

    public mutating func resetCandidate(requireNewUtteranceAt time: Double? = nil) {
        blockedLastActivity = time.flatMap { isRecent(at: $0, within: 0.32) ? lastStrong : nil }
        lastStrong = nil; strongDuration = 0; levelSum = 0; samples = 0
    }
}

/// Decides whether speech heard while the assistant is thinking/speaking is a genuine interruption.
public struct BargeInDetector: Sendable {
    public enum Verdict: String, Equatable, Sendable { case none, echo, backchannel, interrupt }
    static let backchannels: Set<String> = ["嗯", "嗯嗯", "好", "好的", "对", "对对", "是", "是的", "哦", "噢", "啊", "行", "嗯好", "ok", "OK"]
    public var minimumWords = 2
    public init() {}

    /// - Parameters:
    ///   - heard: text recognized since the user's last committed turn.
    ///   - assistantSpeech: what the assistant has said aloud (or is about to), for echo rejection.
    ///   - voiceRecentlyActive: VAD saw speech within the last ~600 ms (rules out late ASR revisions of the previous turn).
    public func evaluate(heard: String, assistantSpeech: String, voiceRecentlyActive: Bool) -> Verdict {
        let w = MandarinCompletion.words(heard)
        guard voiceRecentlyActive, w.count >= minimumWords else { return .none }
        if Self.backchannels.contains(w) { return .backchannel }
        // Residual echo: the recognized words are (mostly) a substring of what the assistant said.
        let said = MandarinCompletion.words(assistantSpeech)
        if !said.isEmpty {
            if said.contains(w) { return .echo }
            let overlap = Self.bigramOverlap(w, said)
            if overlap >= 0.6 { return .echo }
        }
        return .interrupt
    }

    /// Live camera sessions are especially exposed to nearby conversations. Short acknowledgements,
    /// weak/brief sounds, and stale ASR results must not immediately cancel an answer.
    public func evaluateLive(heard: String, assistantSpeech: String, evidence: LiveSpeechEvidence, at time: Double, verifiedSpeaker: Bool = false) -> Verdict {
        liveDecision(heard: heard, assistantSpeech: assistantSpeech, evidence: evidence, at: time, verifiedSpeaker: verifiedSpeaker).verdict
    }

    /// Diagnostic only: expose the reason without storing recognized words.
    public func liveDecision(heard: String, assistantSpeech: String, evidence: LiveSpeechEvidence, at time: Double,
                             verifiedSpeaker: Bool = false, quietSpeechConfirmed: Bool = false,
                             isFinal: Bool = true, waitingForReply: Bool = false) -> (verdict: Verdict, reason: String) {
        // IT-1222: a delayed, unverified ASR revision cannot interrupt playback.
        let window = verifiedSpeaker ? 2.4 : (quietSpeechConfirmed ? 1.2 : 0.6)
        guard evidence.isRecent(at: time, within: window) else { return (.none, "stale_acoustic_evidence") }
        let words = MandarinCompletion.words(heard).lowercased()
        // Speech independently confirmed AFTER pausing the speaker cannot
        // be rejected solely for repeating a phrase in the assistant answer.
        // Still require real words, current voice evidence and no backchannel.
        if quietSpeechConfirmed, words.count >= 2, !Self.backchannels.contains(words),
           evidence.sustained(at: time, minimum: 0.35, within: window) {
            return (.interrupt, "confirmed_during_output_hold")
        }
        let verdict = evaluate(heard: heard, assistantSpeech: assistantSpeech, voiceRecentlyActive: true)
        guard verdict == .interrupt else { return (verdict, verdict == .none ? "too_few_words" : verdict.rawValue) }
        let explicit = Self.isStopRequest(words)
        // IT-1224-VOICE (SpeechCorrection.swift). A short provisional ASR suffix used to
        // cancel an in-flight tool after just three characters. Require a stable utterance
        // or continued speech, except for an explicit stop or verified speaker.
        if !explicit, !verifiedSpeaker, !isFinal {
            guard words.count >= (waitingForReply ? 6 : 4),
                  evidence.sustained(at: time, minimum: waitingForReply ? 0.45 : 0.30, within: window)
            else { return (.none, "provisional_overlap") }
        }
        guard explicit || words.count >= 3 else { return (.none, "too_few_words") }
        // Explicit stop/correction is fast; unrelated speech requires more
        // evidence, and short backchannels still never stop playback.
        let directed = explicit || ["帮我", "告诉我", "你", "我想", "请", "这个", "什么", "怎么", "为什么", "吗", "what", "how", "can you", "please"].contains { heard.lowercased().contains($0) }
        let duration = explicit ? 0.10 : (verifiedSpeaker ? 0.18 : (directed ? 0.18 : 0.30))
        return evidence.sustained(at: time, minimum: duration, within: window)
            ? (.interrupt, "confirmed")
            : (.none, "insufficient_voice_ms_required_\(Int(duration * 1000))")
    }

    public static func isStopRequest(_ words: String) -> Bool {
        let lower = words.lowercased()
        return ["等等", "等一下", "等一等", "停下", "停一下", "停止", "先停", "别说了", "打断一下", "wait", "stop"]
            .contains { lower.hasPrefix($0) }
    }

    static func bigramOverlap(_ a: String, _ b: String) -> Double {
        let ac = Array(a), bc = Array(b)
        guard ac.count >= 2 else { return bc.contains(ac.first ?? " ") ? 1 : 0 }
        var bs = Set<String>()
        for i in 0..<max(0, bc.count - 1) { bs.insert(String(bc[i...i+1])) }
        var hit = 0
        for i in 0..<(ac.count - 1) where bs.contains(String(ac[i...i+1])) { hit += 1 }
        return Double(hit) / Double(ac.count - 1)
    }
}
