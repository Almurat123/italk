import Foundation
import AgentRuntime
import MLX
#if os(iOS)
import Darwin
#endif


public enum CustomVoiceError: LocalizedError {
    case missing, unsupported, inactive, pressure, generation, tooLong, invalidPCM

    public var errorDescription: String? {
        switch self {
        case .missing: "语音模型校验未通过，请重新下载。"
        case .unsupported: "此设备无法运行当前语音模型。"
        case .inactive: "本地情感语音需要 iTalk 保持在前台。"
        case .pressure: "手机内存不足或温度过高，请稍后重试或切换轻量语音。"
        case .generation, .tooLong, .invalidPCM: "语音合成未完成，请缩短内容后重试。"
        }
    }
}

/// Qwen2 byte BPE. The compact checkpoint ships vocab.json and merges.txt, without tokenizer.json.
/// Control tokens are added by the caller as IDs and can never be inserted by the text being spoken.
private struct SpeechTokens {
    let ranks: [Data: Int]
    let pattern: NSRegularExpression

    init(folder: URL) throws {
        let data = try Data(contentsOf: folder.appendingPathComponent("vocab.json"))
        let vocab = try JSONDecoder().decode([String: Int].self, from: data)
        var bytes: [UInt32: UInt8] = [:]
        var extended: UInt32 = 256
        for byte in UInt8.min...UInt8.max {
            switch byte {
            case 33...126, 161...172, 174...255: bytes[UInt32(byte)] = byte
            default: bytes[extended] = byte; extended += 1
            }
        }
        var table = [Data: Int](minimumCapacity: vocab.count)
        for (word, rank) in vocab {
            let raw = word.unicodeScalars.compactMap { bytes[$0.value] }
            guard raw.count == word.unicodeScalars.count, rank >= 0, rank < 151643 else {
                throw CustomVoiceError.missing
            }
            table[Data(raw)] = rank
        }
        guard table.count == 151643 else { throw CustomVoiceError.missing }
        ranks = table
        pattern = try NSRegularExpression(pattern: #"(?i:'s|'t|'re|'ve|'m|'ll|'d)|[^\r\n\p{L}\p{N}]?\p{L}+|\p{N}| ?[^\s\p{L}\p{N}]+[\r\n]*|\s*[\r\n]+|\s+(?!\S)|\s+"#)
    }

    func encode(_ text: String) throws -> [Int] {
        var ids: [Int] = []
        for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            let token = (text as NSString).substring(with: match.range)
            var pieces = token.utf8.map { Data([$0]) }
            while pieces.count > 1 {
                var lowest = Int.max, position = 0
                for i in 1..<pieces.count {
                    if let rank = ranks[pieces[i - 1] + pieces[i]], rank < lowest {
                        lowest = rank; position = i
                    }
                }
                if lowest == Int.max { break }
                let right = pieces.remove(at: position)
                pieces[position - 1].append(right)
            }
            for piece in pieces {
                guard let id = ranks[piece] else { throw CustomVoiceError.missing }
                ids.append(id)
            }
        }
        return ids
    }
}

