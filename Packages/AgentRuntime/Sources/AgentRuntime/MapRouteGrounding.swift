import Foundation

/// Native map parameter recovery is not skill routing. The full catalog stays visible.
public enum MapRouteGrounding {
    static let homeAliases: Set<String> = ["家", "我家", "我的家", "家庭地址", "home", "my home", "回家"]
    private static let currentAliases: Set<String> = ["当前位置", "这里", "我这里", "本地", "附近", "我附近", "所在地", "当前", "current", "here", "my location", "current location"]
    /// Canonical identity for semantic origins, not a geocoded address. A display
    /// annotation after an explicit current-location alias is not a new place.
    public static func originIdentity(_ raw: String?) -> String {
        let text = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let folded = text.lowercased()
        if folded.isEmpty || currentAliases.contains(folded) { return "当前位置" }
        if homeAliases.contains(folded) { return "家" }
        if let opening = folded.firstIndex(where: { $0 == "(" || $0 == "（" }),
           folded.last == ")" || folded.last == "）" {
            let head = folded[..<opening].trimmingCharacters(in: .whitespacesAndNewlines)
            if currentAliases.contains(head) { return "当前位置" }
            if homeAliases.contains(head) { return "家" }
        }
        return text
    }
    static func homeOrigin(_ text: String) -> Bool { ["从我家", "从家", "我家出发", "家里出发", "from home", "from my home"].contains { text.lowercased().contains($0) } }
    public static func normalize(_ call: ToolCall, userText: String, evidence: [TaskProgress.Evidence]) -> ToolCall {
        guard ["maps_route", "maps_search"].contains(call.name), var args = call.arguments.object else { return call }
        func alias(_ old: String, _ new: String) {
            guard let value = args[old] else { return }
            if args[new] == nil || args[new] == .null { args[new] = value; args[old] = nil }
            else if args[new] == value { args[old] = nil }
            // Conflicting values are left to strict validation; never pick silently.
        }
        if call.name == "maps_route" {
            for key in ["address1", "origin", "start", "fromAddress"] { alias(key, "from") }
            for key in ["address2", "destination", "end", "toAddress"] { alias(key, "to") }
            for key in ["destinationLatitude", "destinationLat"] { alias(key, "latitude") }
            for key in ["destinationLongitude", "destinationLon", "destinationLng"] { alias(key, "longitude") }
            alias("transportType", "mode")
            // Only discard origin coordinates when they are already known to be
            // the actual current location. Never convert arbitrary origin coordinates.
            if let a = args["originLatitude"]?.number, let b = args["originLongitude"]?.number,
               originIdentity(args["from"]?.string) == "当前位置",
               evidence.contains(where: { $0.succeeded && $0.tool == "location_current" && $0.output?["latitude"]?.number == a && $0.output?["longitude"]?.number == b }) {
                args["originLatitude"] = nil; args["originLongitude"] = nil
            }
        } else { alias("keyword", "query"); alias("q", "query") }
        alias("lat", "latitude"); alias("lon", "longitude"); alias("lng", "longitude")
        for key in ["latitude", "longitude", "from", "nearMe", "mode", "radiusMeters", "limit"] where args[key] == .null { args[key] = nil }
        if call.name == "maps_route" {
            if homeOrigin(userText) { args["from"] = .string("家") }
            else if let from = args["from"]?.string { args["from"] = .string(originIdentity(from)) }
            if let mode = args["mode"]?.string {
                switch mode.lowercased() {
                case "automobile", "car", "drive", "驾车": args["mode"] = .string("driving")
                case "walk", "步行": args["mode"] = .string("walking")
                case "public_transport", "公交": args["mode"] = .string("transit")
                default: break
                }
            }
            func number(_ value: JSONValue?) -> Double? { value?.number ?? value?.string.flatMap(Double.init) }
            if args["to"] == nil, let lat = number(args["latitude"]), let lon = number(args["longitude"]) {
                let places = evidence.filter { $0.succeeded && $0.tool == "maps_search" }.flatMap { $0.output?["results"]?.array ?? [] }
                let names = Set(places.compactMap { place -> String? in
                    guard let x = place["latitude"]?.number, let y = place["longitude"]?.number,
                          abs(x-lat) < 0.000001, abs(y-lon) < 0.000001 else { return nil }
                    return place["name"]?.string
                })
                if names.count == 1, let name = names.first { args["to"] = .string(name) }
            }
            if let to = args["to"]?.string {
                let lat = number(args["latitude"]), lon = number(args["longitude"])
                let places = evidence.filter { $0.succeeded && $0.tool == "maps_search" }.flatMap { $0.output?["results"]?.array ?? [] }
                let matching = places.filter { p in
                    guard let a = p["latitude"]?.number, let b = p["longitude"]?.number,
                          let name = p["name"]?.string, MapNavigationLink.valid(latitude: a, longitude: b) else { return false }
                    return MapPlaceIdentity.matches(to, name: name, address: p["address"]?.string ?? "")
                }
                let unique = Dictionary(grouping: matching, by: { JSONValue.array([$0["latitude"] ?? .null, $0["longitude"] ?? .null]).compactString })
                let verified = matching.first { p in
                    guard let lat, let lon, let a = p["latitude"]?.number, let b = p["longitude"]?.number else { return false }
                    return abs(a-lat) < 0.000001 && abs(b-lon) < 0.000001
                }
                if let place = verified ?? (unique.count == 1 ? matching.first : nil) {
                    args["latitude"] = place["latitude"]; args["longitude"] = place["longitude"]
                } else {
                    // Unverified coordinates cannot silently become a different destination.
                    args["latitude"] = nil; args["longitude"] = nil
                }
            }
        }
        if call.name == "maps_search", args["latitude"] != nil || args["longitude"] != nil {
            let lat = args["latitude"]?.number ?? args["latitude"]?.string.flatMap(Double.init)
            let lon = args["longitude"]?.number ?? args["longitude"]?.string.flatMap(Double.init)
            let places = evidence.filter { $0.succeeded }.flatMap { item -> [JSONValue] in
                if item.tool == "maps_search" { return item.output?["results"]?.array ?? [] }
                if item.tool == "location_current", let value = item.output { return [value] }
                return []
            }
            if !places.contains(where: { p in
                guard let lat, let lon, let a = p["latitude"]?.number, let b = p["longitude"]?.number else { return false }
                return MapNavigationLink.valid(latitude: lat, longitude: lon) && abs(lat-a) < 0.000001 && abs(lon-b) < 0.000001
            }) { args["latitude"] = nil; args["longitude"] = nil }
        }
        return ToolCall(id: call.id, name: call.name, arguments: .object(args))
    }
    /// Reconcile a failed route attempt only with real evidence for the same
    /// origin, destination and travel mode. Display aliases/defaults are not
    /// different operations, but a different city or mode is.
    public static func sameOperation(_ failure: TaskProgress.Evidence, _ success: TaskProgress.Evidence) -> Bool {
        guard failure.tool == "maps_route", success.tool == failure.tool,
              let a = failure.arguments, let b = success.arguments,
              let target = a["to"]?.string, let result = success.output,
              let destination = result["destination"],
              let name = destination["name"]?.string,
              let requested = b["to"]?.string,
              originIdentity(a["from"]?.string) == originIdentity(b["from"]?.string),
              (a["mode"]?.string ?? "driving") == (result["mode"]?.string ?? b["mode"]?.string ?? "driving"),
              MapPlaceIdentity.matches(target, name: name, address: destination["address"]?.string ?? ""),
              MapPlaceIdentity.matches(requested, name: name, address: destination["address"]?.string ?? ""),
              answer(result) != nil else { return false }
        if let x = a["latitude"]?.number, let y = a["longitude"]?.number {
            guard let u = destination["latitude"]?.number, let v = destination["longitude"]?.number,
                  abs(x-u) < 0.00001, abs(y-v) < 0.00001 else { return false }
        }
        return true
    }
    public static func answer(_ value: JSONValue) -> String? {
        guard let n = value["minutes"]?.number, n.isFinite, n >= 0, n < 1_000_000,
              let km = value["km"]?.number, km.isFinite, km >= 0,
              let destination = value["destination"]?["name"]?.string, !destination.isEmpty,
              let origin = value["originLabel"]?.string, !origin.isEmpty else { return nil }
        let mins = Int(n.rounded()), h = mins / 60, m = mins % 60
        let duration = h > 0 ? "\(h)小时" + (m > 0 ? "\(m)分钟" : "") : "\(m)分钟"
        let mode = ["walking": "步行", "transit": "公交" ][value["mode"]?.string ?? ""] ?? "驾车"
        let d = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), km)
        let prefix = value["originSource"]?.string == "current_location_home_fallback" ? "还未确定你的家，先按当前位置估算。" : ""
        return prefix + "从\(origin)到\(destination)，\(mode)约\(duration)，约\(d)公里。"
    }
    /// Only a simple single route query can end without another model step. Multi-intent work stays with the model.
    static func standaloneAnswer(_ run: RunSnapshot) -> String? {
        guard let progress = run.taskProgress, progress.ready, progress.criteria.isEmpty,
              let user = run.messages.prefix(run.contextCount ?? run.messages.count).last(where: { $0.role == .user })?.text else { return nil }
        let q = user.lowercased()
        guard ["多久", "多远", "多少分钟", "多少公里", "耗时", "how long", "how far"].contains(where: q.contains),
              !["然后", "顺便", "同时", "并且", "比较", "分别", "导航", "提醒", "以及", " and ", " then "].contains(where: q.contains),
              progress.evidence.allSatisfy({ ["maps_route", "maps_search", "location_current"].contains($0.tool) }) else { return nil }
        let routes = progress.evidence.filter { $0.succeeded && $0.tool == "maps_route" }
        guard routes.count == 1, let data = routes.first?.output else { return nil }
        return answer(data)
    }
}
