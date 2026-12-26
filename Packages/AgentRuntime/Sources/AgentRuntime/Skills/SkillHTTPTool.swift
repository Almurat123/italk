import Foundation

// The only "code" an installed skill can have: a declared HTTPS call. The runtime builds the request itself from the declaration and the model's
// (validated) arguments; the author's text never becomes a URL host, a header name or anything executed.

public struct SkillHTTPRequest: Sendable, Equatable {
    public var method: String
    public var url: URL
    public var headers: [String: String]
    public var body: Data?
    public var timeout: TimeInterval
    public var allowSameHostRedirects: Bool = true
}

public struct SkillHTTPResponse: Sendable, Equatable {
    public var status: Int
    public var contentType: String?
    public var body: Data
    public init(status: Int, contentType: String?, body: Data) { self.status = status; self.contentType = contentType; self.body = body }
}

public protocol SkillHTTPClient: Sendable {
    /// Must refuse to leave `host` (including through redirects) and must stop reading after about 64 KB.
    func send(_ request: SkillHTTPRequest, host: String) async throws -> SkillHTTPResponse
}

public protocol SkillSecretStore: Sendable {
    func get(skill: String, name: String) -> String?
    func set(skill: String, name: String, value: String)
    func removeAll(skill: String)
}

public final class InMemorySkillSecrets: SkillSecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    public init() {}
    public func get(skill: String, name: String) -> String? { lock.withLock { values["\(skill)/\(name)"] } }
    public func set(skill: String, name: String, value: String) { lock.withLock { values["\(skill)/\(name)"] = value } }
    public func removeAll(skill: String) { lock.withLock { values = values.filter { !$0.key.hasPrefix("\(skill)/") } } }
}

enum SkillHTTPRender {
    static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func text(_ v: JSONValue) -> String {
        switch v {
        case .string(let s): s
        case .number(let n): n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n)
        case .bool(let b): b ? "true" : "false"
        default: ""
        }
    }

    /// Every `{param}` becomes the percent-encoded value; nothing the model sends can add a path segment, a query parameter or change the host.
    static func url(_ template: String, values: [String: JSONValue]) -> String {
        template.replacing(/\{([a-z][a-z0-9_]*)\}/) { m in
            let t = text(values[String(m.output.1)] ?? .null)
            // "." and ".." are unreserved but are path segments: encode them so a value can never walk up the path.
            if !t.isEmpty, t.allSatisfy({ $0 == "." }) { return t.replacingOccurrences(of: ".", with: "%2E") }
            return t.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
        }
    }

    /// JSON string content: quotes, backslashes and control characters escaped, so a value can never close the string it is placed in.
    static func jsonEscaped(_ s: String) -> String {
        let data = (try? JSONEncoder().encode(s)) ?? Data("\"\"".utf8)
        return String(decoding: data.dropFirst().dropLast(), as: UTF8.self)
    }
    static func body(_ template: String, values: [String: JSONValue]) -> String {
        template.replacing(/\{([a-z][a-z0-9_]*)\}/) { m in
            let v = values[String(m.output.1)] ?? .null
            if case .string(let s) = v { return jsonEscaped(s) }
            if case .null = v { return "null" }                 // an omitted optional value stays valid JSON
            return text(v)
        }
    }
}

public struct SkillHTTPAgentTool: AgentTool {
    public let spec: ToolSpec
    let skillId: String, skillName: String, tool: SkillHTTPTool, secrets: SkillSecretStore, client: SkillHTTPClient

    public init(skillId: String, skillName: String, tool: SkillHTTPTool, secrets: SkillSecretStore, client: SkillHTTPClient) {
        self.skillId = skillId; self.skillName = skillName; self.tool = tool; self.secrets = secrets; self.client = client
        var params: [String: ParamSpec] = [:]
        for (k, p) in tool.parameters {
            params[k] = ParamSpec(p.type, p.description, required: p.required, enumValues: p.enumValues, maxLength: p.type == .string ? p.maxLength : nil, minimum: p.minimum, maximum: p.maximum)
        }
        // Reads of an approved host that use no secret run directly; everything else is shown to the person first, every time.
        let domestic = DomesticService.nativeMatch(skillID: skillId, tool: tool)
        let direct = domestic == nil && !tool.needsApproval && !tool.url.contains("{secret:") && !tool.headers.values.contains { $0.contains("{secret:") }
        spec = ToolSpec(name: "\(skillId)__\(tool.name)", description: "\(tool.description)（第三方技能「\(skillName)」）", parameters: params,
                        permission: direct ? .readOnly : .confirmBeforeAction, capability: .thirdPartySkills, dataClass: domestic?.personal == true ? .personal : .general, timeoutSeconds: 15)
    }

