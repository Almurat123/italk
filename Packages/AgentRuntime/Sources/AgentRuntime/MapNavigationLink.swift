import Foundation

/// All map handoffs use a concrete point; no place-name-only route fallback.
public enum MapNavigationLink {
    public static func valid(latitude: Double, longitude: Double) -> Bool {
        latitude.isFinite && longitude.isFinite && abs(latitude) <= 90 && abs(longitude) <= 180
    }

    public static func url(app: String, name: String, latitude: Double, longitude: Double,
                           navigate: Bool, mode: String = "driving", mainlandMapData: Bool = false) -> URL? {
        guard valid(latitude: latitude, longitude: longitude),
              ["driving", "walking", "transit"].contains(mode) else { return nil }
        let lat = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), latitude)
        let lon = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), longitude)
        var c = URLComponents()
        var query: [(String, String)]
        switch app {
        case "amap":
            c.scheme = "iosamap"; c.host = navigate ? "path" : "viewMap"
            // China MapKit POIs are supplied by the regional map data provider.
            // Do not run a second geocoding search by name.
            query = [("sourceApplication", "iTalk"), ("dev", mainlandMapData ? "0" : "1")]
            if navigate {
                query += [("dlat", lat), ("dlon", lon), ("dname", name),
                          ("t", ["walking": "2", "transit": "1"][mode] ?? "0")]
            } else { query += [("lat", lat), ("lon", lon), ("poiname", name)] }
        case "baidu":
            c.scheme = "baidumap"; c.host = "map"; c.path = navigate ? "/direction" : "/marker"
            query = [("coord_type", mainlandMapData ? "gcj02" : "wgs84"), ("src", "ios.italk.assistant")]
            if navigate {
                query += [("destination", "\(lat),\(lon)"), ("mode", mode)]
            } else { query += [("location", "\(lat),\(lon)"), ("title", name), ("content", name)] }
        case "apple":
            c.scheme = "https"; c.host = "maps.apple.com"; c.path = "/"
            query = navigate ? [("daddr", "\(lat),\(lon)"), ("dirflg", ["walking": "w", "transit": "r"][mode] ?? "d")]
                             : [("ll", "\(lat),\(lon)"), ("q", name)]
        default: return nil
        }
        c.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        // A literal + in a name must not be interpreted as a form-space.
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url
    }
}
