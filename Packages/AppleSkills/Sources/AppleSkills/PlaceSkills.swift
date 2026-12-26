import Foundation
import AgentRuntime
import CoreLocation
import MapKit

/// One-shot location fix (a retained manager plus its delegate; times out instead of hanging, with 120s cache).
@MainActor final class LocationFix: NSObject, CLLocationManagerDelegate {
    private static var cached: (location: CLLocation, at: Date)?
    private let manager = CLLocationManager()
    private var done: CheckedContinuation<CLLocation, Error>?
    static func current(timeout: Double = 12, allowCached: Bool = true) async throws -> CLLocation {
        if allowCached, let hit = cached, Date.now.timeIntervalSince(hit.at) < 120 {
            return hit.location
        }
        let f = LocationFix()
        f.manager.delegate = f; f.manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        return try await withCheckedThrowingContinuation { c in
            f.done = c
            f.manager.requestLocation()
            Task { @MainActor in try? await Task.sleep(for: .seconds(timeout)); f.finish(.failure(fail("定位超时，请到开阔处再试", retry: true))) }
        }
    }
    private func finish(_ r: Result<CLLocation, Error>) {
        guard let d = done else { return }
        done = nil
        if case .success(let loc) = r { Self.cached = (loc, .now) }
        d.resume(with: r)
        _ = self
    }
    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations l: [CLLocation]) {
        guard let loc = l.last else { return }
        Task { @MainActor in self.finish(.success(loc)) }
    }
    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.finish(.failure(fail("无法获取位置，请检查定位服务（\((error as NSError).code)）", retry: true))) }
    }
}

enum PlaceSkills {
    // IT-1222: localize display addresses only. Never rewrite coordinates or names.
    static func reverse(_ location: CLLocation) -> MKReverseGeocodingRequest? {
        let request = MKReverseGeocodingRequest(location: location)
        request?.preferredLocale = Locale(identifier: ToolLanguage.current)
        return request
    }
    static func round(_ v: Double, _ places: Double) -> Double { (v * places).rounded() / places }

    static func address(_ item: MKMapItem) -> String {
        item.address?.fullAddress ?? item.addressRepresentations?.fullAddress(includingRegion: false, singleLine: true) ?? ""
    }
    static func itemJSON(_ i: MKMapItem, from: CLLocation?) -> JSONValue {
        var o: [String: JSONValue] = ["name": .string(i.name ?? ""), "address": .string(address(i)),
                                      "latitude": .number(round(i.location.coordinate.latitude, 1e5)), "longitude": .number(round(i.location.coordinate.longitude, 1e5))]
        if let p = i.phoneNumber { o["phone"] = .string(p) }
        if let u = i.url { o["url"] = .string(u.absoluteString) }
        if let c = i.pointOfInterestCategory { o["category"] = .string(c.rawValue.replacingOccurrences(of: "MKPOICategory", with: "")) }
        if let from { o["distanceMeters"] = .number(i.location.distance(from: from).rounded()) }
        return .object(o)
    }

    /// Resolves a place description to a map item (search near the person when location is available).
    static func resolve(_ query: String, near: CLLocation?, requireMatch: Bool = false) async throws -> MKMapItem {
        func search(_ term: String, bounded: Bool) async throws -> [MKMapItem] {
            let req = MKLocalSearch.Request(); req.naturalLanguageQuery = term
            if bounded, let near {
                req.region = MKCoordinateRegion(center: near.coordinate, latitudinalMeters: 70_000, longitudinalMeters: 70_000)
                req.regionPriority = .required
            }
            let items = try await MKLocalSearch(request: req).start().mapItems
            return items.filter { item in near.map { item.location.distance(from: $0) <= 35_000 } ?? true }
        }
        var attempts = [(query, near != nil)]
        if requireMatch {
            // MapKit often indexes a local POI under English/transliterated names. Retry aliases inside the
            // tool; geographically filter every result even when the search itself is unbounded.
            attempts += MapPlaceIdentity.alternatives(query).filter { $0.caseInsensitiveCompare(query) != .orderedSame }.map { ($0, false) }
            if near != nil { attempts.append((query, false)) }
        }
        var lastError: (any Error)?
        var receivedResults = false
        for (term, bounded) in attempts.prefix(3) {
            if Task.isCancelled { throw CancellationError() }
            let items: [MKMapItem]
            do { items = try await search(term, bounded: bounded); receivedResults = true }
            catch { lastError = error; continue }
            if !requireMatch, let first = items.first { return first }
            let matches = items.filter { MapPlaceIdentity.matches(query, name: $0.name ?? "", address: address($0)) }
            if let first = matches.first {
                guard !matches.dropFirst().contains(where: { $0.location.distance(from: first.location) > 300 }) else { throw ToolFailure("「\(query)」匹配多个地点，请提供具体地址", retryable: false, code: "ambiguous_place") }
                return first
            }
        }
        if !receivedResults, let lastError { throw lastError }
        throw ToolFailure("没有找到与「\(query)」匹配的真实地点；已尝试名称及范围恢复，请核对地址，不要替换目的地", retryable: false, code: "place_not_found")
    }

