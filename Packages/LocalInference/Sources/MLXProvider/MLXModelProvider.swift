import Foundation
import AgentRuntime
import MLX
import MLXLLM
import MLXVLM
import MLXLMCommon
import MLXGuidedGeneration
import Tokenizers

/// Runs a downloaded MLX model on the GPU through the shared `ModelProvider` contract.
/// Weights come from `ModelStore` (hash-verified); this type never touches the network.
public final class MLXModelProvider: ModelProvider, @unchecked Sendable {
    public let descriptor: ModelDescriptor
    // Actual tool-role image inference was verified on the installed Mac
    // Qwen3-VL model. Other models retain their existing vision path until
    // they pass the same probe on their target platform.
    public var supportsToolResultImages: Bool {
        #if os(macOS)
        return vision && descriptor.id == "qwen3-vl-8b-instruct-4bit"
        #else
        return false
        #endif
    }
    private let directory: URL
    private let engine = Engine()
    private let enableThinking: Bool
    private let vision: Bool
    private let diagnostic: (@Sendable (String) -> Void)?

    /// `vision`: load through MLX's VLM factory (Qwen3.5 artifacts ship the vision tower). Text-only otherwise.
    public init(artifact: ModelArtifact, directory: URL, vision: Bool = true, enableThinking: Bool = false, diagnostic: (@Sendable (String) -> Void)? = nil) {
        self.vision = vision
        self.diagnostic = diagnostic
        self.directory = directory
        self.enableThinking = enableThinking
        descriptor = ModelDescriptor(
            id: artifact.id, kind: .localDownloaded, displayName: artifact.displayName,
            capabilities: ProviderCapabilities(
                contextWindow: artifact.contextTokens, streaming: true,
                // Qwen-style tool calls are parsed natively, but reliability is unmeasured: declare "constrained"
                // and let `maxAutonomy` (from benchmarks) decide how much the runner trusts it.
                toolCalling: .constrained, structuredOutput: false, maxAutonomy: artifact.maxAutonomy,
                worksOffline: true, sendsContentOffDevice: false, estimatedResidentBytes: artifact.residentBytes, visionInput: vision,
                // All providers share the same full capability directory; main-model selection only.
                skillSelection: .native))
    }

    public func prepare(progress: @Sendable (PreparationState) -> Void) async throws {
        if await engine.isLoaded { progress(.ready); return }
        progress(.loading(fraction: nil))
        do { try await engine.load(directory: directory, vision: vision) }
        catch { progress(.failed("\(error)")); throw ProviderError.failed("model load failed") }
        progress(.ready)
    }

    public func unload() async { await engine.unload() }

    public var toolCallProtocolHint: String? {
        // Qwen3.5 uses the XML function dialect in its native chat template.
        // Do not ask this model to invent a function envelope from a bare JSON example.
        guard descriptor.id.lowercased().contains("qwen3.5") || descriptor.id.lowercased().contains("qwen3-5") else { return nil }
        return "工具调用必须输出完整原生 XML：<tool_call><function=invoke_tool><parameter=name>目录中的真实工具名</parameter><parameter=arguments>{}</parameter></function></tool_call>。替换工具名和 JSON 对象参数，保留所有结束标签；不要输出 Markdown 围栏、函数伪代码或工具说明。直接调用时使用相同 XML 格式，每个参数单独一对 parameter 标签。"
    }

    public var toolProtocolRepairHint: String? { GuidedToolProposal.hint }

    /// The exact prompt size of `request` for this model: its tokenizer and chat template (tool schemas and images included), without generating.
    public func promptTokenCount(_ request: GenerationRequest) async -> Int? {
        try? await engine.countPromptTokens(request: request, thinking: enableThinking || request.reasoning)
    }
    /// Generations still holding the GPU. Zero after a cancelled stream means the engine really stopped.
    public var activeGenerations: Int { get async { await engine.active } }

