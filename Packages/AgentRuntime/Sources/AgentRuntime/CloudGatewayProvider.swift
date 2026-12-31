import Foundation

// The paid iTalk cloud model as an ordinary `ModelProvider`: the same runner, skills, tools, permissions and journal as local models.
//
// One model step = one durable gateway task (docs/gateway-v2-api.md). The task runs on the gateway whether or not this phone stays
// connected; this provider is only a *reader* of its ordered event log. Dropped connections, network switches and phone calls are
// handled by reconnecting with the last applied sequence number, never by resubmitting. The idempotency key is the request id, which
// the runner derives from (run, step), so even a resubmission after the app was killed returns the existing task and replays its
// result instead of billing a second time. Tools always execute on the iPhone.
public final class CloudGatewayProvider: ModelProvider, @unchecked Sendable {
    public let descriptor: ModelDescriptor
    private let client: CloudClient
    private let modelId: String
    private let reasoningEffort: String
    /// How long a dropped connection may stay down before the step is parked as "waiting for network".
    private let outageLimit: TimeInterval

    public init(client: CloudClient, modelName: String, modelId: String, reasoningEffort: String = "none", contextWindow: Int = 128_000, vision: Bool = false,
                outageLimit: TimeInterval = 45) {
        self.client = client; self.modelId = modelId; self.reasoningEffort = reasoningEffort; self.outageLimit = outageLimit
        descriptor = ModelDescriptor(id: "italk-cloud/" + modelId, kind: .cloudGateway, displayName: modelName, capabilities: ProviderCapabilities(
            contextWindow: contextWindow, toolCalling: .native, structuredOutput: false, maxAutonomy: .fullAgent, worksOffline: false,
            sendsContentOffDevice: true, visionInput: vision))
    }

    public func prepare(progress: @Sendable (PreparationState) -> Void) async throws { progress(.ready) }
    public func unload() async {}

    /// ToolSpec → JSON Schema (strict: unknown properties rejected, like the on-device validator).
    public static func schema(_ spec: ToolSpec) -> JSONValue {
        var props: [String: JSONValue] = [:]
        for (k, p) in spec.parameters {
            var o: [String: JSONValue] = ["description": .string(p.description)]
            switch p.kind {
            case .array: o["type"] = .string("array"); o["items"] = .object([:])
            case .object: o["type"] = .string("object")
            default: o["type"] = .string(p.kind.rawValue)
            }
            if let e = p.enumValues { o["enum"] = .array(e.map(JSONValue.string)) }
            if let m = p.maxLength { o["maxLength"] = .number(Double(m)) }
            if let m = p.minimum { o["minimum"] = .number(m) }
            if let m = p.maximum { o["maximum"] = .number(m) }
            props[k] = .object(o)
        }
        return .object(["type": .string("object"), "properties": .object(props), "additionalProperties": .bool(false),
                        "required": .array(spec.parameters.filter(\.value.required).keys.sorted().map(JSONValue.string))])
    }