    static func here(_ allowed: Bool) async -> CLLocation? {
        guard allowed, locationAuthorized(CLLocationManager().authorizationStatus) else { return nil }
        return try? await LocationFix.current(timeout: 8)
    }

    static let currentLocation = FnTool(ToolSpec(name: "location_current", description: "获取当前位置与地址（默认约百米精度）", parameters: [
        "precise": ParamSpec(.boolean, "需要精确坐标时为 true", required: false)
    ], permission: .readOnly, capability: .location, systemPermission: .location, dataClass: .personal, timeoutSeconds: 15)) { a, _ in
        let loc = try await LocationFix.current()
        let scale = a.flag("precise") == true ? 1e5 : 1e3
        var o: [String: JSONValue] = ["latitude": .number(round(loc.coordinate.latitude, scale)), "longitude": .number(round(loc.coordinate.longitude, scale)),
                                      "accuracyMeters": .number(loc.horizontalAccuracy.rounded())]
        var cityName = ""
        var addrText = ""
        if let r = reverse(loc), let item = try? await r.mapItems.first {
            addrText = address(item)
            o["address"] = .string(addrText)
            if let city = item.addressRepresentations?.cityWithContext {
                cityName = city
                o["city"] = .string(city)
            }
        }
        var facts: [ToolOutput.Fact] = [
            .init("__card", "location"),
            .init("lat", String(format: "%.5f", loc.coordinate.latitude)),
            .init("lon", String(format: "%.5f", loc.coordinate.longitude)),
        ]
        if !cityName.isEmpty { facts.append(.init("city", cityName)) }
        if !addrText.isEmpty { facts.append(.init("address", addrText)) }
        return ToolOutput(value: .object(o), summary: "已获取当前位置\(cityName.isEmpty ? "" : "（\(cityName)）")", facts: facts)
    }

    static func isCurrentLocationAlias(_ raw: String?) -> Bool {
        MapRouteGrounding.originIdentity(raw) == "当前位置"
    }

    static func coordinate(_ a: JSONValue) throws -> CLLocation? {
        let lat = a.num("latitude"), lon = a.num("longitude")
        if lat == nil && lon == nil && (a["latitude"] == nil || a["latitude"] == .null) && (a["longitude"] == nil || a["longitude"] == .null) { return nil }
        guard let lat, let lon, MapNavigationLink.valid(latitude: lat, longitude: lon) else { throw fail("latitude 和 longitude 必须同时提供且在有效范围内") }
        return CLLocation(latitude: lat, longitude: lon)
    }