    public func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> {
        let thinking = enableThinking || request.reasoning, id = descriptor.id
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard await engine.isLoaded else { throw ProviderError.notPrepared }
                    var parser = ToolCallTextParser(idPrefix: request.requestId)
                    // Thinking mode opens the reasoning block inside the prompt, so output starts inside it.
                    var think = ReasoningTextParser(startsInside: thinking)
                    let started = ContinuousClock.now
                    var firstToken: Double?
                    var sawToolCall = false
                    var info: GenerateCompletionInfo?
                    await engine.begin(); defer { Task { await engine.end() } }
                    if request.toolProtocolRepair, !request.tools.isEmpty {
                        // A new constrained generation, not a repair of rejected
                        // bytes. Only the fully validated proposal leaves the engine.
                        let events = try await engine.guidedToolProposal(request: request, thinking: thinking, contextWindow: descriptor.capabilities.contextWindow, providerID: id)
                        try Task.checkCancellation()
                        for event in events { continuation.yield(event) }
                        continuation.finish()
                        return
                    }
                    let stream = try await engine.stream(request: request, thinking: thinking, contextWindow: descriptor.capabilities.contextWindow)
                    for await part in stream {
                        try Task.checkCancellation()
                        switch part {
                        case .chunk(let s):
                            if firstToken == nil { firstToken = (ContinuousClock.now - started).seconds }
                            let split = think.feed(s)
                            if !split.reasoning.isEmpty { continuation.yield(.reasoningDelta(split.reasoning)) }
                            let out = parser.feed(split.text)
                            if !out.text.isEmpty { continuation.yield(.textDelta(out.text)) }
                            for c in out.calls { sawToolCall = true; continuation.yield(.toolCall(c)) }
                            if out.malformed > 0 { continuation.yield(.toolRejected(name: nil, reason: "text_envelope_malformed")) }
                        case .toolCall(let call):
                            sawToolCall = true
                            guard let args = Self.convert(call.function.arguments) else {
                                continuation.yield(.toolRejected(name: call.function.name, reason: "argument_conversion_failed"))
                                continue
                            }
                            continuation.yield(.toolCall(ToolCall(id: call.id ?? "\(request.requestId)-n\(call.function.name)", name: call.function.name, arguments: args)))
                        case .rejectedToolCall(let r):
                            diagnostic?("rejected tool call: \(r.reason)")
                            // A rejected XML/JSON payload is not a valid proposal. In particular,
                            // never manufacture empty arguments from an unparsed or truncated preview.
                            continuation.yield(.toolRejected(name: r.toolName, reason: r.reason.rawValue))
                        case .info(let i): info = i
                        }
                    }
                    let rest = think.finish()
                    if !rest.reasoning.isEmpty { continuation.yield(.reasoningDelta(rest.reasoning)) }
                    let more = parser.feed(rest.text)
                    for c in more.calls { sawToolCall = true; continuation.yield(.toolCall(c)) }
                    let tail = parser.finish()
                    if more.malformed + tail.malformed > 0 { continuation.yield(.toolRejected(name: nil, reason: "incomplete_or_malformed")) }
                    if !more.text.isEmpty { continuation.yield(.textDelta(more.text)) }
                    if !tail.text.isEmpty { continuation.yield(.textDelta(tail.text)) }
                    try Task.checkCancellation()
                    guard let info else { throw ProviderError.incompleteStream }
                    continuation.yield(.usage(Usage(promptTokens: info.promptTokenCount, completionTokens: info.generationTokenCount,
                                                    firstTokenLatency: firstToken, tokensPerSecond: info.tokensPerSecond, providerId: id)))
                    continuation.yield(.completed(sawToolCall ? .toolCalls : (info.stopReason == .length ? .length : .stop)))
                    continuation.finish()
                } catch is CancellationError { continuation.finish(throwing: ProviderError.cancelled) }
                catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func convert(_ args: [String: MLXLMCommon.JSONValue]) -> AgentRuntime.JSONValue? {
        guard let data = try? JSONEncoder().encode(args), let v = try? JSONDecoder().decode(AgentRuntime.JSONValue.self, from: data), v.object != nil else { return nil }
        return v
    }

