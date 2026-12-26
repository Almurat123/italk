import Foundation
import CryptoKit

/// First-party shipped definitions; never executes downloaded code.
/// Unconfigured services are visible in Settings but cannot invoke network tools.
public enum DomesticService: String, CaseIterable, Identifiable, Sendable {
    case amap = "china_amap", baidu = "china_baidu", tencent = "china_tencent"
    case kuaidi = "china_kuaidi100", taobao = "china_taobao", feishu = "china_feishu"
    case douyin = "china_douyin", dingtalk = "china_dingtalk"
    public var id: String { rawValue }
    private var legacyMap: ChinaMapService? { ChinaMapService(rawValue: id) }
    public var name: String {
        if let legacyMap { return legacyMap.name }
        return switch self { case .tencent: "腾讯地图"; case .kuaidi: "快递100（含顺丰）"; case .taobao: "淘宝联盟"; case .feishu: "飞书"; case .douyin: "抖音"; case .dingtalk: "钉钉"; default: id }
    }
    public var host: String {
        if let legacyMap { return legacyMap.host }
        return switch self { case .tencent: "apis.map.qq.com"; case .kuaidi: "poll.kuaidi100.com"; case .taobao: "eco.taobao.com"; case .feishu: "open.feishu.cn"; case .douyin: "open.douyin.com"; case .dingtalk: "api.dingtalk.com"; default: "" }
    }
    public var symbol: String {
        switch self { case .amap, .baidu, .tencent: "map"; case .kuaidi: "shippingbox"; case .taobao: "bag"; case .feishu: "folder"; case .douyin: "play.rectangle"; case .dingtalk: "checklist" }
    }
    public var summary: String {
        switch self { case .amap, .baidu, .tencent: "城市地点与商户检索"; case .kuaidi: "快递运单物流轨迹"; case .taobao: "联盟商品折扣价与优惠信息"; case .feishu: "已授权云空间文件清单"; case .douyin: "授权账号作品与播放统计"; case .dingtalk: "授权企业内指定用户的待办" }
    }
    public var credentialNames: [String] {
        if let legacyMap { return [legacyMap.secretName] }
        return switch self { case .tencent: ["TENCENT_KEY"]; case .kuaidi: ["KUAIDI_KEY", "KUAIDI_CUSTOMER"]; case .taobao: ["TAOBAO_APP_KEY", "TAOBAO_APP_SECRET", "TAOBAO_ADZONE_ID"]; case .feishu: ["FEISHU_ACCESS_TOKEN"]; case .douyin: ["DOUYIN_ACCESS_TOKEN", "DOUYIN_OPEN_ID"]; case .dingtalk: ["DINGTALK_ACCESS_TOKEN", "DINGTALK_UNION_ID"]; default: [] }
    }
    public var developerURL: URL {
        if let legacyMap { return legacyMap.developerURL }
        let path: String
        switch self {
        case .tencent: path = "https://lbs.qq.com/dev/console/key/manage"
        case .kuaidi: path = "https://api.kuaidi100.com/document/5f0ffb5ebc8da837cbd8aefc"
        case .taobao: path = "https://developer.alibaba.com/docs/api.htm?apiId=35896"
        case .feishu: path = "https://open.feishu.cn/document/server-docs/api-call-guide/calling-process/get-access-token"
        case .douyin: path = "https://open.douyin.com/platform/resource/docs/openapi/video-management/douyin/search-video/account-video-list/"
        case .dingtalk: path = "https://open.dingtalk.com/document/orgapp/dingtalk-todo-task-overview"
        default: path = "https://lbs.qq.com/"
        }
        return URL(string: path)!
    }
    public var costLabel: String {
        switch self {
        case .amap, .baidu, .tencent: "自备 Key · 按平台配额"
        case .kuaidi: "自备账号 · 可能按次收费"
        case .taobao: "自备联盟权限与配额"
        case .feishu, .douyin, .dingtalk: "自备授权 · 按平台配额"
        }
    }
    public var credentialHint: String {
        if let legacyMap { return legacyMap.credentialHint }
        return switch self {
        case .tencent: "需要启用 WebService 的 Key；暂不支持额外 SK 签名。"
        case .kuaidi: "需要已开通实时查询的 Key 和 Customer。顺丰、中通按接口要求提供运单关联手机号后四位。查询可能计费。"
        case .taobao: "需有物料搜索权限的淘宝客 AppKey、AppSecret 和推广位 ID。仅联盟覆盖商品；价格不等于最终结算金额。"
        case .feishu: "需已授权云空间读取权限的临时 user_access_token 或 tenant_access_token。到期需重新配置；尚未实现 OAuth 自动续期。"
        case .douyin: "在抖音开放平台申请 video.list 权限并完成账号授权，填写该账号的 access_token 与 open_id。到期需重新配置。仅读取授权账号。"
        case .dingtalk: "需要已开通待办读权限的企业内部或第三方企业应用 access_token，以及本人或已获授权用户的 unionId；个人应用不支持此接口。到期需重新配置。"
        default: ""
        }
    }
    public var example: String {
        switch self {
        case .amap, .baidu, .tencent: "用" + name + "查喀什市的水果店。"
        case .kuaidi: "查指定快递公司的运单物流。"
        case .taobao: "用淘宝联盟查无线耳机的价格和优惠。"
        case .feishu: "查看已授权飞书云空间指定文件夹中的前 8 个文件。"
        case .douyin: "查看我已授权的抖音账号作品和播放量。"
        case .dingtalk: "查看我在授权企业中的待办任务。"
        }
    }
    public var limitation: String {
        switch self {
        case .amap, .baidu: "支持地点列表与原地图标注，不自动导航。"
        case .tencent: "仅城市地点列表，不自动导航。"
        case .kuaidi: "只读物流查询，不寄件、不付款，不自动推断运单归属。"
        case .taobao: "不下单、不生成推广链接，不保证覆盖所有淘宝商品。"
        case .feishu: "仅列出指定文件夹前 8 项，不读取正文，不写入或分享。"
        case .douyin: "仅查询配置账号的第一页（最多展示 8 项），不搜索全站、不发布、不读取私信。"
        case .dingtalk: "仅查询配置用户的企业待办（接口创建且带详情链接；完成记录最多 180 天），最多展示 8 项。不读取手动创建的个人待办或私聊，不修改任务。"
        }
    }
    var personal: Bool { [.kuaidi, .feishu, .douyin, .dingtalk].contains(self) }
    var toolName: String {
        switch self { case .amap, .baidu, .tencent: "search_places"; case .kuaidi: "track"; case .taobao: "search_goods"; case .feishu: "list_files"; case .douyin: "list_videos"; case .dingtalk: "list_todos" }
    }
    private var endpoint: String {
        switch self { case .tencent: "https://apis.map.qq.com/ws/place/v1/search"; case .kuaidi: "https://poll.kuaidi100.com/poll/query.do"; case .taobao: "https://eco.taobao.com/router/rest"; case .feishu: "https://open.feishu.cn/open-apis/drive/v1/files"; case .douyin: "https://open.douyin.com/video/list/"; case .dingtalk: "https://api.dingtalk.com/v1.0/todo/users/configured-user/org/tasks/query"; default: "" }
    }
    private var method: String { self == .kuaidi || self == .taobao || self == .dingtalk ? "POST" : "GET" }
    public var source: SkillInstallSource {
        if let legacyMap { return legacyMap.source }
        let params: [String: Any]
        func param(_ description: String, _ max: Int, required: Bool = true) -> [String: Any] {
            ["type": "string", "description": description, "maxLength": max, "required": required]
        }
        switch self {
        case .tencent: params = ["query": param("地点关键词", 80), "city": param("明确的城市或区县", 50)]
        case .kuaidi: params = ["carrier": param("快递100官方公司小写编码，例如 shunfeng、zhongtong、yuantong、shentong、yunda、jd、ems", 40), "number": param("用户提供的运单号", 40), "phone_last4": param("仅顺丰、中通等明确需要时使用用户提供的关联手机号后四位", 4, required: false)]
        case .taobao: params = ["query": param("商品关键词", 80)]
        case .feishu: params = ["folder": param("用户明确指定的飞书文件夹 token，不是访问凭据", 100)]
        case .douyin, .dingtalk: params = [:]
        default: params = [:]
        }
        let md = """
        ---
        id: \(id)
        name: \(name)
        description: \(summary)
        version: 1.0.0
        category: \(self == .tencent ? "travel" : "productivity")
        secrets: \(credentialNames.joined(separator: ", "))
        ---
        仅根据用户明确请求调用 \(id)__\(toolName)。\(limitation) 不猜测参数、不编造返回结果。若接口不可用，如实说明。
        """
        // Shipped, fixed endpoints only. Signature and credentials are injected by
        // the matching native adapter, not model parameters or arbitrary manifests.
        let json: [String: Any] = ["tools": [["name": toolName, "description": summary, "risk": "external", "parameters": params, "http": ["method": method, "url": endpoint]]]]
        let data = try! JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
        return .text(skillMD: md, toolsJSON: String(decoding: data, as: UTF8.self))
    }
    static func nativeMatch(skillID: String, tool: SkillHTTPTool) -> DomesticService? {
        guard let service = Self(rawValue: skillID), service.legacyMap == nil,
              case .text(let md, let json) = service.source,
              let package = try? SkillPackage.parse(skillMD: Data(md.utf8), toolsJSON: json.map { Data($0.utf8) }),
              package.manifest.tools.first == tool else { return nil }
        return service
    }
    static func digest(_ raw: String) -> String {
        Insecure.MD5.hash(data: Data(raw.utf8)).map { String(format: "%02X", $0) }.joined()
    }
    static func signed(_ params: [String: String], secret: String) -> String {
        digest(secret + params.keys.sorted().map { $0 + params[$0]! }.joined() + secret)
    }
    static func form(_ params: [String: String]) -> String {
        params.keys.sorted().map { key in
            key + "=" + (params[key]!.addingPercentEncoding(withAllowedCharacters: SkillHTTPRender.unreserved) ?? "")
        }.joined(separator: "&")
    }

