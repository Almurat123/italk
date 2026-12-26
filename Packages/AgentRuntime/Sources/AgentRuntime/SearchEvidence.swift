import Foundation

public struct SearchEvidence: Sendable {
    public var rows: [WebSearchResult]
    public var failures: [String]
    public var weakEvidence = false
    public var specialistOnly: Bool {
        !rows.isEmpty && rows.allSatisfy { Self.specialist($0) }
    }
    public var leadsOnly: Bool {
        weakEvidence || (!rows.isEmpty && rows.allSatisfy { Self.specialist($0) || ["ithome","gitee"].contains($0.engine) })
    }
    static func specialist(_ row: WebSearchResult) -> Bool {
        let host = URL(string: row.url)?.host?.lowercased() ?? ""
        return ["csdn.net", "juejin.cn", "cnblogs.com"].contains { host == $0 || host.hasSuffix("." + $0) }
            || ["csdn","juejin"].contains(row.engine)
    }

    static func key(_ url: URL) -> String {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        c.fragment = nil
        c.host = c.host?.lowercased()
        if let items = c.queryItems {
            let kept = items.filter { !$0.name.lowercased().hasPrefix("utm_") && !["gclid","fbclid"].contains($0.name) }
            c.queryItems = kept.isEmpty ? nil : kept
        }
        return c.string ?? url.absoluteString
    }