    static func schema(_ spec: AgentRuntime.ToolSpec) -> [String: any Sendable] {
        var props: [String: any Sendable] = [:]
        for (k, p) in spec.parameters {
            var d: [String: any Sendable] = ["type": p.kind.rawValue, "description": p.description]
            if let e = p.enumValues { d["enum"] = e }
            props[k] = d
        }
        let required: [String] = spec.parameters.filter(\.value.required).keys.sorted()
        var parameters: [String: any Sendable] = ["type": "object", "properties": props, "required": required]
        // The generic envelope must have exactly its declared outer fields.
        // Its arguments object remains open; the target tool validates it.
        if ["invoke_tool", "describe_tool"].contains(spec.name) { parameters["additionalProperties"] = false }
        let fn: [String: any Sendable] = ["name": spec.name, "description": spec.description, "parameters": parameters]
        return ["type": "function", "function": fn]
    }

    static func generationParameters(_ request: GenerationRequest) -> GenerateParameters {
        // Keep ordinary chat's measured repetition protection. For a fresh,
        // bounded protocol repair, do not penalize repeated structural tags.
        let deterministic = (request.temperature == 0 && request.maxTokens <= 32) || request.toolProtocolRepair
        return GenerateParameters(maxTokens: request.maxTokens,
            temperature: deterministic ? 0 : max(Float(request.temperature), 0.35),
            topP: deterministic ? 1.0 : 0.9,
            repetitionPenalty: deterministic ? nil : 1.15, repetitionContextSize: 64,
            toolCallPolicy: .init(recovery: .conservative, validation: request.toolProtocolRepair ? .strict : .permissive))
    }