    static func search(_ ctx: AppleSkillContext) -> FnTool { FnTool(ToolSpec(name: "maps_search", description: "搜索附近或指定地点的商户、地址。可传入 location_current 返回的经纬度作为搜索中心；返回真实地点坐标用于导航", parameters: [
        "query": ParamSpec(.string, "例如“咖啡”“西湖”“北京南站”", maxLength: 100),
        "nearMe": ParamSpec(.boolean, "默认 true；搜索外地时设 false 并在 query 写明城市", required: false),
        "latitude": ParamSpec(.number, "指定搜索中心纬度；与 longitude 同时提供", required: false, minimum: -90, maximum: 90),
        "longitude": ParamSpec(.number, "指定搜索中心经度；与 latitude 同时提供", required: false, minimum: -180, maximum: 180),
        "radiusMeters": ParamSpec(.integer, "搜索半径，默认 5000 米，最大 30000 米", required: false, minimum: 100, maximum: 30_000),
        "limit": ParamSpec(.integer, "默认 8", required: false, minimum: 1, maximum: 20)
    ], permission: .readOnly, capability: .maps, dataClass: .personal, timeoutSeconds: 20)) { a, _ in
        guard let q = a.str("query") else { throw fail("缺少搜索内容") }
        if isHomeAlias(q) {
            guard let home = await ctx.home() else { throw fail("尚未知道家的位置，请先在个人智能引擎设置家") }
            let item = try await homeItem(home, near: nil)
            item.name = "家"
            return ToolOutput(value: .object(["results": .array([itemJSON(item, from: nil)]), "homeSource": .string(home.source)]), summary: home.source == "learned_home" ? "找到推测的家庭位置，请核对" : "找到已设置的家庭位置")
        }
        let explicit = try coordinate(a)
        let nearby = a.flag("nearMe") ?? true
        let me: CLLocation?
        if nearby {
            guard let actual = await here(await ctx.locationAllowed()) else { throw fail("没有可用定位，无法搜索附近地点。请允许位置权限，或指定城市后使用 nearMe=false。") }
            // A model-supplied center must never replace the device's location
            // for a nearby query. Rounded location_current values are accepted.
            if let explicit, explicit.distance(from: actual) > 2000 {
                throw fail("传入的搜索中心不在当前位置附近；若确实搜索外地，请明确 nearMe=false 并写明城市。")
            }
            me = actual
        } else { me = explicit }
        let radius = Double(a.int("radiusMeters") ?? 5000)
        let req = MKLocalSearch.Request(); req.naturalLanguageQuery = q
        if let me {
            req.region = MKCoordinateRegion(center: me.coordinate, latitudinalMeters: radius * 2, longitudinalMeters: radius * 2)
            req.regionPriority = .required
        }
        let items: [MKMapItem]
        let specificSchool = !MapPlaceIdentity.alternatives(q).isEmpty && a["radiusMeters"] == nil
        if specificSchool {
            items = [try await resolve(q, near: me, requireMatch: true)]
        } else { items = try await MKLocalSearch(request: req).start().mapItems }
        let effectiveRadius = specificSchool ? 35_000.0 : radius
        let sorted = me.map { m in items.filter { $0.location.distance(from: m) <= effectiveRadius }.sorted { $0.location.distance(from: m) < $1.location.distance(from: m) } } ?? items
        let list = Array(sorted.prefix(a.int("limit") ?? 8))
        var facts: [ToolOutput.Fact] = [
            .init("__card", "maps_search"),
            .init("query", q),
            .init("count", "\(list.count)"),
        ]
        for (idx, item) in list.prefix(4).enumerated() {
            let cleanName = (item.name ?? "").replacingOccurrences(of: "|", with: " ")
            let cat = item.pointOfInterestCategory?.rawValue.replacingOccurrences(of: "MKPOICategory", with: "") ?? ""
            let dist = me.map { "\(Int(item.location.distance(from: $0).rounded()))" } ?? ""
            let addr = address(item).replacingOccurrences(of: "|", with: " ")
            let lat = String(format: "%.5f", item.location.coordinate.latitude)
            let lon = String(format: "%.5f", item.location.coordinate.longitude)
            facts.append(.init("p\(idx)", "\(cleanName)|\(cat)|\(dist)|\(addr)|\(lat)|\(lon)"))
        }
        return ToolOutput(value: .object(["results": .array(list.map { itemJSON($0, from: me) }), "nearMe": .bool(nearby),
                                          "distanceReference": .string(nearby ? "current_location" : (me != nil ? "search_center" : "none"))]),
                          summary: "找到 \(list.count) 个地点", facts: facts)
    } }