    // Reciprocal ranks are comparable across engines. Prefer independent domains
    // and textual matches, without making the query language a provider switch.
    // IT-1224-R (FileSkills.swift). Publication dates are evidence, unlike
    // arbitrary event dates in the article. Never synthesize a missing date.
    struct Constraints {
        let day: String?
        let products: [String]
        let needsPrice: Bool
        let hongKong: Bool
        static func dates(_ text: String) -> [String] {
            text.matches(of: /(?:19|20)[0-9]{2}[-.\/年][0-9]{1,2}[-.\/月][0-9]{1,2}日?/).compactMap { match in
                let values = match.output.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
                guard values.count == 3, (1...12).contains(values[1]), (1...31).contains(values[2]) else { return nil }
                return String(format: "%04d-%02d-%02d", values[0], values[1], values[2])
            }
        }
        init(_ query: String) {
            let dates = Set(Self.dates(query))
            day = dates.count == 1 ? dates.first : nil
            needsPrice = query.range(of: #"售价|价格|成交价|报价|首发价|\bprice\b"#, options: [.regularExpression,.caseInsensitive]) != nil
            hongKong = needsPrice && query.range(of: #"港版|港服|港区|香港|港币|港幣|\bHKD\b"#, options: [.regularExpression,.caseInsensitive]) != nil
            products = needsPrice ? query.lowercased().matches(of: /[a-z]{2,}[\s-]*[0-9]+/).map {
                $0.output.filter { $0.isLetter || $0.isNumber }
            } : []
        }
        func publication(_ row: WebSearchResult) -> String? {
            let lead = String(row.snippet.prefix(110)).trimmingCharacters(in: .whitespacesAndNewlines)
            if let stamp = lead.firstMatch(of: /(?:发布时间|发布于|发布日期|发表于|Published|^)\s*[:：]?\s*((?:19|20)[0-9]{2}[-.\/年][0-9]{1,2}[-.\/月][0-9]{1,2})/) {
                return Self.dates(String(stamp.1)).first
            }
            // A dated title is evidence of which day a story covers, but
            // must not be presented as a verified publication timestamp.
            return nil
        }
        func conflictsWithDay(_ row: WebSearchResult) -> Bool {
            guard let day else { return false }
            if let published = publication(row) { return published != day }
            let dates = Self.dates(row.title)
            return dates.count == 1 && dates.first != day
        }
        func matchesProduct(_ row: WebSearchResult) -> Bool {
            guard let first = products.first else { return true }
            return mentions(first, in: row)
        }
        private func mentions(_ model: String, in row: WebSearchResult) -> Bool {
            let label = (row.title + " " + row.snippet).lowercased()
                .replacingOccurrences(of: #"(?<=[a-z])[\s-]+(?=\d)"#, with: "", options: .regularExpression)
            return label.range(of: "(?<![a-z0-9])" + NSRegularExpression.escapedPattern(for: model) + "(?![a-z0-9])", options: .regularExpression) != nil
        }
        func needsVerification(_ row: WebSearchResult) -> Bool {
            if ["ithome","gitee"].contains(row.engine) { return true }
            if let day, publication(row) != day { return true }
            if needsPrice {
                let text = row.title + " " + row.snippet
                guard products.allSatisfy({ mentions($0, in: row) }) else { return true }
                if hongKong && text.range(of: #"(?i)(HK\$|HKD|港币|港幣|港元)\s*[0-9]|[0-9][0-9.,]*\s*(HKD|港币|港幣|港元)"#, options: .regularExpression) == nil { return true }
                if text.range(of: #"(?i)[0-9,.]+\s*(?:元|港币|港幣|美元|USD|HKD|CNY)|(?:[¥￥$]|USD|HKD|CNY|港币|港幣)\s*[0-9]"#, options: .regularExpression) == nil { return true }
            }
            return row.snippet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (day != nil || !products.isEmpty)
        }
    }

    static func rank(_ lists: [[WebSearchResult]], query: String, limit: Int) -> [WebSearchResult] {
        func terms(_ text: String) -> Set<String> {
            var result = Set<String>()
            let normalized = text.lowercased().replacingOccurrences(of: #"(?<=[a-z])\s+(?=\d)"#, with: "", options: .regularExpression)
            let words = normalized.split { !$0.isLetter && !$0.isNumber }
            for word in words {
                if word.unicodeScalars.contains(where: { $0.properties.isIdeographic }) {
                    for (a,b) in zip(word, word.dropFirst()) { result.insert(String([a,b])) }
                } else if word.count > 1 { result.insert(String(word)) }
            }
            return result
        }
        let wanted = terms(query)
        let constraints = Constraints(query)
        var candidates: [String: (row: WebSearchResult, score: Double, order: Int)] = [:]
        for list in lists {
            var seen = Set<String>()
            for (index,row) in list.enumerated() {
                guard let url = URL(string: row.url), MainlandNetworkPolicy.allows(url),
                      !OpenWebSearchProvider.isOpaqueSearchLink(url), !row.title.isEmpty else { continue }
                guard !constraints.conflictsWithDay(row) else { continue }
                guard constraints.matchesProduct(row) else { continue }
                let id = key(url)
                guard seen.insert(id).inserted else { continue }
                let matches = wanted.intersection(terms(row.title + " " + row.snippet)).count
                let relevance = Double(matches) / Double(max(1, wanted.count))
                let weight = row.engine == "ithome" ? 0.55 : (specialist(row) ? 0.65 : 1)
                let score = (1 + 3 * relevance) / Double(15 + index) * weight * (constraints.needsVerification(row) ? 0.15 : 1.0)
                if var old = candidates[id] { old.score += score; candidates[id] = old }
                else { candidates[id] = (row, score, candidates.count) }
            }
        }
        let sorted = candidates.values.sorted { $0.score == $1.score ? $0.order < $1.order : $0.score > $1.score }
        var hosts = Set<String>(), first: [WebSearchResult] = [], rest: [WebSearchResult] = []
        var excerpts = Set<String>()
        for item in sorted {
            let excerpt = item.row.snippet.split(separator: " ").last.map(String.init) ?? ""
            if excerpt.count > 40, !excerpts.insert(String(excerpt.prefix(70))).inserted { continue }
            let host = URL(string: item.row.url)?.host?.lowercased() ?? ""
            if hosts.insert(host).inserted { first.append(item.row) } else { rest.append(item.row) }
        }
        return Array((first + rest).prefix(limit))
    }
}

public protocol EvidenceProvider: WebSearchProvider {
    func evidence(_ query: String, count: Int) async throws -> SearchEvidence
}
public extension EvidenceProvider {
    func search(_ query: String, count: Int) async throws -> [WebSearchResult] {
        let report = try await evidence(query, count: count)
        guard !report.rows.isEmpty else {
            throw ToolFailure("搜索无可用来源（\(report.failures.joined(separator: "；"))）", retryable: true)
        }
        return report.rows
    }
}

private final class NoSearchRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Hosted tools run in an isolated query, never in the user's multimodal prompt.
/// Only actual tool evidence may enter the answer, never generated prose.
public struct HostedSearch: WebSearchProvider {
    public enum Route: String, Sendable { case native, qwen, search, zhipu, ark, kimi }
    public static func routes(provider: String, model: String) -> [Route] {
        let model = model.lowercased()
        switch provider {
        case "deepseek" where DeepSeekOfficialCatalog.isFlash(model): return [.native, .search]
        case "deepseek" where model.hasPrefix("deepseek-"): return [.search]
        case "dashscope" where model.range(of: #"^qwen(3\.[5678]|4)-(max|plus|flash)(-[a-z0-9-]+)?$"#, options: .regularExpression) != nil: return [.qwen]
        case "zhipu" where model.hasPrefix("glm-"): return [.zhipu]
        case "moonshot" where model.hasPrefix("kimi-") || model.hasPrefix("moonshot-"): return [.kimi]
        case "volcengine" where model.hasPrefix("doubao-seed-2") || model.hasPrefix("ep-"): return [.ark]
        default: return []
        }
    }
    public struct Credential: Sendable, Equatable {
        let key: String
        let model: String
        let workspace: String
        public init(key: String, model: String = "", workspace: String = "") {
            self.key = key; self.model = model; self.workspace = workspace
        }
    }
    public typealias Authorize = @Sendable (Route) async -> Credential?
    let route: Route
    let authorize: Authorize
    public var id: String { route.rawValue }
    public init(_ route: Route, authorize: @escaping Authorize) { self.route = route; self.authorize = authorize }

    public func fetch(_ url: URL) async throws -> String? {
        guard route == .search || route == .kimi, MainlandNetworkPolicy.allows(url), url.scheme == "https",
              url.query == nil, url.fragment == nil, !OpenWebSearchProvider.isOpaqueSearchLink(url),
              !SecretScanner.looksSecret(url.absoluteString),
              let credential = await authorize(route), !credential.key.isEmpty else { return nil }
        let endpoint = route == .kimi ? "https://api.moonshot.cn/v1/tools/fetch" : "https://api.deepseek.com/v1/tools/fetch"
        let result = try await Self.post(endpoint,
            body: .object(["url": .string(url.absoluteString)]), key: credential.key)
        guard await authorize(route) == credential else { throw CancellationError() }
        return result[route == .kimi ? "markdown" : "content"]?.string.map { String($0.prefix(100_000)) }
    }

    static func post(_ endpoint: String, body: JSONValue, key: String) async throws -> JSONValue {
        var request = URLRequest(url: URL(string: endpoint)!)
        request.httpMethod = "POST"
        request.httpBody = Data(body.compactString.utf8)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForResource = 6
        let session = URLSession(configuration: config, delegate: NoSearchRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw ToolFailure("HTTP \(status)", retryable: status >= 500) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 2_000_000 else { throw ToolFailure("响应超限", retryable: false) }
            data.append(byte)
        }
        guard let json = JSONValue.parse(String(decoding: data, as: UTF8.self)) else { throw ToolFailure("响应无效", retryable: true) }
        return json
    }

    func parse(_ json: JSONValue) -> [WebSearchResult] {
        let items: [JSONValue]
        switch route {
        case .native:
            let steps = json["choices"]?.array?.first?["message"]?["server_tool_calls"]?.array ?? []
            items = steps.flatMap { $0["calls"]?.array ?? [] }.filter {
                $0["type"]?.string == "deepseek_web_search" && $0["status"]?.string == "completed"
            }.flatMap { $0["sources"]?.array ?? [] }
        case .qwen: items = json["output"]?["search_info"]?["search_results"]?.array ?? []
        case .ark:
            items = (json["choices"]?.array?.first?["message"]?["annotations"]?.array ?? []).compactMap {
                $0["type"]?.string == "url_citation" ? $0["url_citation"] : nil
            }
        case .search: items = json["results"]?.array ?? []
        case .kimi: items = json["search_results"]?.array ?? []
        case .zhipu: items = json["search_result"]?.array ?? []
        }
        return items.compactMap { item in
            guard let title = item["title"]?.string, !title.isEmpty,
                  let url = item[route == .zhipu ? "link" : "url"]?.string,
                  MainlandNetworkPolicy.allows(url) else { return nil }
            let snippet = item["snippet"]?.string ?? item["content"]?.string ?? ""
            let date = item["date"]?.string ?? item["published_at"]?.string ?? item["publish_date"]?.string ?? ""
            return .init(title: String(title.prefix(240)), url: url, snippet: String((date + " " + snippet).prefix(350)), engine: id)
        }
    }

    public func search(_ query: String, count: Int) async throws -> [WebSearchResult] {
        guard let credential = await authorize(route), !credential.key.isEmpty else { return [] }
        let key = credential.key
        let json: JSONValue
        switch route {
        case .native:
            json = try await Self.post("https://api.deepseek.com/chat/completions", body: .object([
                "model": .string("deepseek-flash"), "thinking": .object(["type": .string("disabled")]),
                "messages": .array([.object(["role": .string("user"), "content": .string("请联网搜索以下公开资料，提供出处。\n" + query)])]),
                "tools": .array([.object(["type": .string("deepseek_web_search")])]), "max_tokens": .number(512)
            ]), key: key)
        case .ark:
            json = try await Self.post("https://ark.cn-beijing.volces.com/api/v3/chat/completions",
                body: .object(["model": .string(credential.model), "web_search_options": .object([:]),
                    "max_completion_tokens": .number(512),
                    "messages": .array([.object(["role": .string("user"), "content": .string("联网查找公开来源并引用原文链接：" + query)])])]), key: key)
        case .qwen:
            guard credential.workspace.range(of: #"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$"#, options: .regularExpression) != nil,
                  Self.routes(provider: "dashscope", model: credential.model).contains(.qwen) else { return [] }
            let message: JSONValue = .object(["role": .string("user"), "content": .array([.object(["text": .string(query)])])])
            let options: JSONValue = .object(["search_strategy": .string("turbo"), "forced_search": .bool(true), "enable_source": .bool(true)])
            json = try await Self.post("https://\(credential.workspace).cn-beijing.maas.aliyuncs.com/api/v1/services/aigc/multimodal-generation/generation",
                body: .object(["model": .string(credential.model), "input": .object(["messages": .array([message])]),
                    "parameters": .object(["enable_search": .bool(true), "max_tokens": .number(512), "search_options": options])]), key: key)
        case .search:
            json = try await Self.post("https://api.deepseek.com/v1/tools/search", body: .object([
                "query": .string(query), "count": .number(Double(min(50, max(1,count))))
            ]), key: key)
        case .kimi:
            json = try await Self.post("https://api.moonshot.cn/v1/tools/search", body: .object([
                "text_query": .string(query), "limit": .number(Double(min(20, max(1, count))))
            ]), key: key)
        case .zhipu:
            json = try await Self.post("https://open.bigmodel.cn/api/paas/v4/web_search", body: .object([
                "search_query": .string(query), "search_engine": .string("search_std"),
                "count": .number(Double(min(10,max(1,count))))
            ]), key: key)
        }
        try Task.checkCancellation()
        guard await authorize(route) == credential else { throw CancellationError() }
        return Array(parse(json).prefix(max(0, count)))
    }
}

struct RenderedSearch: WebSearchProvider {
    let id = "webkit"
    let renderer: any PageRenderer
    func search(_ query: String, count: Int) async throws -> [WebSearchResult] {
        var request = URLComponents(string: "https://www.baidu.com/s")!
        request.queryItems = [.init(name: "wd", value: query)]
        guard let url = request.url else { return [] }
        let page = try await renderer.render(url)
        guard MainlandNetworkPolicy.allows(page.finalURL), page.finalURL.host == url.host,
              page.finalURL.path == url.path, !page.html.contains("安全验证") else { return [] }
        return BaiduSearch.parse(page.html).prefix(count).map {
            WebSearchResult(title: $0.title, url: $0.url, snippet: $0.snippet, engine: id)
        }
    }
}