    static func taskBody(_ r: GenerationRequest, modelId: String, reasoningEffort: String) -> JSONValue {
        let messages: [JSONValue] = r.messages.map { m in
            var o: [String: JSONValue] = ["role": .string(m.role.rawValue), "text": .string(m.text)]
            if !m.toolCalls.isEmpty { o["toolCalls"] = .array(m.toolCalls.map { .object(["id": .string($0.id), "name": .string($0.name), "arguments": .string($0.arguments.compactString)]) }) }
            if let id = m.toolCallId { o["toolCallId"] = .string(id) }
            // Reasoning of earlier tool-call turns is replayed when the model produced it; history from another model simply has none.
            if m.role == .assistant, !m.toolCalls.isEmpty, let reasoning = m.reasoningContent { o["reasoningContent"] = .string(reasoning) }
            return .object(o)
        }
        // Only the newest user turn's images are sent (the person approved them for this turn).
        let images: [JSONValue] = (r.messages.last { $0.role == .user }?.images ?? []).prefix(3).compactMap { img in
            guard let d = try? Data(contentsOf: URL(fileURLWithPath: img.filePath)), d.count <= 900_000 else { return nil }
            return .object(["mimeType": .string("image/jpeg"), "data": .string(d.base64EncodedString())])
        }
        var o: [String: JSONValue] = ["model": .string(modelId), "messages": .array(messages),
            "tools": .array(r.tools.map { .object(["name": .string($0.name), "description": .string($0.description), "parameters": schema($0)]) }),
            "maxTokens": .number(Double(min(max(r.maxTokens, 1), 4000)))]
        if !images.isEmpty { o["images"] = .array(images) }
        if r.reasoning, ["low", "high", "max"].contains(reasoningEffort) { o["reasoningEffort"] = .string(reasoningEffort) }
        // requestId = "<runId>/<step>": groups the steps of one run on the gateway.
        let parts = r.requestId.split(separator: "/")
        if parts.count == 2, let step = Int(parts[1]) { o["runId"] = .string(String(parts[0])); o["step"] = .number(Double(step)) }
        return .object(o)
    }

    private static func providerError(_ e: CloudAPIError) -> ProviderError {
        e.isNetwork ? .network : .failed(e.code.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 95 }) ? e.code : "gateway_\(e.status)")
    }

    // Once a task ID is known, temporary HTTP failures on its event stream
    // must resume the same read, never submit another model generation.
    private static func canReconnectEventRead(_ e: CloudAPIError) -> Bool {
        e.isNetwork || [408, 425, 429, 500, 502, 503, 504].contains(e.status)
    }

    public func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> {
        let client = client, providerId = descriptor.id, outageLimit = outageLimit
        let body = Self.taskBody(request, modelId: modelId, reasoningEffort: reasoningEffort)
        let key = request.requestId.count >= 8 ? request.requestId : request.requestId + "-" + UUID().uuidString
        return AsyncThrowingStream { continuation in
            let box = TaskBox()
            let task = Task {
                var outageStart: Date?
                func backoff(_ n: Int) async throws {
                    if outageStart == nil { outageStart = Date() }
                    if Date().timeIntervalSince(outageStart!) > outageLimit { box.networkLoss = true; throw ProviderError.network }
                    try await Task.sleep(for: .milliseconds(min(8_000, 400 * (1 << min(n, 5)))))
                }
                do {
                    // 1. Submit (idempotent: a retry after a lost response returns the same task).
                    var attempt = 0
                    while box.id == nil {
                        do {
                            let (_, result) = try await client.json("POST", "v2/tasks", body: body, idempotencyKey: key)
                            guard let id = result["task"]?["id"]?.string else { throw ProviderError.failed("gateway_bad_response") }
                            box.id = id
                        } catch let e as CloudAPIError where e.isNetwork { attempt += 1; try await backoff(attempt) }
                        catch let e as CloudAPIError { throw Self.providerError(e) }
                    }
                    outageStart = nil
                    // 2. Read the event log from the cursor; reconnect from the last applied seq whenever the connection drops.
                    var cursor = 0, usage: Usage?, finish = FinishReason.stop, terminal: CloudEvent?
                    let started = Date(); var firstToken: Double?
                    attempt = 0
                    while terminal == nil {
                        try Task.checkCancellation()
                        do {
                            for try await event in client.events(taskId: box.id!, after: cursor) {
                                try Task.checkCancellation()
                                guard event.seq > cursor else { continue }
                                cursor = event.seq; outageStart = nil; attempt = 0
                                switch event.type {
                                case "delta": if let t = event.data["text"]?.string { if firstToken == nil { firstToken = Date().timeIntervalSince(started) }; continuation.yield(.textDelta(t)) }
                                case "reasoning": if let t = event.data["text"]?.string { continuation.yield(.reasoningDelta(t)) }
                                case "tool_call":
                                    guard let id = event.data["id"]?.string, let name = event.data["name"]?.string else { continue }
                                    continuation.yield(.toolCall(ToolCall(id: id, name: name, arguments: event.data["arguments"]?.string.flatMap { GenUIWireProtocol.argumentsFromProvider($0, name: name) } ?? .object([:]))))
                                case "usage":
                                    usage = Usage(promptTokens: Int(event.data["inputTokens"]?.number ?? 0), completionTokens: Int(event.data["outputTokens"]?.number ?? 0),
                                                  firstTokenLatency: firstToken, providerId: providerId)
                                case "completed": finish = FinishReason(rawValue: event.data["finishReason"]?.string ?? "stop") ?? .stop; terminal = event
                                case "failed", "cancelled": terminal = event
                                default: break
                                }
                                if terminal != nil { break }
                            }
                            if terminal == nil { attempt += 1; try await backoff(attempt) }          // closed without a terminal event: reconnect
                        } catch let e as CloudAPIError where Self.canReconnectEventRead(e) { attempt += 1; try await backoff(attempt) }
                        catch let e as CloudAPIError { throw Self.providerError(e) }
                    }
                    switch terminal!.type {
                    case "completed":
                        if let usage { continuation.yield(.usage(usage)) }
                        box.finished = true
                        continuation.yield(.completed(finish)); continuation.finish()
                    case "cancelled": box.finished = true; throw CancellationError()
                    default: box.finished = true; throw ProviderError.failed(terminal!.data["code"]?.string ?? "provider_error")
                    }
                } catch is CancellationError { continuation.finish(throwing: CancellationError()) }
                catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in
                task.cancel()
                // The reader went away on purpose (stop, barge-in, model switch): tell the gateway so it stops producing and billing.
                // A reader that merely lost its network does NOT cancel; the task keeps running and the next reader picks it up.
                if let id = box.id, !box.finished, !box.networkLoss { Task { _ = try? await client.json("POST", "v2/tasks/\(id)/cancel") } }
            }
        }
    }

    /// Mutable state shared between the reading task and its termination handler.
    private final class TaskBox: @unchecked Sendable {
        private let lock = NSLock()
        private var _id: String?, _finished = false, _networkLoss = false
        var id: String? { get { lock.withLock { _id } } set { lock.withLock { _id = newValue } } }
        var finished: Bool { get { lock.withLock { _finished } } set { lock.withLock { _finished = newValue } } }
        var networkLoss: Bool { get { lock.withLock { _networkLoss } } set { lock.withLock { _networkLoss = newValue } } }
    }
}