    static func isHomeAlias(_ raw: String) -> Bool {
        MapRouteGrounding.originIdentity(raw) == "家"
    }
    static func homeItem(_ home: PersonalHome, near: CLLocation?) async throws -> MKMapItem {
        if let lat = home.latitude, let lon = home.longitude, MapNavigationLink.valid(latitude: lat, longitude: lon) {
            let item = MKMapItem(location: CLLocation(latitude: lat, longitude: lon), address: nil); item.name = "家"; return item
        }
        guard let address = home.address, !address.isEmpty else { throw fail("未设置家庭位置") }
        return try await resolve(address, near: nil, requireMatch: true)
    }
    static func route(_ ctx: AppleSkillContext) -> FnTool { FnTool(ToolSpec(name: "maps_route", description: "估算路线距离与耗时（驾车/步行/公交）", parameters: [
        "to": ParamSpec(.string, "目的地，优先使用 maps_search 的真实名称", maxLength: 300),
        "from": ParamSpec(.string, "出发地，只填写“家”或“当前位置”（不要附地址），或实际地名；默认当前位置，家未设置时明确使用当前位置估算", required: false, maxLength: 120),
        "latitude": ParamSpec(.number, "目的地纬度，和 longitude 同时提供", required: false, minimum: -90, maximum: 90),
        "longitude": ParamSpec(.number, "目的地经度，和 latitude 同时提供", required: false, minimum: -180, maximum: 180),
        "nearMe": ParamSpec(.boolean, "无坐标时默认只在出发地附近解析目的地；跨城明确设 false 并写完整城市", required: false),
        "mode": ParamSpec(.string, "方式", required: false, enumValues: ["driving", "walking", "transit"])
    ], permission: .readOnly, capability: .maps, dataClass: .personal, timeoutSeconds: 40)) { a, _ in
        guard let to = a.str("to") else { throw fail("缺少目的地") }
        let req = MKDirections.Request()
        let origin: CLLocation
        let originLabel: String
        let originSource: String
        let locationAllowed = await ctx.locationAllowed()
        let from = a.str("from")
        if let f = from, isHomeAlias(f) {
            if let home = await ctx.home() {
                let item = try await homeItem(home, near: nil)
                origin = item.location; req.source = item
                originLabel = home.source == "learned_home" ? "推测的家" : "家"; originSource = home.source
            } else if let me = await here(locationAllowed) {
                origin = me; req.source = MKMapItem(location: me, address: nil)
                originLabel = "当前位置（尚未设置家）"; originSource = "current_location_home_fallback"
            } else { throw fail("尚未设置家庭位置，且无法取得当前位置；请设置家或允许定位") }
        } else if let f = from, !isCurrentLocationAlias(f) {
            let source: MKMapItem
            do { source = try await resolve(f, near: nil, requireMatch: true) }
            catch let error as ToolFailure {
                if error.code == "place_not_found" || error.code == "ambiguous_place" {
                    throw ToolFailure("无法确认出发地：请核对出发地点", retryable: false, code: error.code == "ambiguous_place" ? "origin_ambiguous" : "origin_not_found")
                }
                throw error
            }
            origin = source.location; req.source = source; originLabel = source.name ?? f; originSource = "resolved_address"
        } else if let me = await here(locationAllowed) {
            origin = me; req.source = MKMapItem(location: me, address: nil); originLabel = "当前位置"; originSource = "current_location"
        } else { throw fail("没有出发地：请说明出发地点，或允许 iTalk 使用位置") }
        let dest: MKMapItem
        if isHomeAlias(to) {
            guard let home = await ctx.home() else { throw fail("尚未知道家的位置，请先在个人智能引擎设置家；不能把当前位置当成回家的目的地") }
            dest = try await homeItem(home, near: origin)
        } else if let point = try coordinate(a) {
            // Runner validates coordinate provenance against current-run map evidence.
            // Also enforce the local radius here, even if a provider returns a wrong point.
            if a.flag("nearMe") != false, point.distance(from: origin) > 35_000 { throw fail("目的地不在出发地附近；请核对真实地点或明确跨城查询") }
            dest = MKMapItem(location: point, address: nil); dest.name = to
        } else {
            dest = try await resolve(to, near: (a.flag("nearMe") ?? true) ? origin : nil, requireMatch: true)
        }
        req.destination = dest
        let mode = a.str("mode") ?? "driving"
        req.transportType = ["walking": .walking, "transit": .transit][mode] ?? .automobile
        let eta = try await MKDirections(request: req).calculateETA()
        let mins = Int((eta.expectedTravelTime / 60).rounded())
        let km = round(eta.distance / 1000, 10)
        let arrFmt = DateFormatter(); arrFmt.dateFormat = "HH:mm"
        let arrivalClock = arrFmt.string(from: eta.expectedArrivalDate)
        var facts: [ToolOutput.Fact] = [
            .init("__card", "maps_route"),
            .init("origin", originLabel),
            .init("originSource", originSource),
            .init("destination", dest.name ?? to),
            .init("address", address(dest)),
            .init("lat", String(format: "%.5f", dest.location.coordinate.latitude)),
            .init("lon", String(format: "%.5f", dest.location.coordinate.longitude)),
            .init("minutes", "\(mins)"),
            .init("km", String(format: "%.1f", km)),
            .init("mode", mode),
            .init("arrival", arrivalClock),
        ]
        facts.append(.init("originLat", String(format: "%.5f", origin.coordinate.latitude)))
        facts.append(.init("originLon", String(format: "%.5f", origin.coordinate.longitude)))
        return ToolOutput(value: .object(["destination": itemJSON(dest, from: origin), "minutes": .number(Double(mins)),
                    "km": .number(km), "arrival": .string(ArgDate.iso(eta.expectedArrivalDate)),
                    "originLabel": .string(originLabel), "originSource": .string(originSource),
                    "mode": .string(mode)]), summary: "从\(originLabel)到\(dest.name ?? to)约 \(mins) 分钟", facts: facts)
    } }