    /// Serializes model access and owns the weights' lifetime.
    actor Engine {
        private var container: ModelContainer?
        var isLoaded: Bool { container != nil }
        private(set) var active = 0
        func begin() { active += 1 }
        func end() { active -= 1 }

        func load(directory: URL, vision: Bool) async throws {
            // MLX keeps freed GPU buffers in a cache that is unbounded by default; on iPhone that cache alone can push the
            // app over its memory limit after a vision turn. 128 MB keeps reuse benefits without the spike.
            MLX.Memory.cacheLimit = 128 * 1024 * 1024
            container = vision
                ? try await VLMModelFactory.shared.loadContainer(from: directory, using: TransformersTokenizerLoader())
                : try await LLMModelFactory.shared.loadContainer(from: directory, using: TransformersTokenizerLoader())
        }
        func unload() { container = nil; MLX.Memory.clearCache() }

        /// What the model is really sent: chat messages and tool schemas through the model's own chat template and tokenizer.
        private static func userInput(_ request: GenerationRequest, thinking: Bool, tools: [[String: any Sendable]]?) -> UserInput {
            let messages: [Chat.Message] = request.messages.map { m in
                switch m.role {
                case .system: .system(m.text)
                case .user: .user(m.text, images: m.images.map { .url(URL(fileURLWithPath: $0.filePath)) })
                case .assistant: .assistant(m.text, toolCalls: m.toolCalls.isEmpty ? nil : m.toolCalls.map {
                    MLXLMCommon.ToolCall(function: .init(name: $0.name, arguments: ($0.arguments.object ?? [:]).mapValues { MLXProvider.toMLX($0) }), id: $0.id) })
                case .tool:
                    Chat.Message(role: .tool, content: m.text,
                                 images: m.images.map { .url(URL(fileURLWithPath: $0.filePath)) },
                                 tool: m.toolCallId.map { .result(id: $0) })
                }
            }
            // Resize inside the processor too (defence in depth): bounds vision tokens, latency and peak memory.
            return UserInput(chat: messages, processing: .init(maxPixels: VisionLimits.maxPixels), tools: tools, additionalContext: ["enable_thinking": thinking])
        }

        func stream(request: GenerationRequest, thinking: Bool, contextWindow: Int) async throws -> AsyncStream<Generation> {
            guard let container else { throw ProviderError.notPrepared }
            let tools = request.tools.isEmpty ? nil : request.tools.map { MLXModelProvider.schema($0) }
            let params = MLXModelProvider.generationParameters(request)
            return try await container.perform { context in
                let input = Engine.userInput(request, thinking: thinking, tools: tools)
                let prepared = try await context.processor.prepare(input: input)
                // Normal Agent requests use run UUID / step. Report an actual size mismatch to the
                // runner's reactive compaction path before generation (no tool action has happened).
                let parts = request.requestId.split(separator: "/")
                if parts.count == 2, UUID(uuidString: String(parts[0])) != nil, Int(parts[1]) != nil,
                   prepared.text.tokens.size + request.maxTokens > contextWindow {
                    throw ProviderError.failed("context_length_exceeded")
                }
                return try MLXLMCommon.generate(input: prepared, parameters: params, context: context, tools: tools)
            }
        }

        func guidedToolProposal(request: GenerationRequest, thinking: Bool, contextWindow: Int, providerID: String) async throws -> [GenerationEvent] {
            guard let container else { throw ProviderError.notPrepared }
            let tools = request.tools.map { MLXModelProvider.schema($0) }
            return try await container.perform { context in
                let input = Engine.userInput(request, thinking: thinking, tools: tools)
                let prepared = try await context.processor.prepare(input: input)
                guard prepared.text.tokens.size + request.maxTokens <= contextWindow else { throw ProviderError.failed("context_length_exceeded") }
                try Task.checkCancellation()
                let started = ContinuousClock.now
                let vocabulary = TokenizerVocabExtractor.extractForGrammar(from: context.tokenizer)
                guard let eos = context.tokenizer.eosTokenId, vocabulary.vocab.indices.contains(eos) else {
                    return [.toolRejected(name: nil, reason: "guided_setup_failed"), .completed(.stop)]
                }
                let constraint: GrammarConstraint
                do {
                    let tokenizer = try GrammarTokenizer(vocab: vocabulary.vocab, vocabType: vocabulary.vocabType, eosTokenId: Int32(eos))
                    constraint = try GrammarConstraint(tokenizer: tokenizer, jsonSchema: GuidedToolProposal.schema(request.tools))
                } catch {
                    return [.toolRejected(name: nil, reason: "guided_setup_failed"), .completed(.stop)]
                }
                let mask = GuidedToolMask(constraint: constraint, vocabularySize: vocabulary.vocab.count, eos: eos)
                let components = GenerationComponents().appendingLogitProcessor { mask }
                var iterator = try TokenIterator(input: prepared, model: context.model, parameters: MLXModelProvider.generationParameters(request), components: components)
                var tokens: [Int] = []
                var firstToken: Double?
                var reachedEOS = false
                while tokens.count < request.maxTokens {
                    try Task.checkCancellation()
                    guard !mask.failed, let token = iterator.next(), !mask.failed else { break }
                    if firstToken == nil { firstToken = (ContinuousClock.now - started).seconds }
                    if token == eos { reachedEOS = true; break }
                    tokens.append(token)
                }
                try Task.checkCancellation()
                let event: GenerationEvent
                if mask.failed { event = .toolRejected(name: nil, reason: "guided_mask_failed") }
                else if !reachedEOS { event = .toolRejected(name: nil, reason: "guided_incomplete") }
                else {
                    event = GuidedToolProposal.validated(context.tokenizer.decode(tokenIds: tokens), specs: request.tools, id: "\(request.requestId)-guided")
                }
                let elapsed = max(0.001, (ContinuousClock.now - started).seconds)
                let usage = Usage(promptTokens: prepared.text.tokens.size, completionTokens: tokens.count, firstTokenLatency: firstToken, tokensPerSecond: Double(tokens.count) / elapsed, providerId: providerID)
                if case .toolCall = event { return [event, .usage(usage), .completed(.toolCalls)] }
                return [event, .usage(usage), .completed(reachedEOS ? .stop : .length)]
            }
        }

        /// Tokenizes the request exactly as `stream` would, without running the model.
        func countPromptTokens(request: GenerationRequest, thinking: Bool) async throws -> Int {
            guard let container else { throw ProviderError.notPrepared }
            let tools = request.tools.isEmpty ? nil : request.tools.map { MLXModelProvider.schema($0) }
            return try await container.perform { context in
                let input = Engine.userInput(request, thinking: thinking, tools: tools)
                return try await context.processor.prepare(input: input).text.tokens.size
            }
        }
    }
}

enum MLXProvider {
    static func toMLX(_ v: AgentRuntime.JSONValue) -> MLXLMCommon.JSONValue {
        guard let data = try? JSONEncoder().encode(v), let out = try? JSONDecoder().decode(MLXLMCommon.JSONValue.self, from: data) else { return .null }
        return out
    }
}

extension Duration { var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 } }