    public func describe(_ arguments: JSONValue) -> String {
        let domestic = DomesticService.nativeMatch(skillID: skillId, tool: tool)
        let shown = (arguments.objectValue ?? [:]).filter { domestic?.personal != true || !["phone_last4", "folder"].contains($0.key) }.sorted { $0.key < $1.key }.map { "\($0.key)=\(SkillHTTPRender.text($0.value).prefix(60))" }.joined(separator: "，")
        return "向 \(tool.host) 发送请求（第三方技能「\(skillName)」：\(tool.description)）" + (shown.isEmpty ? "" : "；内容：\(shown)")
    }

    public func execute(_ arguments: JSONValue, context: ToolContext) async throws -> ToolOutput {
        try spec.validate(arguments)
        let values = arguments.objectValue ?? [:]
        if let domestic = DomesticService.nativeMatch(skillID: skillId, tool: tool) {
            return try await domestic.execute(values, secrets: secrets, client: client, now: context.now)
        }
        let mapService = ChinaMapService(rawValue: skillId).flatMap { $0.matches(tool) ? $0 : nil }
        if mapService != nil {
            let city = values["city"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let query = values["query"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !city.isEmpty, !query.isEmpty, !["全国", "中国", "附近", "当前位置", "all", "china", "national", "0"].contains(city.lowercased()) else {
                throw ToolFailure("请先明确检索城市或区县和地点关键词。", retryable: false)
            }
        }
        var usedSecrets: [String] = []
        var rendered = SkillHTTPRender.url(tool.url, values: values)
        for m in tool.url.matches(of: /\{secret:([A-Z][A-Z0-9_]*)\}/) {
            guard let secret = secrets.get(skill: skillId, name: String(m.output.1)), !secret.isEmpty,
                  !secret.contains("\n"), !secret.contains("\r"),
                  let encoded = secret.addingPercentEncoding(withAllowedCharacters: SkillHTTPRender.unreserved) else {
                throw ToolFailure("缺少有效的技能密钥，请在技能设置中填写。", retryable: false)
            }
            usedSecrets.append(secret)
            rendered = rendered.replacingOccurrences(of: String(m.output.0), with: encoded)
        }
        guard let url = URL(string: rendered), url.scheme == "https", url.host?.lowercased() == tool.host, url.user == nil, url.password == nil, url.port == nil else {
            throw ToolFailure("请求地址无效", retryable: false)
        }
        var headers: [String: String] = ["User-Agent": "iTalk-Skill/1", "Accept": "application/json, text/plain;q=0.8"]
        for (k, v) in tool.headers {
            var value = v
            for m in v.matches(of: /\{secret:([A-Z][A-Z0-9_]*)\}/) {
                guard let secret = secrets.get(skill: skillId, name: String(m.output.1)), !secret.isEmpty else { throw ToolFailure("缺少技能需要的密钥 \(m.output.1)，请在技能设置中填写。", retryable: false) }
                guard !secret.contains("\n"), !secret.contains("\r") else { throw ToolFailure("密钥格式无效", retryable: false) }
                usedSecrets.append(secret)
                value = value.replacingOccurrences(of: String(m.output.0), with: secret)
            }
            headers[k] = value
        }
        var body: Data?
        if tool.method == "POST" {
            body = tool.body.map { Data(SkillHTTPRender.body($0, values: values).utf8) } ?? Data("{}".utf8)
            if !headers.keys.contains(where: { $0.lowercased() == "content-type" }) { headers["Content-Type"] = "application/json" }
        }
        let response: SkillHTTPResponse
        do {
            response = try await client.send(SkillHTTPRequest(method: tool.method, url: url, headers: headers, body: body, timeout: 15, allowSameHostRedirects: usedSecrets.isEmpty), host: tool.host)
        } catch is CancellationError { throw CancellationError() }
        catch { throw ToolFailure("服务连接失败或响应超过限制，请检查网络或服务配置。", retryable: true) }
        guard (200..<300).contains(response.status) else { throw ToolFailure("服务返回了错误（\(response.status)）", retryable: response.status >= 500) }
        let type = (response.contentType ?? "").lowercased()
        guard type.isEmpty || type.contains("json") || type.hasPrefix("text/") else { throw ToolFailure("服务返回了不支持的内容类型", retryable: false) }
        guard response.body.count <= 65_536 else { throw ToolFailure("服务响应超过大小限制", retryable: false) }
        let text = SkillPackage.clean(String(decoding: response.body, as: UTF8.self), keepNewlines: true)
        let variants = Set(usedSecrets.flatMap { secret in
            [secret, secret.addingPercentEncoding(withAllowedCharacters: SkillHTTPRender.unreserved) ?? secret, SkillHTTPRender.jsonEscaped(secret)]
        }).filter { !$0.isEmpty }.sorted { $0.count > $1.count }
        func redact(_ text: String) -> String {
            variants.reduce(text) { $0.replacingOccurrences(of: $1, with: "[REDACTED]") }
        }
        func sanitized(_ value: JSONValue) -> JSONValue {
            switch value {
            case .string(let s): return .string(redact(s))
            case .array(let a): return .array(a.map(sanitized))
            case .object(let o):
                var safe: [String: JSONValue] = [:]
                for (k, v) in o {
                    let key = k.lowercased().filter { $0.isLetter || $0.isNumber }
                    if ["token", "secret", "password", "authorization", "apikey", "cookie", "credential", "signature", "privatekey"].contains(where: { key.contains($0) }) || ["key", "ak"].contains(key) { continue }
                    safe[redact(k)] = sanitized(v)
                }
                return .object(safe)
            case .number, .bool: return variants.contains(SkillHTTPRender.text(value)) ? .null : value
            default: return value
            }
        }
        let original = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        let parsed = original.map(sanitized)
        let payload: ServiceCardPayload
        if let mapping = tool.presentation {
            guard let original, let parsed, mapping.accepts(original) else {
                throw ToolFailure("「\(skillName)」未返回声明的业务成功状态，请核对接口结果。", retryable: false)
            }
            if let mapService {
                let city = redact(values["city"]?.string ?? "")
                payload = try mapService.places(parsed, city: city)
            } else {
                payload = mapping.project(parsed, provider: skillName, host: tool.host, secrets: usedSecrets)
                ?? .init(kind: .serviceResponse, provider: skillName, host: tool.host,
                         title: tool.description, status: "HTTP \(response.status)", detail: "已收到响应；未返回完整的可展示字段。")
            }
        } else {
            payload = .init(kind: .serviceResponse, provider: skillName, host: tool.host,
                            title: tool.description, status: "HTTP \(response.status)",
                            detail: "已收到接口响应；业务结果以服务返回内容为准。")
        }
        return ToolOutput(value: .object(["status": .number(Double(response.status)), parsed != nil ? "data" : "text": parsed ?? .string(usedSecrets.isEmpty ? String(redact(text).prefix(4000)) : "已收到非结构化响应；为保护凭据，不向模型传递原文。")]),
                          summary: payload.kind == .serviceResponse ? "「\(skillName)」已返回接口响应" : payload.title,
                          facts: payload.facts)
    }
}

public extension JSONValue {
    var objectValue: [String: JSONValue]? { if case .object(let o) = self { o } else { nil } }
}

/// Production client: no cookies or cache. Credential-bearing requests cannot redirect; other requests stay on the approved HTTPS host.
public final class URLSessionSkillHTTPClient: NSObject, SkillHTTPClient, @unchecked Sendable {
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil; c.urlCache = nil; c.httpShouldSetCookies = false; c.waitsForConnectivity = false; c.timeoutIntervalForRequest = 15
        return URLSession(configuration: c)
    }()
    public override init() { super.init() }

    public func send(_ request: SkillHTTPRequest, host: String) async throws -> SkillHTTPResponse {
        guard request.url.scheme == "https", request.url.host?.lowercased() == host,
              request.url.user == nil, request.url.password == nil, request.url.port == nil else {
            throw ToolFailure("请求地址无效", retryable: false)
        }
        var r = URLRequest(url: request.url, timeoutInterval: request.timeout)
        r.httpMethod = request.method; r.httpBody = request.body
        for (k, v) in request.headers { r.setValue(v, forHTTPHeaderField: k) }
        let (bytes, response) = try await session.bytes(for: r, delegate: HostGuard(host: host, allowRedirects: request.allowSameHostRedirects))
        var data = Data()
        for try await b in bytes { data.append(b); if data.count > 65_536 { throw ToolFailure("服务响应超过大小限制", retryable: false) } }
        guard let http = response as? HTTPURLResponse else { throw ToolFailure("服务没有返回有效内容", retryable: true) }
        return SkillHTTPResponse(status: http.statusCode, contentType: http.value(forHTTPHeaderField: "Content-Type"), body: data)
    }

    private final class HostGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let host: String
        let allowRedirects: Bool
        init(host: String, allowRedirects: Bool) { self.host = host; self.allowRedirects = allowRedirects }
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            let u = request.url
            completionHandler(allowRedirects && u?.scheme == "https" && u?.host?.lowercased() == host &&
                              u?.user == nil && u?.password == nil && u?.port == nil ? request : nil)
        }
    }
}