    func execute(_ args: [String: JSONValue], secrets: SkillSecretStore, client: SkillHTTPClient, now: Date) async throws -> ToolOutput {
        var credentials: [String: String] = [:]
        for key in credentialNames {
            guard let value = secrets.get(skill: id, name: key), !value.isEmpty, value.count <= 4096,
                  !value.contains("\n"), !value.contains("\r") else { throw ToolFailure("请在技能设置填写有效的服务凭据。", retryable: false) }
            credentials[key] = value
        }
        func argument(_ key: String) -> String { (args[key]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        func reject(_ message: String) -> ToolFailure { .init(message, retryable: false) }
        var params: [String: String] = [:], headers = ["Accept":"application/json", "User-Agent":"iTalk-Skill/1"]
        var sensitive = Array(credentials.values)
        var requestEndpoint = endpoint
        var jsonBody: Data?
        switch self {
        case .tencent:
            let city = argument("city"), query = argument("query")
            guard !city.isEmpty, !query.isEmpty, query.utf8.count <= 96, city.range(of: #"^[\p{L}\p{N}\s·]+$"#, options: .regularExpression) != nil,
                  !["全国","中国","附近","当前位置","all","china","0"].contains(city.lowercased()) else { throw reject("请明确城市或区县和检索词。") }
            params = ["key": credentials["TENCENT_KEY"]!, "keyword": query, "boundary": "region(" + city + (city.hasSuffix("区") || city.hasSuffix("县") ? ",2)" : ",0)"), "page_size": "8", "page_index": "1"]
        case .kuaidi:
            let carrier = argument("carrier"), number = argument("number"), phone = argument("phone_last4")
            guard carrier.range(of: #"^[a-z0-9]{2,40}$"#, options: .regularExpression) != nil,
                  number.range(of: #"^[A-Za-z0-9-]{6,40}$"#, options: .regularExpression) != nil,
                  phone.isEmpty || phone.range(of: #"^[0-9]{4}$"#, options: .regularExpression) != nil else { throw reject("快递公司编码、运单号或手机后四位格式不正确。") }
            if ["shunfeng","zhongtong"].contains(carrier), phone.isEmpty { throw reject("此公司要求运单关联手机号后四位，请用户提供。") }
            var business = ["com": carrier, "num": number, "show":"0","order":"desc"]
            if !phone.isEmpty { business["phone"] = phone; sensitive.append(phone) }
            let data = try JSONSerialization.data(withJSONObject: business, options: [.sortedKeys, .withoutEscapingSlashes])
            let param = String(decoding: data, as: UTF8.self)
            let customer = credentials["KUAIDI_CUSTOMER"]!
            let sign = Self.digest(param + credentials["KUAIDI_KEY"]! + customer)
            sensitive.append(sign); params = ["customer": customer, "param": param, "sign": sign]
        case .taobao:
            let query = argument("query"), zone = credentials["TAOBAO_ADZONE_ID"]!
            guard !query.isEmpty, zone.range(of: #"^[0-9]{1,20}$"#, options: .regularExpression) != nil else { throw reject("请输入商品关键词和有效推广位 ID。") }
            let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 8 * 3600); formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
            params = ["method":"taobao.tbk.dg.material.optional", "app_key":credentials["TAOBAO_APP_KEY"]!, "sign_method":"md5", "timestamp":formatter.string(from: now), "format":"json", "v":"2.0", "q":query, "adzone_id":zone, "page_no":"1", "page_size":"8"]
            let sign = Self.signed(params, secret: credentials["TAOBAO_APP_SECRET"]!)
            sensitive.append(sign); params["sign"] = sign
        case .feishu:
            let folder = argument("folder")
            guard folder.range(of: #"^[A-Za-z0-9_-]{4,100}$"#, options: .regularExpression) != nil else { throw reject("请提供明确的飞书文件夹 token。") }
            headers["Authorization"] = "Bearer " + credentials["FEISHU_ACCESS_TOKEN"]!
            params = ["folder_token":folder, "page_size":"8"]
        case .douyin:
            let openID = credentials["DOUYIN_OPEN_ID"]!
            guard openID.range(of: #"^[A-Za-z0-9_-]{4,200}$"#, options: .regularExpression) != nil else { throw reject("请在设置中填写有效的抖音 open_id。") }
            headers["access-token"] = credentials["DOUYIN_ACCESS_TOKEN"]!
            headers["Content-Type"] = "application/json"
            params = ["open_id": openID, "cursor": "0", "count": "8"]
        case .dingtalk:
            let unionID = credentials["DINGTALK_UNION_ID"]!
            guard unionID.range(of: #"^[A-Za-z0-9_-]{4,200}$"#, options: .regularExpression) != nil else { throw reject("请在设置中填写有效的钉钉 unionId。") }
            requestEndpoint = "https://api.dingtalk.com/v1.0/todo/users/" + unionID + "/org/tasks/query"
            headers["x-acs-dingtalk-access-token"] = credentials["DINGTALK_ACCESS_TOKEN"]!
            headers["Content-Type"] = "application/json"
            jsonBody = Data("{}".utf8)
        default: throw reject("该服务不支持此适配器。")
        }
        let form = Self.form(params)
        let url = URL(string: requestEndpoint + (method == "GET" && !form.isEmpty ? "?" + form : ""))!
        if method == "POST" && jsonBody == nil { headers["Content-Type"] = "application/x-www-form-urlencoded" }
        let response: SkillHTTPResponse
        do { response = try await client.send(.init(method: method, url: url, headers: headers, body: method == "POST" ? (jsonBody ?? Data(form.utf8)) : nil, timeout: 15, allowSameHostRedirects: false), host: host) }
        catch is CancellationError { throw CancellationError() }
        catch { throw ToolFailure("服务连接失败，请检查网络、授权或配额。", retryable: true) }
        guard (200..<300).contains(response.status), response.body.count <= 65_536,
              let root = try? JSONDecoder().decode(JSONValue.self, from: response.body), let object = root.objectValue else { throw reject("服务返回无效响应或 HTTP 错误。") }
        // Project only approved business fields, not the provider's raw JSON.
        let variants = sensitive.filter { !$0.isEmpty }.flatMap { [$0, $0.addingPercentEncoding(withAllowedCharacters: SkillHTTPRender.unreserved) ?? $0] }.sorted { $0.count > $1.count }
        func clean(_ value: JSONValue?) -> String? {
            guard let value else { return nil }
            let raw = SkillHTTPRender.text(value)
            guard !raw.isEmpty else { return nil }
            let text = variants.reduce(SkillPackage.clean(raw)) { $0.replacingOccurrences(of: $1, with: "[REDACTED]") }
            return String(text.prefix(180))
        }
        func code(_ value: JSONValue?) -> String { value.map(SkillHTTPRender.text) ?? "" }
        let list: [JSONValue], kind: ServiceCardKind, title: String, subtitle: String?, detail: String
        switch self {
        case .tencent:
            guard code(object["status"]) == "0", let data = object["data"]?.array else { throw reject("腾讯地图未返回成功的地点列表，请检查 Key 或配额。") }
            list = data; kind = .mapPlaces; title = "地点检索"; subtitle = argument("city"); detail = "本次返回的地点；不提供自动导航。"
        case .kuaidi:
            guard code(object["returnCode"]) == "200" || (object["returnCode"] == nil && code(object["status"]) == "200"),
                  let data = object["data"]?.array else { throw reject("快递100未返回有效物流记录，请核对运单、手机号和查询权限。") }
            guard code(object["nu"]) == argument("number"), code(object["com"]) == argument("carrier") else { throw reject("物流响应与指定运单不一致。") }
            list = data; kind = .logistics; title = "物流轨迹"; subtitle = argument("carrier"); detail = "按接口返回顺序显示最新轨迹；不是预计送达承诺。"
        case .taobao:
            guard object["error_response"] == nil, let result = object["tbk_dg_material_optional_response"]?.objectValue else { throw reject("淘宝联盟查询未成功，请核对权限与推广位。") }
            if let data = result["result_list"]?.objectValue?["map_data"]?.array { list = data }
            else if code(result["total_results"]) == "0" { list = [] }
            else { throw reject("淘宝联盟未返回可识别商品列表。") }
            kind = .productComparison; title = "联盟商品"; subtitle = argument("query"); detail = "展示接口折扣价与优惠条件；实际结算价及库存以商家为准。"
        case .feishu:
            guard code(object["code"]) == "0", let data = object["data"]?.objectValue, let files = data["files"]?.array else { throw reject("飞书未返回文件清单，请核对访问凭证、文件夹权限或有效期。") }
            list = files; kind = .workspace; title = "云空间文件"; subtitle = nil; detail = data["has_more"] == .bool(true) ? "仅显示第一页，仍有更多文件。" : "本次返回的文件；未读取文件正文。"
        case .douyin:
            guard let data = object["data"]?.objectValue, code(data["error_code"]) == "0",
                  let extra = object["extra"]?.objectValue, code(extra["error_code"]) == "0",
                  let videos = data["list"]?.array else { throw reject("抖音未返回有效作品清单，请核对 video.list 权限与凭据。") }
            list = videos; kind = .content; title = "授权账号作品"; subtitle = nil
            detail = data["has_more"] == .bool(true) ? "仅显示第一页，仍有更多作品。" : "本次接口返回的授权账号作品。"
        case .dingtalk:
            guard object["code"] == nil, let tasks = object["todoCards"]?.array else { throw reject("钉钉未返回企业待办清单，请核对企业权限与凭据。") }
            list = tasks; kind = .workspace; title = "企业待办"; subtitle = nil
            detail = (object["nextToken"]?.string ?? "").isEmpty ? "本次返回的企业待办。" : "仅显示第一页，仍有更多待办。"
        default: throw reject("不支持此服务。")
        }
        let rows = list.prefix(8).compactMap { row -> ServiceCardPayload.Row? in
            guard let item = row.objectValue else { return nil }
            switch self {
            case .tencent:
                guard let name = clean(item["title"]) else { return nil }
                return .init(title: name, subtitle: clean(item["address"]), detail: clean(item["ad_info"]?.objectValue?["city"]))
            case .kuaidi:
                guard let event = clean(item["context"]) else { return nil }
                return .init(title: event, subtitle: clean(item["status"]), value: clean(item["ftime"] ?? item["time"]))
            case .taobao:
                guard let name = clean(item["title"]) else { return nil }
                let price = clean(item["zk_final_price"]).flatMap { Decimal(string: $0, locale: Locale(identifier: "en_US_POSIX")) != nil ? "¥" + $0 : nil }
                return .init(title: name, subtitle: clean(item["shop_title"]), value: price, detail: clean(item["coupon_info"]))
            case .feishu:
                guard let name = clean(item["name"]) else { return nil }
                return .init(title: name, subtitle: clean(item["type"]))
            case .douyin:
                let name = clean(item["title"]) ?? "未填写标题的作品"
                let stats = item["statistics"]?.objectValue
                func statistic(_ key: String, _ label: String) -> String? {
                    guard case .number(let n)? = stats?[key], n.isFinite, n >= 0, n.rounded() == n else { return nil }
                    return clean(.number(n)).map { label + " " + $0 }
                }
                let metrics = [statistic("play_count", "播放"), statistic("digg_count", "点赞"), statistic("comment_count", "评论")].compactMap { $0 }
                return .init(title: name, detail: metrics.isEmpty ? nil : metrics.joined(separator: " · "))
            case .dingtalk:
                guard let name = clean(item["subject"]) else { return nil }
                let status = item["isDone"] == .bool(true) ? "已完成" : item["isDone"] == .bool(false) ? "未完成" : nil
                return .init(title: name, value: status)
            default: return nil
            }
        }
        let payload = ServiceCardPayload(kind: kind, provider: name, host: host, title: title,
                                         subtitle: subtitle.flatMap { clean(.string($0)) }, metric: "\(rows.count) 项", detail: list.isEmpty ? "本次查询没有结果。" : detail,
                                         rows: rows, totalRows: list.count)
        let safeRows: [JSONValue] = rows.map { row in
            .object(["title": .string(row.title), "subtitle": .string(row.subtitle ?? ""), "value": .string(row.value ?? ""), "detail": .string(row.detail ?? "")])
        }
        return .init(value: .object(["provider": .string(name), "items": .array(safeRows), "returned": .number(Double(list.count)), "note": .string(payload.detail ?? "")]), summary: title, facts: payload.facts)
    }
}