public enum DeepSeekOfficialCatalog {
    public static let flashVersion = "DeepSeek V4.1 Flash-1214"
    public static let contextWindow = 1_048_576
    public static let maximumOutput = 393_216
    public static func isFlash(_ id: String) -> Bool {
        ["deepseek-flash", "deepseek-v4-flash", "deepseek-v4-flash-vision-exp"].contains(id.lowercased())
    }
    public static func isKnown(_ id: String) -> Bool { isFlash(id) || id.lowercased() == "deepseek-v4-pro" }
    public static func displayName(_ id: String) -> String? {
        if isFlash(id) { return flashVersion }
        if id.lowercased() == "deepseek-v4-pro" { return "DeepSeek V4 Pro-0813" }
        return nil
    }
    public static func contextLimit(_ id: String, reported: Int?) -> Int? {
        if let reported, reported > 0 { return isKnown(id) ? min(reported, contextWindow) : reported }
        return isKnown(id) ? contextWindow : nil
    }
}

/// IT-1225-PRIVATE. A provider must recheck the current window grant before every upload.
/// A model's vision capability alone never authorizes forwarding a screenshot.
public protocol AuthorizedWindowProvider: ModelProvider {
    func canSendComputerScreen() async -> Bool
}

public final class DirectDeepSeekProvider: AuthorizedWindowProvider, @unchecked Sendable {
    public let descriptor: ModelDescriptor
    private let authorizeScreen: (@Sendable () async -> Bool)?
    public var supportsToolResultImages: Bool {
        authorizeScreen != nil && descriptor.capabilities.visionInput && DeepSeekOfficialCatalog.isFlash(modelId)
            && baseURL.scheme == "https" && baseURL.host == "api.deepseek.com"
            && baseURL.user == nil && baseURL.password == nil && (baseURL.port == nil || baseURL.port == 443)
    }
    public func canSendComputerScreen() async -> Bool {
        guard supportsToolResultImages, let authorizeScreen else { return false }
        return await authorizeScreen()
    }
    private let session: URLSession
    private let apiKey: String
    private let modelId: String
    private let reasoningEffort: String
    private let baseURL: URL
    private let reasoningMode: String
    private let maxOutputTokens: Int?

