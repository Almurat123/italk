import Foundation

/// Place-name matching is native data validation, not memory learning or skill selection.
/// Conservative bilingual aliases preserve the institution number and locality; never substitute another school.
public enum MapPlaceIdentity {
    private static func fold(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased().filter { !$0.isWhitespace && !$0.isPunctuation }
    }
    private static func city(_ value: String) -> String {
        let raw = value.replacingOccurrences(of: "市", with: "")
        let f = fold(raw)
        if ["喀什", "kashgar", "kaxgar", "kashi"].contains(f) { return "kashgar" }
        return fold(raw.applyingTransform(.mandarinToLatin, reverse: false) ?? raw)
    }
    private static func number(_ raw: String) -> Int? {
        if let n = Int(raw) { return n > 0 ? n : nil }
        let digits = Dictionary(uniqueKeysWithValues: zip("零一二三四五六七八九", 0...9))
        let chars = Array(raw.replacingOccurrences(of: "两", with: "二"))
        if chars.count == 1 { return digits[chars[0]] }
        if let t = chars.firstIndex(of: "十"), chars.count <= 3 {
            let tens = t == 0 ? 1 : (digits[chars[0]] ?? -1)
            let units = t == chars.count - 1 ? 0 : (digits[chars[t+1]] ?? -1)
            if tens > 0, units >= 0 { return tens * 10 + units }
        }
        return nil
    }
    private struct School: Equatable { var city: String; var number: Int; var kind: String }
    private static func captures(_ pattern: String, _ text: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]), let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<m.numberOfRanges).map { i in Range(m.range(at: i), in: text).map { String(text[$0]) } ?? "" }
    }
    private static func school(_ value: String) -> School? {
        let s = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if let p = captures(#"^(.+?)市?第?([0-9一二三四五六七八九十两]+)(中学|小学|高中)$"#, s), let n = number(p[1]) {
            return School(city: city(p[0]), number: n, kind: ["中学":"Middle School", "小学":"Primary School", "高中":"High School"][p[2]]!)
        }
        if let p = captures(#"^(.+?)\s+No\.?\s*([0-9]+)\s+(Middle School|Primary School|High School)$"#, s), let n = number(p[1]) {
            return School(city: city(p[0]), number: n, kind: p[2].capitalized)
        }
        return nil
    }
    // IT-1224-R (AppleSkills/FileSkills.swift). An English MapKit result can
    // name the Chinese station requested. Keep the direction and require the
    // complete transit name. An entrance or a nearby address is not the station.
    private static func railwayNames(_ text: String) -> [String] {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let directions = ["东":"East", "西":"West", "南":"South", "北":"North"]
        guard let parts = captures(#"^([\p{Han}]{2,}?)([东西南北]?)(?:火车|铁路)?站$"#, s),
              !["地铁", "汽车", "公交", "客运", "巴士", "高铁", "轻轨"].contains(where: { parts[0].hasSuffix($0) }) else { return [] }
        let base = city(parts[0])
        guard !base.isEmpty else { return [] }
        let prefix = base + (directions[parts[1]].map { " " + $0 } ?? "")
        return [prefix + " Railway Station", prefix + " Train Station"]
    }

    public static func matches(_ query: String, name: String, address: String = "") -> Bool {
        if let q = school(query) { return school(name) == q }
        if query.hasSuffix("站") || name.hasSuffix("站") {
            let chinese = query.hasSuffix("站") ? query : name
            let english = query.hasSuffix("站") ? name : query
            if english.range(of: #"[a-zA-Z]"#, options: .regularExpression) != nil {
                let aliases = railwayNames(chinese)
                if !aliases.isEmpty { return aliases.contains { fold($0) == fold(english) } }
            }
        }
        let q = fold(query.replacingOccurrences(of: "市", with: "")), n = fold(name.replacingOccurrences(of: "市", with: "")), a = fold(address.replacingOccurrences(of: "市", with: ""))
        guard !q.isEmpty else { return false }
        return n == q || (n.count >= 3 && q.contains(n)) || (q.count >= 3 && n.contains(q)) || (!a.isEmpty && (a == q || (q.count >= 5 && a.contains(q))))
    }
    /// Stricter than search relevance: only exact names or a proved bilingual
    /// institution identity. No substring/nearby/address matches for effects.
    public static func sameVerifiedName(_ lhs: String, _ rhs: String) -> Bool {
        if let a = school(lhs), let b = school(rhs) { return a == b }
        let a = lhs.trimmingCharacters(in: .whitespacesAndNewlines)
        return !a.isEmpty && a.caseInsensitiveCompare(rhs.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
    }

    /// A preflight refusal never opened an external app. A later approved
    /// operation can discharge that refusal only with the same verified point
    /// and action options, plus the actual executor's positive receipt.
    /// Do not apply this to execution errors, declines or unknown outcomes.
    static func reconcilesNavigationPreflight(_ failure: TaskProgress.Evidence, _ success: TaskProgress.Evidence) -> Bool {
        guard failure.tool == "maps_open", success.tool == failure.tool,
              failure.phase == .preflightRejected, failure.code == "destination_unverified",
              success.phase == .executionResult, success.succeeded, success.output?["opened"]?.bool == true,
              let a = failure.arguments, let b = success.arguments,
              let from = a["destination"]?.string, let to = b["destination"]?.string,
              sameVerifiedName(from, to),
              let lat = b["latitude"]?.number, let lon = b["longitude"]?.number,
              MapNavigationLink.valid(latitude: lat, longitude: lon),
              (a["app"]?.string ?? "apple") == (b["app"]?.string ?? "apple"),
              (a["mode"]?.string ?? "driving") == (b["mode"]?.string ?? "driving"),
              (a["navigate"]?.bool ?? false) == (b["navigate"]?.bool ?? false) else { return false }
        if a["latitude"] != nil || a["longitude"] != nil {
            guard let x = a["latitude"]?.number, let y = a["longitude"]?.number,
                  MapNavigationLink.valid(latitude: x, longitude: y),
                  abs(x-lat) < 0.000001, abs(y-lon) < 0.000001 else { return false }
        } else {
            // A name alone may refer to multiple locations. Only a numbered
            // institution with an explicit locality is sufficiently identified.
            guard school(from) != nil else { return false }
        }
        return true
    }
    public static func alternatives(_ query: String) -> [String] {
        guard let s = school(query) else { return [] }
        let locality = s.city == "kashgar" ? "Kashgar" : s.city
        return ["\(locality) No.\(s.number) \(s.kind)"]
    }
    /// An explicit destination is allowed to be rephrased, not replaced by an unrelated place after failure.
    public static func preservesDestination(_ proposed: String, userText: String, evidence: [TaskProgress.Evidence]) -> Bool {
        guard let original = evidence.first(where: { $0.tool == "maps_route" && !$0.succeeded })?.arguments?["to"]?.string,
              !original.isEmpty, userText.contains(original) else { return true }
        return matches(original, name: proposed)
    }
}
