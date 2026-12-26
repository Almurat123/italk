import Foundation

/// Presentation is data only. A skill may map actual response fields to a
/// fixed native view; it cannot ship SwiftUI, execute actions or inject a URL.
public enum ServiceCardKind: String, Codable, Sendable, CaseIterable {
    case productComparison = "product_comparison"
    case logistics
    case merchant
    case ride
    case travel
    case content
    case workspace
    case payment
    case mapPlaces = "map_places"
    case serviceResponse = "service_response"
}

public struct ServiceCardPayload: Codable, Sendable, Equatable {
    /// Only a provider-owned coordinate; never reinterpret it as GPS or MapKit evidence.
    public struct PlacePoint: Codable, Sendable, Equatable {
        public enum CoordinateSystem: String, Codable, Sendable { case gcj02, bd09ll }
        public let latitude: Double
        public let longitude: Double
        public let system: CoordinateSystem
        public init?(latitude: Double, longitude: Double, system: CoordinateSystem) {
            guard MapNavigationLink.valid(latitude: latitude, longitude: longitude),
                  latitude != 0 || longitude != 0 else { return nil }
            self.latitude = latitude; self.longitude = longitude; self.system = system
        }
        public func markerURL(name: String, address: String, providerHost: String) -> URL? {
            guard MapNavigationLink.valid(latitude: latitude, longitude: longitude),
                  latitude != 0 || longitude != 0, !name.isEmpty else { return nil }
            if providerHost == "restapi.amap.com", system == .gcj02 {
                return MapNavigationLink.url(app: "amap", name: name, latitude: latitude, longitude: longitude,
                                             navigate: false, mainlandMapData: true)
            }
            guard providerHost == "api.map.baidu.com", system == .bd09ll else { return nil }
            var url = URLComponents()
            url.scheme = "baidumap"; url.host = "map"; url.path = "/marker"
            let posix = Locale(identifier: "en_US_POSIX")
            let coordinates = String(format: "%.6f,%.6f", locale: posix, latitude, longitude)
            url.queryItems = [.init(name: "location", value: coordinates), .init(name: "coord_type", value: "bd09ll"),
                              .init(name: "title", value: name), .init(name: "content", value: address.isEmpty ? name : address),
                              .init(name: "src", value: "ios.italk.assistant")]
            url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            return url.url
        }
    }
    public struct Row: Codable, Sendable, Equatable {
        public var title: String
        public var subtitle: String?
        public var value: String?
        public var detail: String?
        public var point: PlacePoint? = nil
        public init(title: String, subtitle: String? = nil, value: String? = nil, detail: String? = nil, point: PlacePoint? = nil) {
            self.point = point
            self.title = title; self.subtitle = subtitle; self.value = value; self.detail = detail
        }
    }
    public var kind: ServiceCardKind
    public var provider: String
    public var host: String
    public var title: String
    public var subtitle: String?
    public var metric: String?
    public var status: String?
    public var detail: String?
    public var rows: [Row]
    public var totalRows: Int
    public init(kind: ServiceCardKind, provider: String, host: String, title: String,
                subtitle: String? = nil, metric: String? = nil, status: String? = nil,
                detail: String? = nil, rows: [Row] = [], totalRows: Int? = nil) {
        self.kind = kind; self.provider = provider; self.host = host; self.title = title
        self.subtitle = subtitle; self.metric = metric; self.status = status; self.detail = detail
        self.rows = rows; self.totalRows = totalRows ?? rows.count
    }
    public var facts: [ToolOutput.Fact] {
        guard let bytes = try? AgentCoding.encoder().encode(self), bytes.count <= 24_000,
              let raw = String(data: bytes, encoding: .utf8) else { return [] }
        return [.init("__card", "service_card"), .init("__serviceCard", raw)]
    }
    public static func decode(_ raw: String?) -> Self? {
        guard let raw, raw.utf8.count <= 24_000,
              let result = try? AgentCoding.decoder().decode(Self.self, from: Data(raw.utf8)),
              !result.title.isEmpty, !result.provider.isEmpty, result.rows.count <= 8,
              result.totalRows >= result.rows.count else { return nil }
        return result
    }
}