    // IT-1222-AUTO: verify the active route without exporting provider secrets.
    func ownsSearch(model: String, endpoint: URL, credential: String) -> Bool {
        modelId == model && baseURL == endpoint && apiKey == credential
    }

    // The official DeepSeek /models endpoint reports 393216 output tokens
    // for these models (384K). Use the reported cap if one was discovered;
    // otherwise use the documented fallback only on the official endpoint.
    // https://api-docs.deepseek.com/api/list-models/
    static func resolvedOutputLimit(modelId: String, baseURL: URL, reported: Int?, reasoningMode: String) -> Int {
        let documented = baseURL.host?.lowercased() == "api.deepseek.com" &&
            DeepSeekOfficialCatalog.isKnown(modelId) ? DeepSeekOfficialCatalog.maximumOutput : nil
        if let reported, reported > 0 { return min(reported, documented ?? reported) }
        if let documented { return documented }
        return ReasoningEffortPolicy.alwaysModes.contains(reasoningMode) || reasoningMode == "always" ? 16_384 : 4096
    }

    public init(
        apiKey: String,
        modelName: String = DeepSeekOfficialCatalog.flashVersion,
        modelId: String = "deepseek-flash",
        reasoningEffort: String = "none",
        baseURL: URL = URL(string: "https://api.deepseek.com")!,
        contextWindow: Int = 0,
        vision: Bool = true,
        reasoningMode: String = "unknown",
        maxOutputTokens: Int? = nil,
        session: URLSession = .shared,
        authorizeScreen: (@Sendable () async -> Bool)? = nil
    ) {
        self.authorizeScreen = authorizeScreen
        self.session = session
        self.apiKey = apiKey
        self.modelId = modelId
        self.reasoningEffort = reasoningEffort
        self.baseURL = baseURL
        self.reasoningMode = reasoningMode
        let outputLimit = Self.resolvedOutputLimit(modelId: modelId, baseURL: baseURL, reported: maxOutputTokens, reasoningMode: reasoningMode)
        self.maxOutputTokens = outputLimit
        var capabilities = ProviderCapabilities(
            contextWindow: contextWindow > 0 ? contextWindow :
                (baseURL.host?.lowercased() == "api.deepseek.com" ? DeepSeekOfficialCatalog.contextLimit(modelId, reported: nil) ?? 128_000 : 128_000),
            toolCalling: .native, structuredOutput: false, maxAutonomy: .fullAgent,
            worksOffline: false, sendsContentOffDevice: true, visionInput: vision)
        capabilities.maximumOutputTokens = outputLimit
        self.descriptor = ModelDescriptor(
            id: "italk-cloud/" + modelId,
            kind: .cloudGateway,
            displayName: modelName,
            capabilities: capabilities
        )
    }

    public func prepare(progress: @Sendable (PreparationState) -> Void) async throws {
        progress(.ready)
    }

    public func unload() async {}