    static func openMaps(_ ctx: AppleSkillContext) -> FnTool {
        FnTool(ToolSpec(name: "maps_open", description: "在地图 App 中显示地点或开始导航（Apple 地图、高德地图、百度地图）", parameters: [
            "destination": ParamSpec(.string, "本轮 maps_search 返回的地点 name", maxLength: 300),
            "address": ParamSpec(.string, "本轮搜索返回的完整地址", required: false, maxLength: 600),
            "latitude": ParamSpec(.number, "本轮搜索结果纬度", minimum: -90, maximum: 90),
            "longitude": ParamSpec(.number, "本轮搜索结果经度", minimum: -180, maximum: 180),
            "navigate": ParamSpec(.boolean, "直接开始导航", required: false),
            "app": ParamSpec(.string, "默认 apple", required: false, enumValues: ["apple", "amap", "baidu"]),
            "mode": ParamSpec(.string, "方式", required: false, enumValues: ["driving", "walking", "transit"])
        ], permission: .confirmBeforeAction, capability: .maps, timeoutSeconds: 20),
        describe: { a in
            let app = ["amap": "高德地图", "baidu": "百度地图"][a.str("app") ?? ""] ?? "Apple 地图"
            return "\(app) · \(a.flag("navigate") == true ? "路线规划" : "查看地点")\n\(a.str("destination") ?? "")\n\(a.str("address") ?? "地址未提供")"
        }) { a, _ in
            guard let d = a.str("destination") else { throw fail("缺少地点") }
            guard let point = try coordinate(a) else { throw fail("请先调用 maps_search 获取真实地点坐标") }
            let mode = a.str("mode") ?? "driving"
            let appId = a.str("app") ?? "apple"
            let addr = a.str("address") ?? ""
            let mainland = addr.contains("中国") || addr.lowercased().contains("china")
            guard let url = MapNavigationLink.url(app: appId, name: d,
                latitude: point.coordinate.latitude, longitude: point.coordinate.longitude,
                navigate: a.flag("navigate") == true, mode: mode, mainlandMapData: mainland) else { throw fail("无法生成有效的地图链接") }
            guard await ctx.presenter.canOpen(url) else { throw fail("没有安装对应的地图 App") }
            let ok = await ctx.presenter.open(url)
            guard ok else { throw fail("未能打开地图 App") }
            let facts: [ToolOutput.Fact] = [
                .init("__card", "maps_open"),
                .init("destination", d),
                .init("address", addr),
                .init("lat", String(point.coordinate.latitude)),
                .init("lon", String(point.coordinate.longitude)),
                .init("app", appId),
                .init("mode", mode),
                .init("navigate", (a.flag("navigate") == true) ? "1" : "0"),
                .init("url", url.absoluteString),
            ]
            return ToolOutput(value: .object(["opened": .bool(ok), "app": .string(appId), "navigate": .bool(a.flag("navigate") == true), "destination": .string(d)]),
                              summary: ok ? (a.flag("navigate") == true ? "已打开「\(d)」的路线规划" : "已在地图中打开「\(d)」") : "未能打开地图",
                              facts: facts)
        }
    }

    // MARK: Weather (Open-Meteo: no key, global coverage; WeatherKit needs a paid service entitlement)

    static let codes: [Int: String] = [0: "晴", 1: "大致晴朗", 2: "局部多云", 3: "阴", 45: "雾", 48: "雾凇", 51: "小毛毛雨", 53: "毛毛雨", 55: "大毛毛雨",
        61: "小雨", 63: "中雨", 65: "大雨", 66: "冻雨", 67: "强冻雨", 71: "小雪", 73: "中雪", 75: "大雪", 77: "雪粒", 80: "阵雨", 81: "中阵雨", 82: "强阵雨",
        85: "阵雪", 86: "强阵雪", 95: "雷阵雨", 96: "雷阵雨伴冰雹", 99: "强雷阵雨伴冰雹"]

