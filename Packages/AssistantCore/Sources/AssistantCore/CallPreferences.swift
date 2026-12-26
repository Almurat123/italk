import Foundation

// IT-1224-VOICE (SpeechCorrection.swift). These controls tune the existing call.
// They never enable a model, request camera access or change frame upload consent.
public enum CallPlayback {
    public static let feedbackKey = "italk.call.waitingSound"
    public static let speedRange = 0.75...1.5

    public static func speed(_ raw: Double) -> Double {
        guard raw.isFinite, raw > 0 else { return 1 }
        return min(speedRange.upperBound, max(speedRange.lowerBound, raw))
    }

    public static func rate(requested: Double, synthesizedAt: Double) -> Double {
        speed(requested) / speed(synthesizedAt)
    }

    public static func canSignal(phase: VoicePhase, active: Bool, alreadySpeaking: Bool, muted: Bool) -> Bool {
        phase == .thinking && active && !alreadySpeaking && !muted
    }
}

// IT-1225-PULSE (RareAIComponents.swift). Playback can be requested before a single
// sample is available. Presentation follows the current turn's events, never the request.
public extension VoicePhase {
    var showsProgress: Bool {
        switch self {
        case .preparing, .finalizing, .thinking, .synthesizing: true
        default: false
        }
    }

    func progressTitle(tool: String? = nil, inspectingFrame: Bool = false,
                       hasText: Bool = false, synthesizing: Bool = false) -> String? {
        guard showsProgress else { return nil }
        guard self == .thinking else { return label }
        if let tool, !tool.isEmpty { return tool.hasPrefix("正在") ? tool : "正在" + tool }
        if inspectingFrame { return "正在查看画面" }
        if synthesizing { return VoicePhase.synthesizing.label }
        if hasText { return "正在组织回答" }
        return label
    }
}

// IT-1224-CALL-CONTEXT (AgentRuntime/ContextManager.swift). Retry only this frame, without any saved quality setting.
public enum LiveFrameEncoding {
    public static let byteLimit = 900_000

    public static func encode(_ render: (_ longEdge: Int, _ quality: Double) -> Data?) -> Data? {
        for (edge, compression) in [(1280, 0.80), (1024, 0.72), (640, 0.62)] {
            if let bytes = render(edge, compression), !bytes.isEmpty, bytes.count <= byteLimit { return bytes }
        }
        return nil
    }
}