    /// Build a single multimodal turn. Refuse missing/oversized images instead
    /// of accidentally asking the provider to guess from text alone.
    static func imageContent(for message: ModelMessage, supportsVision: Bool) throws -> [[String: Any]] {
        guard supportsVision else { throw ProviderError.failed("model_does_not_support_images") }
        var content: [[String: Any]] = [["type": "text", "text": message.text]]
        for image in message.images.prefix(3) {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: image.filePath)), !data.isEmpty,
                  data.count <= (message.role == .tool ? 1_250_000 : 900_000) else {
                throw ProviderError.failed("invalid_image_attachment")
            }
            // Use "auto" so multimodal providers (e.g. DeepSeek Vision) do not
            // force server-side 512x512 downscaling that loses fine scene detail.
            content.append(["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\(data.base64EncodedString())", "detail": message.role == .tool ? "original" : "auto"]])
        }
        return content
    }

    public func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> {
        let session = self.session
        let apiKey = self.apiKey
        let modelId = self.modelId
        let effort = self.reasoningEffort
        let baseURL = self.baseURL
        let providerId = self.descriptor.id
        let supportsVision = self.descriptor.capabilities.visionInput
        let reasoningMode = self.reasoningMode
        let maxOutputTokens = self.maxOutputTokens
        let isDeepSeek = baseURL.host == "api.deepseek.com"
        let alwaysThinkingModes: Set<String> = ["always", "moonshot_effort", "minimax_effort", "zhipu_effort", "qwen_always_effort"]
        let useThinking = alwaysThinkingModes.contains(reasoningMode) || (request.reasoning && effort != "none")

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard !apiKey.isEmpty else { throw ProviderError.failed("provider_not_configured") }
                    var chatMessages: [[String: Any]] = request.messages.map { m in
                        if m.role == .tool {
                            return [
                                "role": "tool",
                                "tool_call_id": m.toolCallId ?? "",
                                "content": m.text
                            ]
                        }
                        if m.role == .assistant, !m.toolCalls.isEmpty {
                            var obj: [String: Any] = [
                                "role": "assistant",
                                "content": m.text.isEmpty ? NSNull() : m.text,
                                "tool_calls": m.toolCalls.map { c in
                                    [
                                        "id": c.id,
                                        "type": "function",
                                        "function": [
                                            "name": c.name,
                                            "arguments": c.arguments.compactString
                                        ]
                                    ]
                                }
                            ]
                            if let reasoning = m.reasoningContent {
                                obj["reasoning_content"] = reasoning
                            }
                            return obj
                        }
                        return [
                            "role": m.role.rawValue,
                            "content": m.text
                        ]
                    }

                    if let index = request.messages.lastIndex(where: { $0.role == .user }), !request.messages[index].images.isEmpty {
                        // Multimodal services expect the question and its
                        // images in one message, not a second image-only turn.
                        chatMessages[index]["content"] = try Self.imageContent(for: request.messages[index], supportsVision: supportsVision)
                    }

                    // The Chat Completions API accepts image_url blocks in the
                    // original tool response. Never append a synthetic user turn.
                    let screenIndices = request.messages.indices.filter {
                        request.messages[$0].role == .tool && !request.messages[$0].images.isEmpty
                    }
                    if let index = screenIndices.first {
                        let message = request.messages[index]
                        guard screenIndices.count == 1, message.images.count == 1,
                              let id = message.toolCallId, !id.isEmpty,
                              request.messages[..<index].last(where: { $0.role != .tool })?.toolCalls.contains(where: {
                                  $0.id == id && AgentRunner.isWindowCapture($0)
                              }) == true, await self.canSendComputerScreen() else {
                            throw ProviderError.failed("screen_grant_revoked")
                        }
                        chatMessages[index]["content"] = try Self.imageContent(for: message, supportsVision: supportsVision)
                    }
                    var payload: [String: Any] = [
                        "model": modelId,
                        "messages": chatMessages,
                        "stream": true,
                        "stream_options": ["include_usage": true],
                        "max_tokens": min(max(request.maxTokens, 1), maxOutputTokens.flatMap { $0 > 0 ? $0 : nil } ?? (alwaysThinkingModes.contains(reasoningMode) ? 16_384 : 4096))
                    ]
                    let validEffort = ["minimal", "low", "medium", "high", "xhigh", "max"].contains(effort)
                    switch reasoningMode {
                    case "deepseek":
                        if isDeepSeek { payload["thinking"] = ["type": useThinking ? "enabled" : "disabled"] }
                        if useThinking, ["low", "high", "max"].contains(effort) { payload["reasoning_effort"] = effort }
                    case "moonshot_effort":
                        payload["reasoning_effort"] = ["low", "high", "max"].contains(effort) ? effort : "max"
                    case "minimax_effort":
                        payload["reasoning_effort"] = ["low", "medium", "high", "xhigh", "max"].contains(effort) ? effort : "max"
                    case "minimax_toggle":
                        if useThinking { payload["reasoning_effort"] = "high" }
                    case "zhipu_effort":
                        payload["thinking"] = ["type": "enabled"]
                        payload["reasoning_effort"] = ["low", "high", "max"].contains(effort) ? effort : "max"
                    case "zhipu_hybrid_effort":
                        payload["thinking"] = ["type": useThinking ? "enabled" : "disabled"]
                        if useThinking, validEffort { payload["reasoning_effort"] = effort }
                    case "zhipu", "moonshot_thinking":
                        payload["thinking"] = ["type": useThinking ? "enabled" : "disabled"]
                    case "qwen":
                        payload["enable_thinking"] = useThinking
                    case "qwen_effort":
                        payload["enable_thinking"] = useThinking
                        if useThinking, validEffort { payload["reasoning_effort"] = effort }
                    case "qwen_always_effort":
                        payload["enable_thinking"] = true
                        payload["reasoning_effort"] = ["low", "medium", "xhigh"].contains(effort) ? effort : "xhigh"
                    case "volcengine_effort":
                        payload["thinking"] = ["type": useThinking ? "enabled" : "disabled"]
                        if useThinking, validEffort { payload["reasoning_effort"] = effort }
                    default:
                        break
                    }
                    if !request.tools.isEmpty {
                        let toolsPayload: [[String: Any]] = request.tools.compactMap { spec in
                            let schemaJSON = CloudGatewayProvider.schema(spec).compactString
                            let paramsObj = (try? JSONSerialization.jsonObject(with: Data(schemaJSON.utf8))) ?? ["type": "object", "properties": [:]]
                            return [
                                "type": "function",
                                "function": [
                                    "name": spec.name,
                                    "description": spec.description,
                                    "parameters": paramsObj
                                ]
                            ]
                        }
                        payload["tools"] = toolsPayload
                    }

                    var urlRequest = URLRequest(url: baseURL.appending(path: "chat/completions"))
                    urlRequest.httpMethod = "POST"
                    urlRequest.timeoutInterval = 60
                    urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
                    urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    urlRequest.httpBody = try JSONSerialization.data(withJSONObject: payload)

                    let started = Date()
                    var firstToken: Double?
                    if !screenIndices.isEmpty, !(await self.canSendComputerScreen()) {
                        throw ProviderError.failed("screen_grant_revoked")
                    }
                    try Task.checkCancellation()
                    let (bytes, response) = try await session.bytes(for: urlRequest)
                    guard let http = response as? HTTPURLResponse else {
                        throw ProviderError.network
                    }
                    guard http.statusCode == 200 else {
                        if http.statusCode == 401 || http.statusCode == 403 { throw ProviderError.failed("provider_auth_invalid") }
                        if http.statusCode == 402 { throw ProviderError.failed("credit_insufficient") }
                        if http.statusCode == 429 { throw ProviderError.failed("rate_limit") }
                        throw ProviderError.failed("provider_request_failed")
                    }

                    struct PendingTool { var id = ""; var name = ""; var arguments = "" }
                    var pendingTools: [Int: PendingTool] = [:]
                    var finish: FinishReason = .stop
                    var reachedTerminal = false
                    var promptTokens = 0
                    var cacheHit:Int?,cacheMiss:Int?
                    var completionTokens = 0

                    for try await rawLine in bytes.lines {
                        try Task.checkCancellation()
                        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard line.hasPrefix("data:") else { continue }
                        let dataStr = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                        if dataStr.isEmpty { continue }
                        if dataStr == "[DONE]" { reachedTerminal = true; break }
                        guard let data = dataStr.data(using: .utf8),
                              let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }

                        if let choices = event["choices"] as? [[String: Any]], let choice = choices.first {
                            if let delta = choice["delta"] as? [String: Any] {
                                if let thought = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String), !thought.isEmpty {
                                    if firstToken == nil { firstToken = Date().timeIntervalSince(started) }
                                    continuation.yield(.reasoningDelta(thought))
                                }
                                if let text = delta["content"] as? String, !text.isEmpty {
                                    if firstToken == nil { firstToken = Date().timeIntervalSince(started) }
                                    continuation.yield(.textDelta(text))
                                }
                                if let toolCalls = delta["tool_calls"] as? [[String: Any]] {
                                    for tc in toolCalls {
                                        let idx = (tc["index"] as? Int) ?? 0
                                        var p = pendingTools[idx] ?? PendingTool()
                                        if let id = tc["id"] as? String, !id.isEmpty { p.id = id }
                                        if let fn = tc["function"] as? [String: Any] {
                                            if let n = fn["name"] as? String { p.name += n }
                                            if let a = fn["arguments"] as? String { p.arguments += a }
                                        }
                                        pendingTools[idx] = p
                                    }
                                }
                            }
                            if let reason = choice["finish_reason"] as? String {
                                reachedTerminal = true
                                finish = reason == "tool_calls" ? .toolCalls : (reason == "length" ? .length : .stop)
                            }
                        }
                        if let usageObj = event["usage"] as? [String: Any] {
                            if let hit=usageObj["prompt_cache_hit_tokens"] as? Int,hit>=0 {cacheHit=hit}
                            if let miss=usageObj["prompt_cache_miss_tokens"] as? Int,miss>=0 {cacheMiss=miss}
                            promptTokens = (usageObj["prompt_tokens"] as? Int) ?? (usageObj["input_tokens"] as? Int) ?? promptTokens
                            completionTokens = (usageObj["completion_tokens"] as? Int) ?? (usageObj["output_tokens"] as? Int) ?? completionTokens
                        }
                    }

                    guard reachedTerminal else { throw ProviderError.failed("provider_incomplete") }
                    let calls: [ToolCall] = try pendingTools.keys.sorted().map { idx in
                        guard let p = pendingTools[idx], !p.id.isEmpty, !p.name.isEmpty,
                              let args = GenUIWireProtocol.argumentsFromProvider(p.arguments.isEmpty ? "{}" : p.arguments, name: p.name) else { throw ProviderError.failed("provider_incomplete") }
                        return ToolCall(id: p.id, name: p.name, arguments: args)
                    }
                    if !calls.isEmpty { finish = .toolCalls }
                    for call in calls { continuation.yield(.toolCall(call)) }

                    var measured=Usage(
                        promptTokens: promptTokens,
                        completionTokens: completionTokens,
                        firstTokenLatency: firstToken,
                        providerId: providerId
                    )
                    measured.promptCacheHitTokens=cacheHit
                    measured.promptCacheMissTokens=cacheMiss
                    continuation.yield(.usage(measured))
                    continuation.yield(.completed(finish))
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: CancellationError())
                } catch let e as URLError {
                    let isNet = [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost, .dataNotAllowed].contains(e.code)
                    continuation.finish(throwing: isNet ? ProviderError.network : ProviderError.failed("provider_request_failed"))
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
