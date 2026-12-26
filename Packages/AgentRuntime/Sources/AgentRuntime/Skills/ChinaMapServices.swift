import Foundation

/// Shipped definitions use the same validated package and installer as all other skills.
public enum ChinaMapService: String, CaseIterable, Identifiable, Sendable {
    case amap = "china_amap"
    case baidu = "china_baidu"
    public var id: String { rawValue }
    public var name: String { self == .amap ? "高德地图" : "百度地图" }
    public var host: String { self == .amap ? "restapi.amap.com" : "api.map.baidu.com" }
    public var secretName: String { self == .amap ? "AMAP_KEY" : "BAIDU_AK" }
    public var developerURL: URL {
        URL(string: self == .amap ? "https://lbs.amap.com/api/webservice/guide/api/search/" : "https://lbsyun.baidu.com/docs/webapi?title=placev3/guide/webservice-placeapiV3/interfaceDocumentV2")!
    }
    public var credentialHint: String {
        self == .amap ? "申请 Web 服务 API 类型 Key；请确认账户配额和使用授权。" : "申请 Web 服务 AK；需允许当前客户端访问。暂不支持 SN 签名或固定出口 IP 代理。"
    }
    var searchURL: String {
        self == .amap
            ? "https://restapi.amap.com/v3/place/text?key={secret:AMAP_KEY}&keywords={query}&city={city}&citylimit=true&offset=8&page=1&extensions=base"
            : "https://api.map.baidu.com/place/v2/search?ak={secret:BAIDU_AK}&query={query}&region={city}&city_limit=true&output=json&page_size=8&page_num=0&scope=1"
    }
    func matches(_ tool: SkillHTTPTool) -> Bool {
        tool.host == host && tool.name == "search_places" && tool.method == "GET" && tool.url == searchURL
    }
    public var source: SkillInstallSource {
        let md = """
        ---
        id: \(id)
        name: \(name)
        description: 在明确指定的城市或行政区查询地点和商户
        version: 1.0.0
        category: travel
        secrets: \(secretName)
        ---
        用户明确指定地图平台时使用此技能。查询前确认城市或行政区，不能猜测附近位置。附近搜索优先使用已验证的原生定位地图技能。地点检索不证明库存、营业或实时价格。结果坐标属于该平台坐标系，不得作为原生 maps_open 的已核实导航证据。
        """
        let endpoint = searchURL
        let success = self == .amap ? "\"1\"" : "0"
        let rows = self == .amap ? "/pois" : "/results"
        let cityPath = self == .amap ? "/cityname" : "/city"
        let district = self == .amap ? "/adname" : "/area"
        let json = """
        {"tools":[{"name":"search_places","description":"在明确指定的城市或行政区查询\(name)地点","risk":"read","parameters":{"query":{"type":"string","description":"地点或商户关键词","maxLength":80},"city":{"type":"string","description":"用户明确指定的城市、区县或行政区编码；不可用全国或空值代替","maxLength":50}},"http":{"method":"GET","url":"\(endpoint)"},"presentation":{"kind":"map_places","successPath":"/status","successValue":\(success),"fixedTitle":"地点检索","fields":{},"rowsPath":"\(rows)","rowFields":{"title":"/name","subtitle":"/address","value":"\(cityPath)","detail":"\(district)"}}}]}
        """
        return .text(skillMD: md, toolsJSON: json)
    }
}

extension ChinaMapService {
    /// Provider-owned response schema. Never infer coordinates from a text description,
    /// match by array index after filtering rows, or invoke a second name-only geocode.
    func places(_ data: JSONValue, city: String) throws -> ServiceCardPayload {
        let status: JSONValue = self == .amap ? .string("1") : .number(0)
        guard data.objectValue?["status"] == status else {
            throw ToolFailure("地图服务未返回业务成功状态。", retryable: false)
        }
        let arrayKey = self == .amap ? "pois" : "results"
        if self == .baidu, data.objectValue?["result_type"]?.string == "city_type" {
            throw ToolFailure("地图服务返回了城市建议而不是地点，请明确城市或区县。", retryable: false)
        }
        guard let list = data.objectValue?[arrayKey]?.array else {
            throw ToolFailure("地图服务未返回地点列表，请检查检索区域。", retryable: false)
        }
        func string(_ value: JSONValue?) -> String? {
            guard let value, let raw = value.string else { return nil }
            let clean = SkillPackage.clean(raw)
            return clean.isEmpty || clean.contains("[REDACTED]") ? nil : String(clean.prefix(180))
        }
        func coordinate(_ v: JSONValue?) -> Double? {
            switch v {
            case .number(let n): return n
            case .string(let s): return Double(s)
            default: return nil
            }
        }
        let rows = list.prefix(8).compactMap { item -> ServiceCardPayload.Row? in
            guard let obj = item.objectValue, let title = string(obj["name"]) else { return nil }
            let point: ServiceCardPayload.PlacePoint?
            if self == .amap {
                let fields = string(obj["location"])?.split(separator: ",") ?? []
                if fields.count == 2, let lon = Double(fields[0]), let lat = Double(fields[1]) {
                    point = .init(latitude: lat, longitude: lon, system: .gcj02)
                } else { point = nil }
            } else {
                let position = obj["location"]?.objectValue
                if let lat = coordinate(position?["lat"]), let lon = coordinate(position?["lng"]) {
                    point = .init(latitude: lat, longitude: lon, system: .bd09ll)
                } else { point = nil }
            }
            let province = string(obj[self == .amap ? "pname" : "province"])
            let locality = string(obj[self == .amap ? "cityname" : "city"])
            let district = string(obj[self == .amap ? "adname" : "area"])
            var parts: [String] = []
            for part in [province, locality, district].compactMap({ $0 }) where !parts.contains(part) { parts.append(part) }
            return .init(title: title, subtitle: string(obj["address"]), value: locality,
                         detail: parts.isEmpty ? nil : parts.joined(separator: " · "), point: point)
        }
        let detail = list.isEmpty ? "本次检索未找到地点。" : rows.isEmpty ? "接口返回的地点信息不完整。" : "以下为本次返回的地点。地图标注仅使用原服务坐标，不代表已开始导航。"
        return .init(kind: .mapPlaces, provider: name, host: host, title: "地点检索",
                     subtitle: city, metric: "\(rows.count) 个地点", detail: detail,
                     rows: rows, totalRows: list.count)
    }
}
