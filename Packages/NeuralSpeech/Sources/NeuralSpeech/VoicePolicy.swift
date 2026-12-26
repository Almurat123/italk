import Foundation


/// Rolling record of how fast this device synthesizes speech (seconds of work per second of audio).
public struct SynthesisSpeedTracker: Sendable, Equatable {
    public let capacity: Int
    public private(set) var samples: [Double]
    /// Samples shorter than this are ignored: start-up cost dominates them and says nothing about steady speed.
    public static let minimumAudioSeconds = 1.5
    public static let validRange = 0.05...8.0

    public init(capacity: Int = 9, seed: Double? = nil) {
        self.capacity = max(1, capacity)
        samples = []
        if let seed, Self.validRange.contains(seed) { samples = [seed] }
    }

    /// Records one finished synthesis. Returns false when the sample was not usable.
    @discardableResult
    public mutating func record(rtf: Double, audioSeconds: Double) -> Bool {
        guard rtf.isFinite, audioSeconds.isFinite, audioSeconds >= Self.minimumAudioSeconds, Self.validRange.contains(rtf) else { return false }
        samples.append(rtf)
        if samples.count > capacity { samples.removeFirst(samples.count - capacity) }
        return true
    }

    public var count: Int { samples.count }

    /// Median of the recent samples (nil until one real measurement exists).
    public var median: Double? {
        guard !samples.isEmpty else { return nil }
        let sorted = samples.sorted()
        let mid = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
    }

    public mutating func reset() { samples = [] }
}

public enum PlaybackLeadPolicy {
    public static let minimum = 0.25
    public static let maximum = 4.0
    public static let maximumExtra = 1.5

    /// Seconds of speech to have queued before the player starts. At or below ~0.6x real time a quarter second absorbs scheduling jitter;
    /// slower synthesis needs a larger head start so the sentence can finish before the queue runs dry. Never a reason to use another voice.
    public static func lead(rtf: Double?, extra: Double = 0) -> Double {
        let speed = (rtf?.isFinite ?? false) ? rtf! : 0.6
        let base = minimum + 3.0 * max(0, speed - 0.6)
        return min(maximum, base + min(max(0, extra), maximumExtra))
    }
}

/// Live audio prioritizes first speech, but only spends the buffer margin
/// when measured synthesis is fast and the device is not under pressure.
/// Rebuffer recovery keeps its existing larger cushion.
public enum LivePlaybackPolicy {
    public static func startTarget(rtf: Double?, lead: Double, firstDelivery: Double?,
                                   firstAudio: Double, thermalPressure: Bool) -> Double {
        let conservative = min(1.8, max(0.85, lead * 0.65))
        guard let rtf, rtf.isFinite, rtf <= 0.65, rtf > 0,
              let firstDelivery, firstDelivery.isFinite, firstDelivery > 0,
              firstAudio >= 0.55, firstDelivery / firstAudio <= 0.65,
              !thermalPressure, lead <= 0.65 else { return conservative }
        // The observed callback duration is a lower bound on the work
        // needed for the next callback. Keep a bounded jitter allowance.
        return min(conservative, max(0.55, firstDelivery + 0.22, lead))
    }

    public static func sliceSeconds(first: Bool, buffered: Double, recovering: Bool) -> Double {
        if first || recovering || buffered < 1.0 { return 0.24 }
        return 0.65
    }
}

/// How the person is told about speed. Purely descriptive.
public enum VoiceSpeedClass: String, Sendable, Equatable {
    case unmeasured, realtime, slightlySlow, slow
    public init(rtf: Double?) {
        guard let rtf, rtf.isFinite else { self = .unmeasured; return }
        self = rtf <= 0.85 ? .realtime : (rtf <= 1.0 ? .slightlySlow : .slow)
    }
}

/// Retired voice engines (Kokoro, MOSS-TTS-Nano, Qwen3-TTS, Pocket-TTS) cleaned up automatically on launch.
public enum LegacyVoiceMigration {
    /// Voice ids of retired engines, mapped to the living lightweight sherpa-onnx voices.
    public static let mapping: [String: String] = [
        "moss-yunshu": "melo-zh-en", "moss-shuyao": "melo-zh-en",
        "moss-ajing": "melo-zh-en", "moss-laofu": "melo-zh-en",
        "vivian": "melo-zh-en", "serena": "melo-zh-en",
        "uncle_fu": "melo-zh-en", "dylan": "melo-zh-en", "eric": "melo-zh-en",
        "ryan": "melo-zh-en", "aiden": "melo-zh-en", "ono_anna": "melo-zh-en", "sohee": "melo-zh-en",
        "alba": "melo-zh-en", "cosette": "melo-zh-en", "eponine": "melo-zh-en",
        "fantine": "melo-zh-en", "jean": "melo-zh-en", "javert": "melo-zh-en", "marius": "melo-zh-en",
        "zf_001": "melo-zh-en", "zf_003": "melo-zh-en", "zf_017": "melo-zh-en",
        "zf_002": "melo-zh-en", "zf_008": "melo-zh-en", "zf_018": "melo-zh-en",
        "zm_010": "melo-zh-en", "zm_012": "melo-zh-en", "zm_011": "melo-zh-en", "zm_014": "melo-zh-en",
    ]
    /// Model-store artifacts that belonged to retired heavy engines (deleted automatically on launch to free ~2 GB).
    public static let artifactIDs: [String] = [
        "kokoro-82m-coreml",
        "moss-tts-nano-100m-coreml",
        "qwen3-tts-0.6b-4bit-mlx",
        "pocket-tts-mlx",
        "kokoro-voice-zf_002", "kokoro-voice-zf_008", "kokoro-voice-zf_017", "kokoro-voice-zf_018",
        "kokoro-voice-zm_010", "kokoro-voice-zm_011", "kokoro-voice-zm_012", "kokoro-voice-zm_014",
    ]
    /// Folder names (inside the voices store `models/` directory) used by retired engines.
    public static let directoryNames: [String] = [
        "kokoro-82m-coreml",
        "moss-tts-nano-100m-coreml",
        "qwen3-tts-0.6b-4bit-mlx",
        "pocket-tts-mlx",
    ]

    public static func isLegacy(_ id: String) -> Bool {
        id.hasPrefix("zf_") || id.hasPrefix("zm_") || id.hasPrefix("moss-") || mapping[id] != nil
    }

    /// The voice to use for a stored selection: itself when it is available, the mapped living voice for a retired id, otherwise the fallback.
    public static func resolve(stored: String?, available: [String], fallback: String) -> String {
        guard let stored, !stored.isEmpty else { return available.first ?? fallback }
        if available.contains(stored) { return stored }
        if let mapped = mapping[stored], available.contains(mapped) { return mapped }
        if isLegacy(stored) { return available.first ?? fallback }
        return available.first ?? fallback
    }
}

/// Fixed sentences used by the voice page preview, so every voice is judged on the same Chinese and English lines.
public enum VoicePreviewText {
    public static let chinese = "你好，我是 iTalk。今天下午三点半提醒你开会，记得提前出发哦。"
    public static let english = "If you prefer English, I can switch right away."
    public static var chunks: [String] { [chinese, english] }
}