/// Paths are JSON pointers relative to the provider's parsed response (or a
/// row object). A provider must explicitly declare its business success
/// value. HTTP 200 alone is not proof of a delivery, payment or booking.
public struct ServiceCardMapping: Codable, Sendable, Equatable {
    public var kind: ServiceCardKind
    public var successPath: String
    public var successValue: JSONValue
    public var fields: [String: String]
    public var fixedTitle: String? = nil
    public var rowsPath: String?
    public var rowFields: [String: String]?

    public var isValid: Bool {
        let keys: Set<String> = ["title", "subtitle", "metric", "status", "detail"]
        let rowKeys: Set<String> = ["title", "subtitle", "value", "detail"]
        guard kind != .serviceResponse, (fields["title"] != nil || (fixedTitle.map { !$0.isEmpty && $0.count <= 80 } ?? false)),
              Set(fields.keys).isSubset(of: keys),
              Self.validPointer(successPath), Self.scalar(successValue) != nil,
              fields.values.allSatisfy(Self.validPointer) else { return false }
        if let rowsPath {
            guard Self.validPointer(rowsPath), let rowFields, rowFields["title"] != nil,
                  Set(rowFields.keys).isSubset(of: rowKeys),
                  rowFields.values.allSatisfy(Self.validPointer) else { return false }
        } else if rowFields != nil { return false }
        return true
    }
    private static func validPointer(_ s: String) -> Bool {
        guard s.hasPrefix("/"), s.utf8.count <= 180 else { return false }
        let segments = s.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        return segments.count <= 10 && segments.allSatisfy { segment in
            let key = segment.lowercased().replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "")
            return !segment.isEmpty && !segment.hasPrefix("__") &&
                !["token", "secret", "password", "authorization", "apikey", "cookie", "credential", "signature", "privatekey"].contains(where: { key.contains($0) })
        }
    }
    private static func scalar(_ value: JSONValue) -> String? {
        switch value {
        case .string(let s): return s
        case .number(let n): return n.isFinite ? SkillHTTPRender.text(value) : nil
        case .bool(let b): return b ? "true" : "false"
        default: return nil
        }
    }
    public func accepts(_ response: JSONValue) -> Bool {
        isValid && TaskProgress.value(at: successPath, in: response) == successValue
    }
    public func project(_ response: JSONValue, provider: String, host: String, secrets: [String] = []) -> ServiceCardPayload? {
        guard accepts(response) else { return nil }
        func safe(_ value: JSONValue?, limit: Int = 180) -> String? {
            guard let value, let text = Self.scalar(value) else { return nil }
            let clean = SkillPackage.clean(text, keepNewlines: true).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, !secrets.contains(where: { !$0.isEmpty && clean.contains($0) }) else { return nil }
            return String(clean.prefix(limit))
        }
        func field(_ key: String, _ root: JSONValue, _ paths: [String: String]) -> String? {
            paths[key].flatMap { safe(TaskProgress.value(at: $0, in: root)) }
        }
        guard let title = field("title", response, fields) ?? fixedTitle.flatMap({ safe(.string($0)) }) else { return nil }
        let list = rowsPath.flatMap { TaskProgress.value(at: $0, in: response)?.array } ?? []
        let rows = list.prefix(8).compactMap { item -> ServiceCardPayload.Row? in
            let paths = rowFields ?? [:]
            guard let title = field("title", item, paths) else { return nil }
            return .init(title: title, subtitle: field("subtitle", item, paths),
                         value: field("value", item, paths), detail: field("detail", item, paths))
        }
        let subtitle = field("subtitle", response, fields), metric = field("metric", response, fields)
        let status = field("status", response, fields), detail = field("detail", response, fields)
        guard !rows.isEmpty || subtitle != nil || metric != nil || status != nil || detail != nil || (rowsPath != nil && list.isEmpty && rowsPath.flatMap { TaskProgress.value(at: $0, in: response)?.array } != nil) else { return nil }
        return .init(kind: kind, provider: provider, host: host, title: title, subtitle: subtitle,
                     metric: metric, status: status, detail: detail, rows: rows, totalRows: list.count)
    }
}
