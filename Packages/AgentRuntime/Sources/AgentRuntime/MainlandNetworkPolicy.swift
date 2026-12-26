import Foundation

/// Fail-closed content-source policy, not an IP geolocation or censorship
/// filter. Domain ownership does not prove original authorship or factuality.
public enum MainlandNetworkPolicy {
    public static let domains: [String] = [
        "gov.cn", "edu.cn", "ac.cn", "baidu.com", "bdstatic.com", "bdimg.com",
        // IT-1222 (SearchEvidence.swift): search endpoints are not citation sources.
        "so.com", "sogou.com", "sogoucdn.com", "360.cn",
        "ithome.com", "gamersky.com", "3dmgame.com", "a9vg.com", "gcores.com",
        "xinhuanet.com", "news.cn", "people.com.cn", "cctv.com", "cntv.cn",
        "chinanews.com.cn", "chinanews.com", "china.com.cn", "gmw.cn",
        "ce.cn", "chinadaily.com.cn", "thepaper.cn", "caixin.com", "sina.com.cn",
        "sina.cn", "163.com", "qq.com", "gtimg.com", "sinaimg.cn", "126.net",
        "sohu.com", "zhihu.com", "zhimg.com", "bilibili.com", "hdslb.com",
        "csdn.net", "csdnimg.cn", "juejin.cn", "cnblogs.com", "oschina.net",
        "gitee.com", "raw.giteeusercontent.com", "gitcode.com", "modelscope.cn",
        "casearth.cn", "noda.ac.cn", "mars3d.cn", "3d66.com", "makerworld.com.cn",
        "iconfont.cn", "aliyun.com", "huaweicloud.com", "tencent.com", "volcengine.com",
        "amap.com", "map.baidu.com", "douban.com", "douyin.com", "xiaohongshu.com",
        "jd.com", "taobao.com", "tmall.com", "huawei.com"
    ]
    public static func allows(_ url: URL) -> Bool {
        guard WebSafety.check(url) == nil, let host = url.host?.lowercased(),
              url.port == nil || (url.scheme == "https" && url.port == 443) || (url.scheme == "http" && url.port == 80) else { return false }
        return domains.contains { host == $0 || host.hasSuffix("." + $0) }
    }
    public static func allows(_ raw: String) -> Bool {
        URL(string: raw).map(allows) == true
    }
    public static func require(_ url: URL) throws {
        guard allows(url) else { throw ToolFailure("该网站不在国内内容来源范围内，请使用国内公开资料。", retryable: false, code: "mainland_source_required") }
    }
    public static let instruction = "联网检索、网页读取、素材和引用仅使用受支持的国内公开来源，失败如实说明，不回退境外网站、不伪造来源。生成作品使用已核验本地素材与内置运行库，不依赖外链。正常知识问答不受网站主题限制。"

    public static func isOfflineSVG(_ source: String) -> Bool {
        // SVG export is a standalone image, not an active external document.
        // Namespace declarations are identifiers, never HTTP fetches.
        let text = source.replacingOccurrences(of: #"xmlns(?::[\w-]+)?\s*=\s*["'][^"']*["']"#, with: "", options: .regularExpression)
        let forbidden = #"(?i)<\s*(script|foreignObject|iframe|object|embed)\b|<!DOCTYPE|<!ENTITY|<\?xml-stylesheet|\bon\w+\s*=|\b(?:href|src)\s*=\s*["']?\s*(?!#|data:image/(?:png|jpeg|webp);base64,)[^\s"']|@import|url\(\s*["']?\s*(?!#|data:image/(?:png|jpeg|webp);base64,)[^\s"']"#
        return text.range(of: forbidden, options: .regularExpression) == nil && !text.lowercased().contains("http://") && !text.lowercased().contains("https://")
    }

    /// IT1225-ModelUI (apps/iOS/GenerativeUISkill.swift). The HTML parser
    /// opens the head implicitly for a leading meta tag. Never search for
    /// an authored head: it may be inside a comment or follow active content.
    public static func offlineHTML(_ html: String) -> String {
        let meta = "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; script-src 'unsafe-inline' data: blob:; style-src 'unsafe-inline'; img-src data: blob:; font-src data:; media-src data: blob:; connect-src data: blob:; worker-src blob:; frame-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'\">"
        let prefix = "<!doctype html><meta charset=\"utf-8\">" + meta
        let doctype = html.prefix(128).range(of: #"^\s*<!doctype\s+html\s*>"#, options: [.regularExpression, .caseInsensitive])
        return prefix + html[(doctype?.upperBound ?? html.startIndex)...]
    }
}

final class MainlandRedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let target = request.url, MainlandNetworkPolicy.allows(target) else { completionHandler(nil); return }
        if target.scheme == "https" { completionHandler(request); return }
        // IT1225-SOURCE. Never resend bodies, credentials or loop on a downgrade redirect.
        guard request.httpMethod == "GET", let secure = try? WebHTTP.securePage(target),
              secure != response.url, MainlandNetworkPolicy.allows(secure) else { completionHandler(nil); return }
        completionHandler(URLRequest(url: secure))
    }
}