/// All mutable MLX state stays on the same actor. A cancelled stream stops between codec frames.
public actor CustomVoiceEngine {
    public static let id = ModelCatalog.customVoice17ID
    private let directory: URL
    private var verified = false
    private var state: (SpeechTokens, TTSTalker, TTSVocoder)?
    private static let speakers = ["q17-serena": 3066, "q17-vivian": 3065, "q17-uncle-fu": 3010]

    private let foreground: @Sendable () -> Bool
    public init(directory: URL, foreground: @escaping @Sendable () -> Bool) {
        self.directory = directory
        self.foreground = foreground
    }

    private static func checkResources(loading: Bool, foreground: Bool) throws {
        try Task.checkCancellation()
        guard foreground else { throw CustomVoiceError.inactive }
        #if targetEnvironment(simulator)
        throw CustomVoiceError.unsupported
        #elseif os(iOS)
        guard os_proc_available_memory() > (loading ? 2_550_000_000 : 400_000_000),
              ProcessInfo.processInfo.thermalState != .critical else { throw CustomVoiceError.pressure }
        #endif
    }

    public func load() throws {
        if state != nil { return }
        try Self.checkResources(loading: true, foreground: foreground())
        guard let artifact = ModelCatalog.speech.first(where: { $0.id == Self.id }) else {
            throw CustomVoiceError.missing
        }
        if !verified {
            for file in artifact.files {
                guard try ModelStore.sha256(of: directory.appendingPathComponent(file.name)) == file.sha256 else {
                    throw CustomVoiceError.missing
                }
            }
            verified = true
        }
        let tokenizer = try autoreleasepool { try SpeechTokens(folder: directory) }
        try Self.checkResources(loading: true, foreground: foreground())
        MLX.Memory.cacheLimit = 96 * 1024 * 1024
        state = try MLX.withError {
            let talker = try TTSTalker(bundleURL: directory)
            try Self.checkResources(loading: false, foreground: foreground())
            let decoder = try TTSVocoder(speechTokenizerURL: directory.appendingPathComponent("speech_tokenizer"))
            return (tokenizer, talker, decoder)
        }
        MLX.Memory.clearCache()
    }

    public func unload() {
        guard state != nil else { return }
        state = nil
        MLX.Memory.clearCache()
    }

    // IT-1225-PROSODY (AssistantCore/CallStream.swift). One continuing codec history across
    // punctuation. Only the causal waveform decoder is batched. A failed tail is never replayed.
    public func speak(_ text: String, voice: String, instruction: String,
                      yieldPCM: @Sendable ([Float]) throws -> Void) throws {
        try load()
        guard let (tokens, talker, vocoder) = state, let speaker = Self.speakers[voice] else {
            throw CustomVoiceError.missing
        }
        guard text.utf8.count <= 4096 else { throw CustomVoiceError.generation }
        let content = try tokens.encode(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !content.isEmpty else { return }
        let input = [151644, 77091, 198] + content + [151645, 198, 151644, 77091, 198]
        // IT-1225-PROSODY. A single direction applies to the utterance, never to individual packets.
        let direction = instruction.isEmpty ? nil : try [151644, 872, 198] + tokens.encode(instruction) + [151645, 198]
        try Self.checkResources(loading: false, foreground: foreground())
        vocoder.reset()
        defer { vocoder.reset(); MLX.Memory.clearCache() }
        try MLX.withError { errors in
            var session = TTSSession(talker: talker)
            session.speakerId = speaker
            session.languageId = text.unicodeScalars.contains(where: { $0.properties.isIdeographic }) ? 2055 : nil
            let prompt = try session.buildPrompt(textIds: input, instructIds: direction)
            // The decoder owns its sliding attention and convolution state across PCM packets.
            var pending = [[Int]]()
            func flush() throws {
                guard !pending.isEmpty else { return }
                try Self.checkResources(loading: false, foreground: foreground())
                let codes = MLXArray(pending.flatMap { $0.map(Int32.init) })
                    .reshaped([1, pending.count, 16]).transposed(0, 2, 1)
                let wave = vocoder.decode(codes)
                try errors.check()   // IT-1225-PROSODY. decode evaluates before returning.
                let samples = wave.asArray(Float.self)
                guard samples.count == pending.count * vocoder.totalUpsample,
                      samples.allSatisfy(\.isFinite) else { throw CustomVoiceError.invalidPCM }
                try Task.checkCancellation()
                guard foreground() else { throw CustomVoiceError.inactive }
                try yieldPCM(samples)
                pending.removeAll(keepingCapacity: true)
            }
            // 12.5 frames/s. Keep a hard time bound even if a checkpoint fails to emit EOS.
            let ceiling = min(1200, max(96, text.count * 6 + 40))
            let count = try session.generateSampled(prompt: prompt, errors: errors, maxTokens: ceiling) { frame in
                guard foreground() else { throw CustomVoiceError.inactive }
                pending.append(frame)
                if pending.count == 20 { try flush() }
            }
            guard count < ceiling else { throw CustomVoiceError.tooLong }
            guard count > 0 else { throw CustomVoiceError.generation }
            try flush()
            try Task.checkCancellation()
        }
    }
}