    private static func weatherHTTPData(url: URL, timeout: TimeInterval = 7, userAgent: String = WebHTTP.userAgent) async throws -> Data {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = timeout + 2
        cfg.urlCache = nil
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw fail("HTTP \(http.statusCode)", retry: true)
        }
        return data
    }

    private static func wttrCodeToWMO(_ code: Int) -> Int {
        switch code {
        case 113: return 0
        case 116: return 2
        case 119, 122: return 3
        case 143, 248, 260: return 45
        case 176, 263, 266, 293, 296, 353: return 61
        case 299, 302, 356: return 63
        case 305, 308, 359: return 65
        case 179, 227, 323, 326, 368: return 71
        case 230, 329, 332, 335, 338, 371: return 73
        case 200, 386, 389, 392, 395: return 95
        default: return 2
        }
    }

    private static func metNoSymbolToWMO(_ symbol: String) -> Int {
        let s = symbol.lowercased()
        if s.contains("thunder") { return 95 }
        if s.contains("snow") || s.contains("sleet") { return 71 }
        if s.contains("heavyrain") { return 65 }
        if s.contains("rain") || s.contains("drizzle") { return 61 }
        if s.contains("fog") { return 45 }
        if s.contains("cloudy") && !s.contains("partly") { return 3 }
        if s.contains("partly") || s.contains("fair") { return 2 }
        if s.contains("clearsky") { return 0 }
        return 2
    }

    private struct NormalizedWeather {
        struct Day { let date: String; let code: Int; let min: Double?; let max: Double?; let rain: Double? }
        let temp: Double
        let feelsLike: Double?
        let humidity: Double?
        let windKmh: Double?
        let precipMm: Double?
        let code: Int
        let days: [Day]
        let aqiUS: Int?
        let pm25: Double?
        let pm10: Double?
        let source: String
    }

    private static func fetchOpenMeteo(lat: Double, lon: Double, days: Int) async throws -> NormalizedWeather {
        let f = String(format: "latitude=%.3f&longitude=%.3f", lat, lon)
        let url = URL(string: "https://api.open-meteo.com/v1/forecast?\(f)&current=temperature_2m,apparent_temperature,relative_humidity_2m,weather_code,wind_speed_10m,precipitation&daily=weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max&timezone=auto&forecast_days=\(days)")!
        let data = try await weatherHTTPData(url: url, timeout: 7)
        guard let j = JSONValue.parse(String(decoding: data, as: UTF8.self)),
              let cur = j["current"],
              let temp = cur["temperature_2m"]?.number else {
            throw fail("Open-Meteo 返回无效", retry: true)
        }
        let daily = j["daily"]
        var parsedDays: [NormalizedWeather.Day] = []
        for i in 0..<(daily?["time"]?.array?.count ?? 0) {
            func d(_ k: String) -> JSONValue { daily?[k]?.array?[i] ?? .null }
            parsedDays.append(.init(
                date: d("time").string ?? "",
                code: Int(d("weather_code").number ?? 0),
                min: d("temperature_2m_min").number,
                max: d("temperature_2m_max").number,
                rain: d("precipitation_probability_max").number
            ))
        }
        var aqiVal: Int?, pm25: Double?, pm10: Double?
        if let aqURL = URL(string: "https://air-quality-api.open-meteo.com/v1/air-quality?\(f)&current=pm2_5,pm10,us_aqi"),
           let aqData = try? await weatherHTTPData(url: aqURL, timeout: 3.5),
           let aj = JSONValue.parse(String(decoding: aqData, as: UTF8.self))?["current"] {
            if let v = aj["us_aqi"]?.number { aqiVal = Int(v.rounded()) }
            pm25 = aj["pm2_5"]?.number
            pm10 = aj["pm10"]?.number
        }
        return NormalizedWeather(
            temp: temp,
            feelsLike: cur["apparent_temperature"]?.number,
            humidity: cur["relative_humidity_2m"]?.number,
            windKmh: cur["wind_speed_10m"]?.number,
            precipMm: cur["precipitation"]?.number,
            code: Int(cur["weather_code"]?.number ?? 0),
            days: parsedDays,
            aqiUS: aqiVal, pm25: pm25, pm10: pm10,
            source: "Open-Meteo"
        )
    }

    private static func fetchWttr(lat: Double, lon: Double, days: Int) async throws -> NormalizedWeather {
        let coords = String(format: "%.3f,%.3f", lat, lon)
        let url = URL(string: "https://wttr.in/\(coords)?format=j1&lang=zh")!
        let data = try await weatherHTTPData(url: url, timeout: 7)
        guard let j = JSONValue.parse(String(decoding: data, as: UTF8.self)),
              let cur = j["current_condition"]?.array?.first,
              let tempStr = cur["temp_C"]?.string, let temp = Double(tempStr) else {
            throw fail("wttr.in 返回无效", retry: true)
        }
        let feels = cur["FeelsLikeC"]?.string.flatMap(Double.init)
        let hum = cur["humidity"]?.string.flatMap(Double.init)
        let wind = cur["windspeedKmph"]?.string.flatMap(Double.init)
        let precip = cur["precipMM"]?.string.flatMap(Double.init)
        let rawCode = cur["weatherCode"]?.string.flatMap(Int.init) ?? 116
        var parsedDays: [NormalizedWeather.Day] = []
        for item in (j["weather"]?.array ?? []).prefix(days) {
            let date = item["date"]?.string ?? ""
            let minT = item["mintempC"]?.string.flatMap(Double.init)
            let maxT = item["maxtempC"]?.string.flatMap(Double.init)
            let midday = item["hourly"]?.array?.dropFirst(4).first ?? item["hourly"]?.array?.first
            let dCode = midday?["weatherCode"]?.string.flatMap(Int.init) ?? rawCode
            let rain = midday?["chanceofrain"]?.string.flatMap(Double.init)
            parsedDays.append(.init(date: date, code: wttrCodeToWMO(dCode), min: minT, max: maxT, rain: rain))
        }
        return NormalizedWeather(
            temp: temp, feelsLike: feels, humidity: hum, windKmh: wind, precipMm: precip,
            code: wttrCodeToWMO(rawCode), days: parsedDays, aqiUS: nil, pm25: nil, pm10: nil, source: "wttr.in"
        )
    }

    private static func fetchMetNo(lat: Double, lon: Double, days: Int) async throws -> NormalizedWeather {
        let q = String(format: "lat=%.3f&lon=%.3f", lat, lon)
        let url = URL(string: "https://api.met.no/weatherapi/locationforecast/2.0/compact?\(q)")!
        let data = try await weatherHTTPData(url: url, timeout: 7, userAgent: "iTalk-iOS/1.0 (https://italk.app)")
        guard let j = JSONValue.parse(String(decoding: data, as: UTF8.self)),
              let series = j["properties"]?["timeseries"]?.array,
              let first = series.first,
              let details = first["data"]?["instant"]?["details"],
              let temp = details["air_temperature"]?.number else {
            throw fail("MET Norway 返回无效", retry: true)
        }
        let hum = details["relative_humidity"]?.number
        let wind = details["wind_speed"]?.number.map { $0 * 3.6 }
        let sym = first["data"]?["next_1_hours"]?["summary"]?["symbol_code"]?.string
            ?? first["data"]?["next_6_hours"]?["summary"]?["symbol_code"]?.string ?? "partlycloudy_day"
        // Group timeseries by yyyy-MM-dd to derive real daily min/max
        var byDay: [String: (min: Double, max: Double, code: Int)] = [:]
        var order: [String] = []
        for entry in series {
            guard let tStr = entry["time"]?.string, tStr.count >= 10,
                  let t = entry["data"]?["instant"]?["details"]?["air_temperature"]?.number else { continue }
            let day = String(tStr.prefix(10))
            let s = entry["data"]?["next_6_hours"]?["summary"]?["symbol_code"]?.string
                ?? entry["data"]?["next_1_hours"]?["summary"]?["symbol_code"]?.string ?? sym
            if var ex = byDay[day] {
                ex.min = min(ex.min, t); ex.max = max(ex.max, t)
                if tStr.contains("T06:") || tStr.contains("T12:") { ex.code = metNoSymbolToWMO(s) }
                byDay[day] = ex
            } else {
                order.append(day)
                byDay[day] = (t, t, metNoSymbolToWMO(s))
            }
        }
        let parsedDays = order.prefix(days).compactMap { d -> NormalizedWeather.Day? in
            guard let ex = byDay[d] else { return nil }
            return .init(date: d, code: ex.code, min: ex.min, max: ex.max, rain: nil)
        }
        return NormalizedWeather(
            temp: temp, feelsLike: nil, humidity: hum, windKmh: wind, precipMm: nil,
            code: metNoSymbolToWMO(sym), days: parsedDays, aqiUS: nil, pm25: nil, pm10: nil, source: "MET Norway"
        )
    }

    static let weather = FnTool(ToolSpec(name: "weather_forecast", description: "查询当前天气、逐日预报和空气质量", parameters: [
        "place": ParamSpec(.string, "城市或地点；省略则用当前位置", required: false, maxLength: 80),
        "days": ParamSpec(.integer, "预报天数 1–7，默认 3", required: false, minimum: 1, maximum: 7)
    ], permission: .readOnly, capability: .weather, timeoutSeconds: 28)) { a, _ in
        let useHere = isCurrentLocationAlias(a.str("place"))
        let me = await here(useHere)
        let lat: Double, lon: Double, name: String
        if !useHere, let p = a.str("place") {
            let item = try await resolve(p, near: nil)
            lat = item.location.coordinate.latitude; lon = item.location.coordinate.longitude; name = item.name ?? p
        } else if let me {
            lat = me.coordinate.latitude; lon = me.coordinate.longitude
            if let r = reverse(me),
               let item = try? await r.mapItems.first,
               let city = item.addressRepresentations?.cityName ?? item.addressRepresentations?.cityWithContext,
               !city.isEmpty {
                name = city
            } else {
                name = "当前位置"
            }
        }
        else { throw fail("请告诉我城市，或允许 iTalk 使用位置") }
        let days = a.int("days") ?? 3

        let w: NormalizedWeather
        if let primary = try? await fetchOpenMeteo(lat: lat, lon: lon, days: days) {
            w = primary
        } else if let second = try? await fetchWttr(lat: lat, lon: lon, days: days) {
            w = second
        } else {
            w = try await fetchMetNo(lat: lat, lon: lon, days: days)
        }

        let nowWeather = codes[w.code] ?? "多云"
        var forecast: [JSONValue] = []
        var dayFacts: [ToolOutput.Fact] = []
        for (i, d) in w.days.enumerated() {
            let maxV = d.max.map { "\(Int($0.rounded()))" } ?? ""
            let minV = d.min.map { "\(Int($0.rounded()))" } ?? ""
            let rainV = d.rain.map { "\(Int($0.rounded()))" } ?? ""
            forecast.append(.object([
                "date": .string(d.date),
                "weather": .string(codes[d.code] ?? "多云"),
                "max": d.max.map { .number($0) } ?? .null,
                "min": d.min.map { .number($0) } ?? .null,
                "rainChance": d.rain.map { .number($0) } ?? .null,
            ]))
            if i < 4 {
                dayFacts.append(.init("day\(i)", "\(d.date)|\(d.code)|\(minV)|\(maxV)|\(rainV)"))
            }
        }
        var o: [String: JSONValue] = [
            "place": .string(name),
            "now": .object([
                "temperature": .number(w.temp),
                "feelsLike": w.feelsLike.map { .number($0) } ?? .null,
                "humidity": w.humidity.map { .number($0) } ?? .null,
                "weather": .string(nowWeather),
                "windKmh": w.windKmh.map { .number($0) } ?? .null,
                "precipitationMm": w.precipMm.map { .number($0) } ?? .null,
            ]),
            "daily": .array(forecast),
            "source": .string(w.source),
        ]
        if let aqiUS = w.aqiUS {
            o["air"] = .object([
                "aqiUS": .number(Double(aqiUS)),
                "pm2_5": w.pm25.map { .number($0) } ?? .null,
                "pm10": w.pm10.map { .number($0) } ?? .null,
            ])
        }
        var facts: [ToolOutput.Fact] = [
            .init("__card", "weather"),
            .init("place", name),
            .init("condition", nowWeather),
            .init("weatherCode", "\(w.code)"),
            .init("temp", "\(Int(w.temp.rounded()))"),
        ]
        if let fl = w.feelsLike { facts.append(.init("feelsLike", "\(Int(fl.rounded()))")) }
        if let hm = w.humidity { facts.append(.init("humidity", "\(Int(hm.rounded()))%")) }
        if let wd = w.windKmh { facts.append(.init("wind", "\(Int(wd.rounded())) km/h")) }
        if let hi = w.days.first?.max { facts.append(.init("high", "\(Int(hi.rounded()))")) }
        if let lo = w.days.first?.min { facts.append(.init("low", "\(Int(lo.rounded()))")) }
        if let aqiUS = w.aqiUS { facts.append(.init("aqi", "\(aqiUS)")) }
        facts.append(contentsOf: dayFacts)
        return ToolOutput(value: .object(o),
                          summary: "\(name)：\(nowWeather) \(Int(w.temp.rounded()))°C",
                          facts: facts)
    }
}
