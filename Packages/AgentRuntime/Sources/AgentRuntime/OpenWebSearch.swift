import Foundation

// Native adaptation of the public search endpoints and response fields in
// Aas-ee/open-webSearch 2.2.0 (Apache-2.0). See docs/OPEN_WEBSEARCH_LICENSE.txt.
// No Node process, third-party cookies, CAPTCHA bypass, proxy, or remote MCP.
public struct OpenWebSearchProvider: WebSearchProvider {
    public enum Engine: String, CaseIterable, Sendable {
        case sogou, csdn, juejin
    }
    public let engine: Engine
    public var id: String { engine.rawValue }
    let http: WebHTTP
    public init(_ engine: Engine, http: WebHTTP = WebHTTP(mainlandOnly: true, timeout: 9)) {
        self.engine = engine; self.http = http
    }
    public func search(_ query: String, count: Int) async throws -> [WebSearchResult] {
        let pairs: [(String, String)]
        let endpoint: String
        switch engine {
        case .sogou:
            endpoint = "https://www.sogou.com/web"
            pairs = [("query", query), ("page", "1"), ("ie", "utf8")]
        case .csdn:
            endpoint = "https://so.csdn.net/api/v3/search"
            pairs = [("q", query), ("p", "1")]
        case .juejin:
            endpoint = "https://api.juejin.cn/search_api/v1/search"
            pairs = [("aid", "2608"), ("query", query), ("id_type", "0"), ("cursor", "0"),
                     ("limit", String(min(20, max(1, count)))), ("search_type", "0"), ("sort_type", "0"), ("version", "1")]
        }
        var c = URLComponents(string: endpoint)!
        c.queryItems = pairs.map { URLQueryItem(name: $0.0, value: $0.1) }
        guard let url = c.url else { throw ToolFailure("搜索网址无效", retryable: false) }
        let (data, response) = try await http.get(url, maxBytes: 2_000_000, accept: engine == .sogou ? "text/html" : "application/json", desktop: engine == .sogou)
        let body = WebHTTP.string(data, response: response)
        let rows: [WebSearchResult]
        if engine == .sogou {
            let lower = body.lowercased()
            if lower.contains("antispider") || lower.contains("请输入验证码") || lower.contains("访问过于频繁") || response.url?.path.contains("captcha") == true {
                throw ToolFailure("搜狗要求人机验证", retryable: false)
            }
            rows = Self.parseSogou(body)
        } else {
            guard let json = JSONValue.parse(body) else { throw ToolFailure("搜索源未返回 JSON，可能需要登录或验证", retryable: false) }
            if engine == .juejin, json["err_no"]?.number != 0 {
                throw ToolFailure("掘金接口拒绝请求", retryable: false)
            }
            rows = Self.parseJSON(json, engine: engine)
        }
        return Array(rows.prefix(max(0, count)))
    }
    static func result(title: String, url: String, snippet: String, engine: String) -> WebSearchResult? {
        let t = WebText.extract(html: title, baseURL: nil).text.collapsed
        guard !t.isEmpty, let u = URL(string: url), MainlandNetworkPolicy.allows(u),
              !isOpaqueSearchLink(u) else { return nil }
        return .init(title: String(t.prefix(240)), url: u.absoluteString,
                     snippet: String(WebText.extract(html: snippet, baseURL: nil).text.collapsed.prefix(350)), engine: engine)
    }
    static func isOpaqueSearchLink(_ url: URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        let path = url.path.lowercased()
        if host == "cn.bing.com" { return path.hasPrefix("/ck/") || path == "/search" }
        if host == "baidu.com" || host.hasSuffix(".baidu.com") {
            return path == "/link" || path == "/baidu.php" || path == "/s"
        }
        if host == "sogou.com" || host.hasSuffix(".sogou.com") {
            return path == "/link" || path == "/web" || path.contains("captcha") || path == "/websearch/art.jsp"
        }
        return false
    }
    public static func parseJSON(_ json: JSONValue, engine: Engine) -> [WebSearchResult] {
        switch engine {
        case .csdn:
            return (json["result_vos"]?.array ?? []).compactMap { row in
                result(title: row["title"]?.string ?? "", url: row["url_location"]?.string ?? "",
                       snippet: row["digest"]?.string ?? "", engine: engine.rawValue)
            }
        case .juejin:
            guard json["err_no"]?.number == 0 else { return [] }
            return (json["data"]?.array ?? []).compactMap { row in
                guard let model = row["result_model"],
                      let articleID = model["article_id"]?.string,
                      !articleID.isEmpty, articleID.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
                return result(title: row["title_highlight"]?.string ?? model["article_info"]?["title"]?.string ?? "",
                              url: "https://juejin.cn/post/\(articleID)",
                              snippet: row["content_highlight"]?.string ?? model["article_info"]?["brief_content"]?.string ?? "",
                              engine: engine.rawValue)
            }
        case .sogou: return []
        }
    }
    public static func parseSogou(_ html: String) -> [WebSearchResult] {
        // The upstream adapter uses result-card headings and snippets.
        // Work only with explicit destinations; don't resolve opaque trackers.
        let clean = html.replacingOccurrences(of: #"<(script|style|noscript)\b[^>]*>[\s\S]*?</\1\s*>"#, with: "", options: [.regularExpression, .caseInsensitive])
        let pattern = #"<h[23]\b[^>]*>[\s\S]*?<a\b[^>]*href\s*=\s*["']([^"']+)["'][^>]*>([\s\S]*?)</a>[\s\S]*?</h[23]>"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let ns = clean as NSString
        let matches = re.matches(in: clean, range: NSRange(location: 0, length: ns.length))
        var seen = Set<String>()
        return matches.enumerated().compactMap { index, match in
            let raw = WebText.decode(ns.substring(with: match.range(at: 1)))
            guard let base = URL(string: "https://www.sogou.com/web"),
                  let url = URL(string: raw, relativeTo: base)?.absoluteURL else { return nil }
            var target = url.absoluteString
            if isOpaqueSearchLink(url), let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let explicit = c.queryItems?.first(where: { ["url", "u", "link"].contains($0.name) && ($0.value?.hasPrefix("https://") == true || $0.value?.hasPrefix("http://") == true) })?.value {
                target = explicit
            }
            let start = NSMaxRange(match.range)
            let end = min(ns.length, start + 1800, index + 1 < matches.count ? matches[index + 1].range.location : ns.length)
            guard let hit = result(title: ns.substring(with: match.range(at: 2)), url: target,
                                   snippet: ns.substring(with: NSRange(location: start, length: max(0, end - start))),
                                   engine: "sogou"), seen.insert(hit.url).inserted else { return nil }
            return hit
        }
    }
}

// IT-1222: independent public editorial archive. Read the explicit article
// URL, never the link_p tracking redirect or navigation/hot searches.
struct CCTVSearch: WebSearchProvider {
    let id = "cctv"
    let http: WebHTTP
    func search(_ query: String, count: Int) async throws -> [WebSearchResult] {
        let rows = try await lookup(query)
        guard rows.isEmpty, let topic = query.split(whereSeparator: \.isWhitespace).first,
              topic.count >= 4, topic.count < query.count,
              topic.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }) else { return Array(rows.prefix(count)) }
        try Task.checkCancellation()
        return Array(try await lookup(String(topic)).prefix(count))
    }
    private func lookup(_ query: String) async throws -> [WebSearchResult] {
        var c = URLComponents(string: "https://search.cctv.com/search.php")!
        c.queryItems = [.init(name: "qtext", value: query), .init(name: "type", value: "web")]
        guard let url = c.url else { return [] }
        let (data, response) = try await http.get(url, maxBytes: 1_000_000, desktop: true)
        return Self.parse(WebHTTP.string(data, response: response))
    }
    static func parse(_ html: String) -> [WebSearchResult] {
        html.components(separatedBy: "<span lanmu1=\"").dropFirst().prefix(50).compactMap { part in
            let block = String(part.prefix(6000))
            guard let url = block.split(separator: "\"").first.flatMap({ URL(string: WebText.decode(String($0))) }),
                  let host = url.host, host.hasSuffix(".cctv.com"), host != "search.cctv.com",
                  let title = WebText.firstMatch(block, #"<a\s+id="web_content_\d+"[^>]*>([\s\S]*?)</a>"#) else { return nil }
            let snippet = WebText.firstMatch(block, #"<p class="bre">([\s\S]*?)</p>"#) ?? ""
            let date = WebText.firstMatch(block, #"<span class="tim">([^<]*)</span>"#) ?? ""
            return OpenWebSearchProvider.result(title: title, url: url.absoluteString, snippet: date + " " + snippet, engine: "cctv")
        }
    }
}

// IT-1222: the editorial topic index still works when general search
// endpoints are unavailable. Keep article dates and original URLs.
struct ITHomeSearch: WebSearchProvider {
    let id = "ithome"
    let http: WebHTTP
    static func tag(_ query: String) -> String? {
        let words = query.split { !$0.isASCII || !($0.isLetter || $0.isNumber) }
        guard let i = words.firstIndex(where: { (2...36).contains($0.count) && $0.contains(where: \.isLetter) }) else { return nil }
        if words[i].allSatisfy(\.isLetter), i + 1 < words.count, words[i+1].count <= 3,
           words[i+1].allSatisfy(\.isNumber), words[i].endIndex < words[i+1].startIndex,
           query[words[i].endIndex..<words[i+1].startIndex].allSatisfy(\.isWhitespace) {
            return String(words[i]) + words[i+1]
        }
        return String(words[i])
    }
    func search(_ query: String, count: Int) async throws -> [WebSearchResult] {
        guard let topic = Self.tag(query), topic.first?.isLetter == true else { return [] }
        let url = URL(string: "https://m.ithome.com/tags/\(topic)/")!
        let (data, response) = try await http.get(url, maxBytes: 800_000, desktop: true)
        let rows = Self.parse(WebHTTP.string(data, response: response))
        return Array(rows.prefix(count))
    }
    static func parse(_ html: String) -> [WebSearchResult] {
        html.components(separatedBy: "<a ").dropFirst().prefix(250).compactMap { part in
            let block = String(part.prefix(3000))
            guard let url = WebText.firstMatch(block, #"^href="(https://m\.ithome\.com/html/\d+\.htm)""#),
                  let title = WebText.firstMatch(block, #"class="plc-title">([\s\S]*?)</p>"#) else { return nil }
            let date = WebText.firstMatch(block, #"class="post-time">([^<]+)</span>"#) ?? ""
            return OpenWebSearchProvider.result(title: title, url: url, snippet: date + " 仅标题，需打开正文核实", engine: "ithome")
        }
    }
}

// IT-1222: only search the public repository index when the query names
// Gitee. A repository match is never evidence of a file or a usable licence.
struct GiteeSearch: WebSearchProvider {
    let id = "gitee"
    let http: WebHTTP
    func search(_ query: String, count: Int) async throws -> [WebSearchResult] {
        let words = query.split(whereSeparator: \.isWhitespace)
        let site = ["gitee", "gitee.com", "site:gitee.com", "码云"]
        guard words.contains(where: { site.contains($0.lowercased()) }) else { return [] }
        guard let topic = words.first(where: { !site.contains($0.lowercased()) }) else { return [] }
        var parts = URLComponents(string: "https://so.gitee.com/v1/search/widget/wong1slagnlmzwvsu5ya")!
        parts.queryItems = [.init(name: "q", value: String(topic)), .init(name: "from", value: "0"),
                            .init(name: "size", value: "50")]
        guard let url = parts.url else { return [] }
        let (data, response) = try await http.get(url, maxBytes: 1_000_000, accept: "application/json")
        guard let json = JSONValue.parse(WebHTTP.string(data, response: response)) else { return [] }
        return Array(Self.parse(json, topic: String(topic)).prefix(max(0, count)))
    }
    static func parse(_ json: JSONValue, topic: String) -> [WebSearchResult] {
        let terms = topic.lowercased().split(whereSeparator: \.isWhitespace)
        return (json["hits"]?["hits"]?.array ?? []).compactMap { item in
            guard let fields = item["fields"], let title = fields["title"]?.array?.first?.string,
                  let raw = fields["url"]?.array?.first?.string, let url = URL(string: raw),
                  let repo = CreativeGitee.repository(url), raw == "https://gitee.com/" + repo else { return nil }
            let desc = fields["description"]?.array?.first?.string ?? ""
            let text = (title + " " + desc).lowercased()
            guard terms.allSatisfy({ text.contains($0) }) else { return nil }
            return OpenWebSearchProvider.result(title: title, url: raw,
                snippet: "仓库线索，未验证文件和许可。" + desc, engine: "gitee")
        }
    }
}

/// Concurrent aggregation rather than sequentially waiting for a dead engine.
/// Ordering is deterministic: general search first, then technical sources,
/// with deduplication and a per-engine share.
public struct OpenWebSearch: EvidenceProvider {
    public let id = "open-websearch"
    let engines: [any WebSearchProvider]
    public init(engines: [any WebSearchProvider]) { self.engines = engines }
    public func evidence(_ query: String, count: Int) async throws -> SearchEvidence {
        let limit = max(1, min(50, count))
        let outcomes = await withTaskGroup(of: (Int, [WebSearchResult], String?).self) { group in
            for (index, engine) in engines.enumerated() {
                group.addTask {
                    do {
                        let rows = try await engine.search(query, count: limit)
                        return (index, rows, rows.isEmpty ? "\(engine.id): 无结果" : nil)
                    } catch {
                        let reason = (error as? ToolFailure)?.message ?? "网络错误 \((error as NSError).code)"
                        return (index, [], "\(engine.id): \(reason)")
                    }
                }
            }
            var collected: [(Int, [WebSearchResult], String?)] = []
            for await outcome in group { collected.append(outcome) }
            return collected.sorted { $0.0 < $1.0 }
        }
        try Task.checkCancellation()
        var failures = outcomes.compactMap { $0.2 }
        let lists = outcomes.map { index, rows, _ in
            let accepted = rows.filter {
                guard let url = URL(string: $0.url) else { return false }
                return MainlandNetworkPolicy.allows(url) && !OpenWebSearchProvider.isOpaqueSearchLink(url)
            }
            if accepted.count < rows.count { failures.append("\(engines[index].id): 已过滤 \(rows.count - accepted.count) 条") }
            return accepted
        }
        return SearchEvidence(rows: SearchEvidence.rank(lists, query: query, limit: limit), failures: failures)
    }
}
