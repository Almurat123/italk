import AVFoundation
import CoreImage
import CoreLocation
import MapKit
#if os(iOS)
import MediaPlayer
#endif
import PDFKit
import Photos
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif
import AssistantCore
import AgentRuntime


/// Dispatches a tool step's structured `facts` to its native iOS app-style widget card.
struct NativeToolResultCard: View {
    let title: String
    let symbol: String
    let summary: String
    let facts: [AgentStep.Fact]

    private var map: [String: String] {
        Dictionary(facts.map { ($0.label, $0.value) }, uniquingKeysWith: { _, last in last })
    }

    private static let supportedCardTypes: Set<String> = [
        "weather", "maps_route", "maps_search", "maps_open", "location",
        "calendar", "reminders", "health", "health_sleep", "health_workouts",
        "alarm", "alarm_list", "timer", "notifications",
        "contacts", "messages", "mail", "phone",
        "music", "music_library", "photos", "photos_saved", "vision",
        "device", "motion", "network", "watch",
        "brightness", "flashlight", "bluetooth", "nfc", "clipboard",
        "files", "file_item", "pdf", "audio",
        "home", "home_scene", "translate", "language",
        "app_open", "safari", "shortcut", "calculator", "datetime", "spotlight", "widgets", "service_card",
    ]

    /// True when this step has a dedicated native iOS app widget card (either explicit `__card` or upgradeable legacy weather/route).
    static func supportsNativeCard(symbol: String, summary: String, facts: [AgentStep.Fact]) -> Bool {
        let map = Dictionary(facts.map { ($0.label, $0.value) }, uniquingKeysWith: { _, last in last })
        if let card = map["__card"], supportedCardTypes.contains(card) {
            return true
        }
        if map["minutes"] != nil && map["km"] != nil { return true }
        if symbol == "cloud.sun" && summary.contains("°C") { return true }
        return false
    }

    var body: some View {
        switch map["__card"] {
#if os(iOS)
        case "service_card":
            if let payload = ServiceCardPayload.decode(map["__serviceCard"]) {
                NativeServiceResultCard(payload: payload)
            } else {
                LocalizedFallbackFactsCard(title: title, symbol: symbol, summary: summary, facts: facts)
            }
#endif
        case "weather":
            NativeWeatherWidgetCard(map: map, facts: facts)
        case "maps_route":
            NativeMapsRouteWidgetCard(map: map)
        case "maps_search":
            NativeMapsSearchWidgetCard(map: map, facts: facts)
        case "maps_open":
            NativeMapsOpenWidgetCard(map: map)
        case "location":
            NativeLocationWidgetCard(map: map)
        case "calendar":
            NativeCalendarWidgetCard(map: map, facts: facts)
        case "reminders":
            NativeRemindersWidgetCard(map: map, facts: facts)
        case "health":
            NativeHealthMetricWidgetCard(map: map)
        case "health_sleep":
            NativeHealthSleepWidgetCard(map: map)
        case "health_workouts":
            NativeWorkoutsWidgetCard(map: map, facts: facts)
        case "alarm", "timer":
            NativeClockWidgetCard(kind: map["__card"] ?? "alarm", map: map)
        case "alarm_list":
            NativeAlarmListWidgetCard(map: map, facts: facts)
        case "notifications":
            NativeNotificationsWidgetCard(map: map, facts: facts)
#if os(iOS)
        case "contacts":
            NativeContactsWidgetCard(map: map, facts: facts)
#endif
        case "messages":
            NativeMessagesWidgetCard(map: map)
        case "mail":
            NativeMailWidgetCard(map: map)
#if os(iOS)
        case "phone":
            NativePhoneWidgetCard(map: map)
#endif
#if os(iOS)
        case "music":
            NativeMusicWidgetCard(map: map)
#endif
#if os(iOS)
        case "music_library":
            NativeMusicLibraryWidgetCard(map: map, facts: facts)
#endif
#if os(iOS)
        case "photos":
            NativePhotosWidgetCard(map: map, facts: facts)
#endif
        case "photos_saved":
            NativePhotosSavedWidgetCard(map: map)
        case "vision":
            NativeVisionWidgetCard(map: map)
        case "device":
            NativeDeviceBatteryWidgetCard(map: map)
        case "motion":
            NativeMotionActivityWidgetCard(map: map)
        case "network":
            NativeNetworkWidgetCard(map: map)
        case "watch":
            NativeWatchWidgetCard(map: map)
#if os(iOS)
        case "brightness":
            NativeControlBrightnessCard(map: map)
#endif
        case "flashlight":
            NativeFlashlightCard(map: map)
        case "bluetooth":
            NativeBluetoothWidgetCard(map: map, facts: facts)
#if os(iOS)
        case "nfc":
            NativeNFCWidgetCard(map: map, facts: facts)
#endif
        case "clipboard":
            NativeClipboardWidgetCard(map: map)
        case "files":
            NativeFilesWidgetCard(map: map, facts: facts)
        case "file_item":
            NativeFileItemWidgetCard(map: map)
#if os(iOS)
        case "pdf":
            NativePDFWidgetCard(map: map, facts: facts)
#endif
        case "audio":
            NativeAudioTranscriptWidgetCard(map: map)
        case "home":
            NativeHomeWidgetCard(map: map, facts: facts)
        case "home_scene":
            NativeHomeSceneWidgetCard(map: map)
        case "translate":
            NativeTranslateWidgetCard(map: map)
        case "language":
            NativeTextAnalyzeWidgetCard(map: map)
#if os(iOS)
        case "app_open":
            NativeAppLauncherWidgetCard(map: map)
#endif
#if os(iOS)
        case "safari":
            NativeSafariLinkWidgetCard(map: map)
#endif
#if os(iOS)
        case "shortcut":
            NativeShortcutWidgetCard(map: map)
#endif
        case "calculator":
            NativeCalculatorWidgetCard(map: map)
        case "datetime":
            NativeDateTimeWidgetCard(map: map)
        case "spotlight":
            NativeSpotlightWidgetCard(map: map, facts: facts)
        case "widgets":
            NativeWidgetsRefreshCard(map: map)
        default:
            // Graceful upgrade for historical traces saved before `__card` metadata was added.
            if map["minutes"] != nil && map["km"] != nil {
                NativeMapsRouteWidgetCard(map: legacyRouteMap)
            } else if symbol == "cloud.sun" && summary.contains("°C") {
                NativeWeatherWidgetCard(map: legacyWeatherMap, facts: [])
            } else {
                LocalizedFallbackFactsCard(title: title, symbol: symbol, summary: summary, facts: facts)
            }
        }
    }

    private var legacyWeatherMap: [String: String] {
        var out = map
        let place = map["place"] ?? summary.components(separatedBy: "：").first ?? "当前位置"
        out["place"] = place
        let rhs = summary.components(separatedBy: "：").dropFirst().joined(separator: "：")
            .trimmingCharacters(in: .whitespaces)
        let parts = rhs.split(separator: " ").map(String.init)
        let cond = parts.first ?? ""
        out["condition"] = cond
        if let tempPart = parts.last(where: { $0.contains("°") }) {
            let digits = tempPart.replacingOccurrences(of: "°C", with: "").replacingOccurrences(of: "°", with: "")
            out["temp"] = digits
        }
        let code: Int = if cond.contains("雷") { 95 }
            else if cond.contains("雪") { 71 }
            else if cond.contains("雨") { 61 }
            else if cond.contains("雾") { 45 }
            else if cond.contains("阴") { 3 }
            else if cond.contains("云") { 2 }
            else { 0 }
        out["weatherCode"] = "\(code)"
        return out
    }

    private var legacyRouteMap: [String: String] {
        var out = map
        if let rawArrival = map["arrival"], rawArrival.count >= 16,
           let tIdx = rawArrival.firstIndex(of: "T") {
            let afterT = rawArrival[rawArrival.index(after: tIdx)...]
            out["arrival"] = String(afterT.prefix(5))
        }
        if out["destination"] == nil {
            let cleaned = summary.replacingOccurrences(of: "到", with: "")
            if let range = cleaned.range(of: "约") {
                out["destination"] = String(cleaned[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            }
        }
        return out
    }
}

// MARK: - 1. Apple Weather Widget Card

private struct NativeWeatherWidgetCard: View {
    let map: [String: String]
    let facts: [AgentStep.Fact]

    private struct DayRow: Identifiable {
        let id: String
        let label: String
        let code: Int
        let low: Int?
        let high: Int?
        let rain: Int?
    }

    private var code: Int { Int(map["weatherCode"] ?? "") ?? 0 }

    private var skyColors: [Color] {
        switch code {
        case 0, 1:
            return [Color(red: 0.17, green: 0.48, blue: 0.87), Color(red: 0.38, green: 0.68, blue: 0.94)]
        case 2:
            return [Color(red: 0.25, green: 0.49, blue: 0.74), Color(red: 0.49, green: 0.67, blue: 0.84)]
        case 3, 45, 48:
            return [Color(red: 0.34, green: 0.43, blue: 0.54), Color(red: 0.53, green: 0.62, blue: 0.71)]
        case 51...67, 80...82, 95...99:
            return [Color(red: 0.19, green: 0.28, blue: 0.39), Color(red: 0.34, green: 0.45, blue: 0.57)]
        case 71...77, 85, 86:
            return [Color(red: 0.42, green: 0.52, blue: 0.63), Color(red: 0.63, green: 0.72, blue: 0.82)]
        default:
            return [Color(red: 0.22, green: 0.51, blue: 0.84), Color(red: 0.44, green: 0.69, blue: 0.91)]
        }
    }

    private static func weatherSymbol(for code: Int) -> String {
        switch code {
        case 0: return "sun.max.fill"
        case 1, 2: return "cloud.sun.fill"
        case 3: return "cloud.fill"
        case 45, 48: return "cloud.fog.fill"
        case 51...55: return "cloud.drizzle.fill"
        case 61...67, 80...82: return "cloud.rain.fill"
        case 71...77, 85, 86: return "cloud.snow.fill"
        case 95...99: return "cloud.bolt.rain.fill"
        default: return "cloud.sun.fill"
        }
    }

    private var days: [DayRow] {
        let isoFmt = DateFormatter(); isoFmt.dateFormat = "yyyy-MM-dd"
        let wkFmt = DateFormatter(); wkFmt.locale = Locale(identifier: "zh_CN"); wkFmt.dateFormat = "EEE"
        return facts
            .filter { $0.label.hasPrefix("day") }
            .compactMap { fact -> DayRow? in
                let parts = fact.value.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                guard parts.count >= 4 else { return nil }
                let idx = Int(fact.label.dropFirst(3)) ?? 0
                let label: String
                if idx == 0 { label = "今天" }
                else if idx == 1 { label = "明天" }
                else if let d = isoFmt.date(from: parts[0]) { label = wkFmt.string(from: d) }
                else { label = parts[0] }
                return DayRow(
                    id: fact.label,
                    label: label,
                    code: Int(parts[1]) ?? 0,
                    low: Int(parts[2]),
                    high: Int(parts[3]),
                    rain: parts.count >= 5 ? Int(parts[4]) : nil
                )
            }
    }

    var body: some View {
        let place = map["place"] ?? "当前位置"
        let temp = map["temp"] ?? "--"
        let condition = map["condition"] ?? ""
        let high = map["high"]
        let low = map["low"]
        let forecastDays = days
        let weekMin = forecastDays.compactMap(\.low).min() ?? 0
        let weekMax = max(weekMin + 1, forecastDays.compactMap(\.high).max() ?? 30)

        VStack(alignment: .leading, spacing: 12) {
            // Top hero row — mirrors iOS Weather Widget header
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(place)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Image(systemName: "location.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    Text("\(temp)°")
                        .font(.system(size: 46, weight: .light, design: .default))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 4) {
                    Image(systemName: Self.weatherSymbol(for: code))
                        .font(.system(size: 28))
                        .symbolRenderingMode(.multicolor)
                        .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
                    if !condition.isEmpty {
                        Text(condition)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.white)
                    }
                    if let high, let low {
                        Text("最高\(high)°  最低\(low)°")
                            .font(.caption.weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.86))
                    }
                }
            }

            // 3-day forecast rows with Apple Weather temperature range bars
            if !forecastDays.isEmpty {
                Rectangle()
                    .fill(Color.white.opacity(0.18))
                    .frame(height: 0.5)

                VStack(spacing: 7) {
                    ForEach(forecastDays.prefix(3)) { day in
                        HStack(spacing: 8) {
                            Text(day.label)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 34, alignment: .leading)

                            Image(systemName: Self.weatherSymbol(for: day.code))
                                .font(.system(size: 14))
                                .symbolRenderingMode(.multicolor)
                                .frame(width: 22, alignment: .center)

                            Text(day.low.map { "\($0)°" } ?? "--")
                                .font(.caption.weight(.medium).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.76))
                                .frame(width: 28, alignment: .trailing)

                            GeometryReader { geo in
                                let span = CGFloat(weekMax - weekMin)
                                let startFrac = CGFloat((day.low ?? weekMin) - weekMin) / span
                                let endFrac = CGFloat((day.high ?? weekMax) - weekMin) / span
                                let barW = max(8, geo.size.width * max(0.08, endFrac - startFrac))
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.black.opacity(0.18))
                                    Capsule()
                                        .fill(
                                            LinearGradient(
                                                colors: [Color(red: 0.36, green: 0.80, blue: 0.98), Color(red: 0.99, green: 0.78, blue: 0.31)],
                                                startPoint: .leading,
                                                endPoint: .trailing
                                            )
                                        )
                                        .frame(width: barW)
                                        .offset(x: geo.size.width * startFrac)
                                }
                            }
                            .frame(height: 4.5)

                            Text(day.high.map { "\($0)°" } ?? "--")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.white)
                                .frame(width: 28, alignment: .trailing)
                        }
                    }
                }
            }

            // Quiet detail metrics strip (Feels like / Humidity / Wind / AQI)
            let metaParts: [String] = [
                map["feelsLike"].map { "体感 \($0)°" },
                map["humidity"].map { "湿度 \($0)" },
                map["wind"].map { "风速 \($0)" },
                map["aqi"].map { "AQI \($0)" },
            ].compactMap { $0 }
            if !metaParts.isEmpty {
                Text(metaParts.joined(separator: " · "))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white.opacity(0.82))
                    .lineLimit(1)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(colors: skyColors, startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("result.facts")
    }
}

#if os(iOS)
// MARK: - Cached Static Map Snapshotter (Zero Live Metal MKMapView in ScrollView)

struct StaticMapPin: Hashable {
    enum Style: Hashable {
        case blueDot
        case marker(symbol: String, colorName: String)
    }
    let lat: Double
    let lon: Double
    let style: Style

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    var uiColor: UIColor {
        switch style {
        case .blueDot: return .systemBlue
        case .marker(_, let name):
            switch name {
            case "red": return .systemRed
            case "orange": return .systemOrange
            case "brown": return .systemBrown
            case "indigo": return .systemIndigo
            case "pink": return .systemPink
            case "green": return .systemGreen
            default: return .systemBlue
            }
        }
    }
}

@MainActor private final class StaticMapSnapshotCache {
    static let shared = StaticMapSnapshotCache()
    private let cache = NSCache<NSString, UIImage>()

    private init() {
        cache.countLimit = 48
    }

    func image(for key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    func store(_ image: UIImage, for key: String) {
        cache.setObject(image, forKey: key as NSString)
    }
}

/// Renders real Apple Maps tiles + crisp pins via `MKMapSnapshotter` into a cached `UIImage`,
/// avoiding live Metal `MKMapView` surfaces inside the chat `ScrollView` for locked 120fps scrolling & sidebar drags.
struct StaticMapSnapshotView: View {
    let region: MKCoordinateRegion
    let pins: [StaticMapPin]
    let height: CGFloat
    var showsPOIs: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @State private var snapshot: UIImage?
    @State private var measuredWidth: CGFloat = 0

    private func cacheKey(width: CGFloat) -> String {
        let rw = Int((width / 8).rounded()) * 8
        let rh = Int(height.rounded())
        let c = region.center, s = region.span
        let pinSig = pins.prefix(12).map {
            String(format: "%.4f,%.4f,%@", $0.lat, $0.lon, "\($0.style)")
        }.joined(separator: "|")
        return String(format: "%.4f,%.4f,%.4f,%.4f,%dx%d,%@,%d,%@",
                      c.latitude, c.longitude, s.latitudeDelta, s.longitudeDelta,
                      rw, rh, colorScheme == .dark ? "d" : "l", showsPOIs ? 1 : 0, pinSig)
    }

    var body: some View {
        ZStack {
            if let snapshot {
                Image(uiImage: snapshot)
                    .resizable()
                    .scaledToFill()
            } else {
                Color(uiColor: .tertiarySystemGroupedBackground)
                    .overlay {
                        Image(systemName: "map")
                            .font(.title3)
                            .foregroundStyle(.quaternary)
                    }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .clipped()
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
            if abs(w - measuredWidth) >= 8 { measuredWidth = w }
        }
        .task(id: measuredWidth > 10 ? cacheKey(width: measuredWidth) : "") {
            guard measuredWidth > 10 else { return }
            let key = cacheKey(width: measuredWidth)
            if let cached = StaticMapSnapshotCache.shared.image(for: key) {
                snapshot = cached
                return
            }
            let opts = MKMapSnapshotter.Options()
            opts.region = region
            opts.size = CGSize(width: measuredWidth, height: height)
            opts.scale = min(3, max(2, displayScale))
            opts.traitCollection = UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light)
            opts.pointOfInterestFilter = showsPOIs ? .includingAll : .excludingAll
            let snapshotter = MKMapSnapshotter(options: opts)
            do {
                let result = try await snapshotter.start()
                let rendered = Self.drawPins(pins, onto: result)
                StaticMapSnapshotCache.shared.store(rendered, for: key)
                if !Task.isCancelled { snapshot = rendered }
            } catch {
                // Keep quiet placeholder if offline or cancelled
            }
        }
    }

    private static func drawPins(_ pins: [StaticMapPin], onto snap: MKMapSnapshotter.Snapshot) -> UIImage {
        let base = snap.image
        let renderer = UIGraphicsImageRenderer(size: base.size)
        return renderer.image { ctx in
            base.draw(at: .zero)
            let cg = ctx.cgContext
            for pin in pins {
                let pt = snap.point(for: pin.coordinate)
                guard pt.x >= -24, pt.y >= -24, pt.x <= base.size.width + 24, pt.y <= base.size.height + 24 else { continue }
                switch pin.style {
                case .blueDot:
                    cg.setFillColor(UIColor.systemBlue.withAlphaComponent(0.22).cgColor)
                    cg.fillEllipse(in: CGRect(x: pt.x - 14, y: pt.y - 14, width: 28, height: 28))
                    cg.setFillColor(UIColor.white.cgColor)
                    cg.fillEllipse(in: CGRect(x: pt.x - 8, y: pt.y - 8, width: 16, height: 16))
                    cg.setFillColor(UIColor.systemBlue.cgColor)
                    cg.fillEllipse(in: CGRect(x: pt.x - 5.5, y: pt.y - 5.5, width: 11, height: 11))
                case .marker(let symbol, _):
                    let r: CGFloat = 13
                    let circleRect = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
                    cg.saveGState()
                    cg.setShadow(offset: CGSize(width: 0, height: 2), blur: 4, color: UIColor.black.withAlphaComponent(0.28).cgColor)
                    cg.setFillColor(UIColor.white.cgColor)
                    cg.fillEllipse(in: circleRect.insetBy(dx: -1.5, dy: -1.5))
                    cg.setFillColor(pin.uiColor.cgColor)
                    cg.fillEllipse(in: circleRect)
                    cg.restoreGState()
                    let cfg = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
                    if let sym = UIImage(systemName: symbol, withConfiguration: cfg)?.withTintColor(.white, renderingMode: .alwaysOriginal) {
                        let s = sym.size
                        sym.draw(in: CGRect(x: pt.x - s.width / 2, y: pt.y - s.height / 2, width: s.width, height: s.height))
                    }
                }
            }
        }
    }
}


#endif
// MARK: - 2. Apple Maps Route Widget Card (Real MapKit)

private struct NativeMapsRouteWidgetCard: View {
    let map: [String: String]
    @Environment(\.openURL) private var openURL

    private var modeInfo: (label: String, symbol: String, dirFlag: String) {
        switch map["mode"] {
        case "walking": return ("步行", "figure.walk", "w")
        case "transit": return ("公交", "tram.fill", "r")
        default: return ("驾车", "car.fill", "d")
        }
    }

    private var formattedDuration: String {
        guard let mins = Int(map["minutes"] ?? "") else { return map["minutes"] ?? "--" }
        if mins >= 60 {
            let h = mins / 60
            let m = mins % 60
            return m == 0 ? "\(h) 小时" : "\(h) 小时 \(m) 分钟"
        }
        return "\(mins) 分钟"
    }

    private var destCoord: CLLocationCoordinate2D? {
        guard let lat = Double(map["lat"] ?? ""), let lon = Double(map["lon"] ?? "") else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    private var originCoord: CLLocationCoordinate2D? {
        guard let lat = Double(map["originLat"] ?? ""), let lon = Double(map["originLon"] ?? "") else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    private var region: MKCoordinateRegion? {
        guard let dest = destCoord else { return nil }
        if let orig = originCoord {
            let center = CLLocationCoordinate2D(
                latitude: (dest.latitude + orig.latitude) / 2,
                longitude: (dest.longitude + orig.longitude) / 2
            )
            let latDelta = max(0.012, abs(dest.latitude - orig.latitude) * 1.65)
            let lonDelta = max(0.012, abs(dest.longitude - orig.longitude) * 1.65)
            return MKCoordinateRegion(center: center, span: MKCoordinateSpan(latitudeDelta: latDelta, longitudeDelta: lonDelta))
        }
        return MKCoordinateRegion(center: dest, span: MKCoordinateSpan(latitudeDelta: 0.018, longitudeDelta: 0.018))
    }

    private var appleMapsURL: URL? {
        guard let c = destCoord else { return nil }
        return MapNavigationLink.url(app: "apple", name: map["destination"] ?? "",
            latitude: c.latitude, longitude: c.longitude, navigate: true, mode: map["mode"] ?? "driving")
    }

    var body: some View {
        let destName = map["destination"] ?? "目的地"
        let address = map["address"] ?? ""
        let km = map["km"]
        let arrival = map["arrival"]

        VStack(alignment: .leading, spacing: 0) {
            if let region, let destCoord {
                let routePins: [StaticMapPin] = {
                    var list: [StaticMapPin] = []
                    if let originCoord {
                        list.append(StaticMapPin(lat: originCoord.latitude, lon: originCoord.longitude, style: .blueDot))
                    }
                    list.append(StaticMapPin(lat: destCoord.latitude, lon: destCoord.longitude, style: .marker(symbol: "mappin", colorName: "red")))
                    return list
                }()
                ZStack(alignment: .topLeading) {
                    StaticMapSnapshotView(region: region, pins: routePins, height: 132, showsPOIs: false)
                        .allowsHitTesting(false)

                    HStack(spacing: 5) {
                        Image(systemName: modeInfo.symbol)
                            .font(.caption2.weight(.semibold))
                        Text(modeInfo.label)
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(10)
                }
            }

            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(formattedDuration)
                        .font(.title3.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(Color(red: 0.11, green: 0.62, blue: 0.32))
                    let subParts = [
                        km.map { "\($0) 公里" },
                        modeInfo.label,
                        arrival.map { "预计 \($0) 到达" },
                    ].compactMap { $0 }
                    Text(subParts.joined(separator: " · "))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if !destName.isEmpty {
                        Text(address.isEmpty ? destName : "\(destName) · \(address)")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if let url = appleMapsURL {
                    Button { openURL(url) } label: {
                        VStack(spacing: 3) {
                            Image(systemName: "arrow.triangle.turn.up.right.diamond.fill")
                                .font(.subheadline.weight(.semibold))
                            Text("导航")
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .frame(width: 52, height: 48)
                        .background(Color.blue, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(14)
        }
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(ToolCardStyle.stroke, lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("result.facts")
    }
}

// MARK: - 3. Apple Maps Nearby Places Widget Card (Real MapKit)

private struct NativeMapsSearchWidgetCard: View {
    let map: [String: String]
    let facts: [AgentStep.Fact]
    @Environment(\.openURL) private var openURL

    private struct PlaceRow: Identifiable {
        let id: String
        let name: String
        let category: String
        let distanceMeters: Int?
        let address: String
        let coord: CLLocationCoordinate2D?
    }

    private var places: [PlaceRow] {
        facts
            .filter { $0.label.hasPrefix("p") && Int($0.label.dropFirst()) != nil }
            .compactMap { fact -> PlaceRow? in
                let parts = fact.value.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                guard parts.count >= 6, !parts[0].isEmpty else { return nil }
                let coord: CLLocationCoordinate2D? = if let lat = Double(parts[4]), let lon = Double(parts[5]) {
                    CLLocationCoordinate2D(latitude: lat, longitude: lon)
                } else { nil }
                return PlaceRow(
                    id: fact.label,
                    name: parts[0],
                    category: parts[1],
                    distanceMeters: Int(parts[2]),
                    address: parts[3],
                    coord: coord
                )
            }
    }

    private func categoryVisual(_ category: String) -> (symbol: String, tint: Color) {
        let c = category.lowercased()
        if c.contains("restaurant") || c.contains("food") || c.contains("bakery") { return ("fork.knife", .orange) }
        if c.contains("cafe") || c.contains("coffee") { return ("cup.and.saucer.fill", .brown) }
        if c.contains("hotel") { return ("bed.double.fill", .indigo) }
        if c.contains("park") { return ("leaf.fill", .green) }
        if c.contains("hospital") || c.contains("pharmacy") { return ("cross.case.fill", .red) }
        if c.contains("gas") || c.contains("ev") { return ("fuelpump.fill", .blue) }
        if c.contains("store") || c.contains("market") { return ("bag.fill", .pink) }
        return ("mappin", .red)
    }

    private func formatDistance(_ meters: Int?) -> String? {
        guard let meters, meters >= 0 else { return nil }
        if meters < 1000 { return "\(meters) 米" }
        return String(format: "%.1f 公里", Double(meters) / 1000.0)
    }

    private var region: MKCoordinateRegion? {
        let coords = places.compactMap(\.coord)
        guard !coords.isEmpty else { return nil }
        let lats = coords.map(\.latitude), lons = coords.map(\.longitude)
        let minLat = lats.min()!, maxLat = lats.max()!
        let minLon = lons.min()!, maxLon = lons.max()!
        let center = CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2)
        let latDelta = max(0.008, (maxLat - minLat) * 1.55)
        let lonDelta = max(0.008, (maxLon - minLon) * 1.55)
        return MKCoordinateRegion(center: center, span: MKCoordinateSpan(latitudeDelta: latDelta, longitudeDelta: lonDelta))
    }

    private func mapsURL(for place: PlaceRow) -> URL? {
        guard let c = place.coord else { return nil }
        return MapNavigationLink.url(app: "apple", name: place.name,
            latitude: c.latitude, longitude: c.longitude, navigate: false)
    }

    var body: some View {
        let list = places
        VStack(alignment: .leading, spacing: 0) {
            if let region {
                let searchPins: [StaticMapPin] = list.compactMap { place in
                    guard let coord = place.coord else { return nil }
                    let vis = categoryVisual(place.category)
                    let colorName: String = switch vis.tint {
                    case .orange: "orange"
                    case .brown: "brown"
                    case .indigo: "indigo"
                    case .pink: "pink"
                    case .green: "green"
                    case .red: "red"
                    default: "blue"
                    }
                    return StaticMapPin(lat: coord.latitude, lon: coord.longitude, style: .marker(symbol: vis.symbol, colorName: colorName))
                }
                StaticMapSnapshotView(region: region, pins: searchPins, height: 136, showsPOIs: false)
                    .allowsHitTesting(false)
            }

            if !list.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { idx, place in
                        if idx > 0 {
                            Divider().padding(.leading, 52)
                        }
                        let vis = categoryVisual(place.category)
                        Button {
                            if let url = mapsURL(for: place) { openURL(url) }
                        } label: {
                            HStack(spacing: 11) {
                                ZStack {
                                    Circle().fill(vis.tint.opacity(0.15))
                                    Image(systemName: vis.symbol)
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(vis.tint)
                                }
                                .frame(width: 30, height: 30)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(place.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    if !place.address.isEmpty {
                                        Text(place.address)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }

                                Spacer(minLength: 6)

                                if let dist = formatDistance(place.distanceMeters) {
                                    Text(dist)
                                        .font(.caption.weight(.medium).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(ToolCardStyle.stroke, lineWidth: 0.5)
        }
        .accessibilityIdentifier("result.facts")
    }
}

// MARK: - 4. Apple Maps Current Location Card

private struct NativeLocationWidgetCard: View {
    let map: [String: String]

    private var coord: CLLocationCoordinate2D? {
        guard let lat = Double(map["lat"] ?? ""), let lon = Double(map["lon"] ?? "") else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let coord {
                StaticMapSnapshotView(
                    region: MKCoordinateRegion(center: coord, span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)),
                    pins: [StaticMapPin(lat: coord.latitude, lon: coord.longitude, style: .blueDot)],
                    height: 116,
                    showsPOIs: true
                )
                .allowsHitTesting(false)
            }

            HStack(spacing: 10) {
                Image(systemName: "location.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text(map["city"] ?? "当前位置")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    if let addr = map["address"], !addr.isEmpty {
                        Text(addr)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(14)
        }
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(ToolCardStyle.stroke, lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("result.facts")
    }
}

// MARK: - 5. Apple Calendar Widget Card

private struct NativeCalendarWidgetCard: View {
    let map: [String: String]
    let facts: [AgentStep.Fact]
    @Environment(\.openURL) private var openURL

    private struct EventRow: Identifiable {
        let id: String
        let title: String
        let day: String
        let time: String
        let location: String
    }

    private var events: [EventRow] {
        facts
            .filter { $0.label.hasPrefix("e") && Int($0.label.dropFirst()) != nil }
            .compactMap { fact -> EventRow? in
                let parts = fact.value.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                guard parts.count >= 3 else { return nil }
                return EventRow(
                    id: fact.label,
                    title: parts[0],
                    day: parts[1],
                    time: parts[2],
                    location: parts.count >= 4 ? parts[3] : ""
                )
            }
    }

    private var todayWeekday: String {
        let df = DateFormatter(); df.locale = Locale(identifier: "zh_CN"); df.dateFormat = "EEEE"
        return df.string(from: .now)
    }

    private var todayDayNumber: String {
        "\(Calendar.current.component(.day, from: .now))"
    }

    var body: some View {
        let list = events
        let palette: [Color] = [.red, .blue, .orange, .purple]
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(todayWeekday)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.red)
                    Text(todayDayNumber)
                        .font(.system(size: 28, weight: .regular, design: .default))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                }
                Spacer(minLength: 8)
                if let count = map["count"] {
                    Text("\(count) 个日程")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }
                Button {
                    if let url = URL(string: "calshow:\(Int(Date.now.timeIntervalSinceReferenceDate))") { openURL(url) }
                } label: {
                    Image(systemName: "arrow.up.forward")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.red)
                        .frame(width: 24, height: 24)
                        .background(Color.red.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("打开系统日历")
            }

            if let deleted = map["deletedTitle"] {
                HStack(spacing: 8) {
                    Image(systemName: "trash")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("已删除日程 · \(deleted)")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .strikethrough()
                        if let when = map["deletedWhen"], !when.isEmpty {
                            Text(when).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } else if list.isEmpty {
                Text("这段时间没有日程安排")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 8) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { idx, ev in
                        let barColor = palette[idx % palette.count]
                        HStack(spacing: 10) {
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(barColor)
                                .frame(width: 3.5)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ev.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                HStack(spacing: 6) {
                                    Text("\(ev.day) \(ev.time)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    if !ev.location.isEmpty {
                                        Text("· \(ev.location)")
                                            .font(.caption)
                                            .foregroundStyle(.tertiary)
                                            .lineLimit(1)
                                    }
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(barColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(ToolCardStyle.stroke, lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("result.facts")
    }
}

// MARK: - 6. Apple Reminders Widget Card

private struct NativeRemindersWidgetCard: View {
    let map: [String: String]
    let facts: [AgentStep.Fact]
    @Environment(\.openURL) private var openURL

    private struct RemRow: Identifiable {
        let id: String
        let title: String
        let done: Bool
        let due: String
    }

    private var items: [RemRow] {
        facts
            .filter { $0.label.hasPrefix("r") && Int($0.label.dropFirst()) != nil }
            .compactMap { fact -> RemRow? in
                let parts = fact.value.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                guard parts.count >= 2 else { return nil }
                return RemRow(
                    id: fact.label,
                    title: parts[0],
                    done: parts[1] == "1",
                    due: parts.count >= 3 ? parts[2] : ""
                )
            }
    }

    var body: some View {
        let list = items
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                ZStack {
                    Circle().fill(Color.blue)
                    Image(systemName: "list.bullet")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                }
                .frame(width: 24, height: 24)
                Text("提醒事项")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.blue)
                Spacer(minLength: 0)
                if let count = map["count"] {
                    Text(count)
                        .font(.title3.weight(.bold).monospacedDigit())
                        .foregroundStyle(.primary)
                }
                Button {
                    if let url = URL(string: "x-apple-reminderkit://") { openURL(url) }
                } label: {
                    Image(systemName: "arrow.up.forward")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.blue)
                        .frame(width: 24, height: 24)
                        .background(Color.blue.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("打开系统提醒事项")
            }

            if list.isEmpty {
                Text("暂无待办提醒")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { idx, item in
                        if idx > 0 { Divider().padding(.leading, 28) }
                        HStack(spacing: 10) {
                            Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                                .font(.body)
                                .foregroundStyle(item.done ? .blue : .secondary)
                            Text(item.title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(item.done ? .secondary : .primary)
                                .strikethrough(item.done)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if !item.due.isEmpty {
                                Text(item.due)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 7)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(ToolCardStyle.stroke, lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("result.facts")
    }
}

// MARK: - 7. Apple Health Widget Cards

private struct NativeHealthMetricWidgetCard: View {
    let map: [String: String]

    private var style: (symbol: String, tint: Color) {
        switch map["metricId"] {
        case "heartRate", "restingHeartRate", "hrv": return ("heart.fill", Color(red: 1.0, green: 0.18, blue: 0.33))
        case "steps", "distance", "activeEnergy", "flights", "exerciseMinutes": return ("flame.fill", .orange)
        case "oxygen", "respiratoryRate": return ("lungs.fill", .cyan)
        case "weight": return ("scalemass.fill", .purple)
        default: return ("heart.text.square.fill", .pink)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: style.symbol)
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(style.tint)
                Text(map["label"] ?? "健康")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(style.tint)
                Spacer(minLength: 0)
                if let range = map["range"], !range.isEmpty {
                    Text("范围 \(range)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(map["value"] ?? "--")
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                if let unit = map["unit"], !unit.isEmpty {
                    Text(unit)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(style.tint.opacity(0.22), lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("result.facts")
    }
}

private struct NativeHealthSleepWidgetCard: View {
    let map: [String: String]

    var body: some View {
        let total = Int(map["asleepMinutes"] ?? "") ?? 0
        let deep = max(0, Int(map["deepMinutes"] ?? "") ?? 0)
        let core = max(0, Int(map["coreMinutes"] ?? "") ?? 0)
        let rem = max(0, Int(map["remMinutes"] ?? "") ?? 0)
        let sum = max(1, deep + core + rem)
        let hours = total / 60
        let mins = total % 60

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "bed.double.fill")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.cyan)
                Text("睡眠")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.cyan)
                Spacer(minLength: 0)
                if let f = map["fellAsleep"], let w = map["wokeUp"] {
                    Text("\(f) – \(w)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("\(hours)")
                    .font(.system(size: 30, weight: .bold, design: .rounded)).monospacedDigit()
                Text("小时")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Text("\(mins)")
                    .font(.system(size: 30, weight: .bold, design: .rounded)).monospacedDigit()
                Text("分钟")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            }
            GeometryReader { geo in
                HStack(spacing: 2) {
                    RoundedRectangle(cornerRadius: 3).fill(Color.indigo)
                        .frame(width: geo.size.width * CGFloat(deep) / CGFloat(sum))
                    RoundedRectangle(cornerRadius: 3).fill(Color.blue)
                        .frame(width: geo.size.width * CGFloat(core) / CGFloat(sum))
                    RoundedRectangle(cornerRadius: 3).fill(Color.cyan)
                        .frame(width: geo.size.width * CGFloat(rem) / CGFloat(sum))
                }
            }
            .frame(height: 8)
            .clipShape(Capsule())

            HStack(spacing: 12) {
                stageLegend(color: .indigo, label: "深度 \(deep)分")
                stageLegend(color: .blue, label: "核心 \(core)分")
                stageLegend(color: .cyan, label: "快速眼动 \(rem)分")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.cyan.opacity(0.24), lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("result.facts")
    }

    private func stageLegend(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
    }
}

// MARK: - 8. Apple Clock (Alarm / Timer) Widget Card

private struct NativeClockWidgetCard: View {
    let kind: String
    let map: [String: String]

    var body: some View {
        let isTimer = kind == "timer"
        let orange = Color(red: 1.0, green: 0.62, blue: 0.04)
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Image(systemName: isTimer ? "timer" : "alarm.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(orange)
                    Text(map["label"] ?? (isTimer ? "倒计时" : "闹钟"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                Text(isTimer ? (map["duration"] ?? "--") : (map["time"] ?? "--"))
                    .font(.system(size: 32, weight: .light, design: .default))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                if isTimer, let endsAt = map["endsAt"] {
                    Text("预计结束：\(endsAt)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Text(map["status"] ?? (isTimer ? "计时中" : "已开启"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(orange)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(orange.opacity(0.14), in: Capsule())
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(orange.opacity(0.28), lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("result.facts")
    }
}

// MARK: - 9. Apple Contacts Widget Card

#if os(iOS)
private struct NativeContactsWidgetCard: View {
    let map: [String: String]
    let facts: [AgentStep.Fact]
    @Environment(\.openURL) private var openURL

    private struct ContactRow: Identifiable {
        let id: String
        let name: String
        let org: String
        let phone: String
        let email: String
    }

    private var contacts: [ContactRow] {
        facts
            .filter { $0.label.hasPrefix("c") && Int($0.label.dropFirst()) != nil }
            .compactMap { fact -> ContactRow? in
                let parts = fact.value.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                guard parts.count >= 4, !parts[0].isEmpty else { return nil }
                return ContactRow(id: fact.label, name: parts[0], org: parts[1], phone: parts[2], email: parts[3])
            }
    }

    var body: some View {
        let list = contacts
        VStack(alignment: .leading, spacing: 0) {
            if list.isEmpty {
                Text("未找到匹配的联系人")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(14)
            } else {
                ForEach(Array(list.enumerated()), id: \.element.id) { idx, person in
                    if idx > 0 { Divider().padding(.leading, 62) }
                    HStack(spacing: 12) {
                        ZStack {
                            Circle()
                                .fill(LinearGradient(colors: [Color(white: 0.62), Color(white: 0.46)], startPoint: .top, endPoint: .bottom))
                            Text(String(person.name.prefix(1)).uppercased())
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                        }
                        .frame(width: 38, height: 38)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(person.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            let sub = !person.phone.isEmpty ? person.phone : (!person.org.isEmpty ? person.org : person.email)
                            if !sub.isEmpty {
                                Text(sub)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }

                        Spacer(minLength: 6)

                        HStack(spacing: 8) {
                            if !person.phone.isEmpty {
                                let digits = person.phone.filter { $0.isNumber || $0 == "+" }
                                if let sms = URL(string: "sms:\(digits)") {
                                    quickCircle(symbol: "message.fill", tint: .green) { openURL(sms) }
                                }
                                if let tel = URL(string: "tel:\(digits)") {
                                    quickCircle(symbol: "phone.fill", tint: .green) { openURL(tel) }
                                }
                            } else if !person.email.isEmpty, let mail = URL(string: "mailto:\(person.email)") {
                                quickCircle(symbol: "envelope.fill", tint: .blue) { openURL(mail) }
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
            }
        }
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(ToolCardStyle.stroke, lineWidth: 0.5)
        }
        .accessibilityIdentifier("result.facts")
    }

    private func quickCircle(symbol: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 32, height: 32)
                .background(tint.opacity(0.14), in: Circle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 10. Apple Music iOS Now Playing Widget Card

@MainActor private final class MusicWidgetArtworkCache {
    static let shared = MusicWidgetArtworkCache()
    private let coverCache = NSCache<NSString, UIImage>()
    private let backdropCache = NSCache<NSString, UIImage>()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    private init() {
        coverCache.countLimit = 48
        backdropCache.countLimit = 48
    }

    func cachedPair(key: String) -> (cover: UIImage, backdrop: UIImage)? {
        guard let c = coverCache.object(forKey: key as NSString),
              let b = backdropCache.object(forKey: key as NSString) else { return nil }
        return (c, b)
    }

    func prepare(key: String, image: UIImage) -> (cover: UIImage, backdrop: UIImage) {
        if let pair = cachedPair(key: key) { return pair }
        let backdrop = Self.makeAmbientBackdrop(from: image, ciContext: ciContext) ?? image
        coverCache.setObject(image, forKey: key as NSString)
        backdropCache.setObject(backdrop, forKey: key as NSString)
        return (image, backdrop)
    }

    /// Pre-blurs and darkens album artwork ONCE into `NSCache` so scrolling/dragging stays at 120fps
    /// with zero live CoreAnimation `.blur` pass inside the chat `ScrollView`.
    private static func makeAmbientBackdrop(from image: UIImage, ciContext: CIContext) -> UIImage? {
        guard let cg = image.cgImage else { return nil }
        let ci = CIImage(cgImage: cg)
            .transformed(by: CGAffineTransform(scaleX: 64.0 / CGFloat(max(1, cg.width)), y: 64.0 / CGFloat(max(1, cg.height))))
            .clampedToExtent()
            .applyingGaussianBlur(sigma: 10)
            .cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))
        guard let out = ciContext.createCGImage(ci, from: CGRect(x: 0, y: 0, width: 64, height: 64)) else { return nil }
        return UIImage(cgImage: out)
    }
}

private struct NativeMusicWidgetCard: View {
    let map: [String: String]
    @Environment(\.openURL) private var openURL

    @State private var artwork: UIImage?
    @State private var ambientBackdrop: UIImage?
    @State private var liveTitle: String?
    @State private var liveArtist: String?
    @State private var liveAlbum: String?
    @State private var liveState: String?
    @State private var livePosition: Double?
    @State private var liveDuration: Double?
    @State private var tracksActivePlayer = false

    private var initialState: String { map["state"] ?? "stopped" }
    private var effectiveTitle: String { liveTitle ?? map["title"] ?? "Apple Music" }
    private var effectiveArtist: String { liveArtist ?? map["artist"] ?? "" }
    private var effectiveAlbum: String { liveAlbum ?? map["album"] ?? "" }
    private var effectiveState: String { liveState ?? initialState }
    private var isPlaying: Bool { effectiveState == "playing" }
    private var durationSeconds: Double { liveDuration ?? Double(map["duration"] ?? "") ?? 0 }
    private var positionSeconds: Double { livePosition ?? Double(map["position"] ?? "") ?? 0 }

    private var artworkLookupKey: String {
        "\(map["artworkFile"] ?? "")|\(map["persistentId"] ?? "")|\(map["title"] ?? "")|\(map["artist"] ?? "")"
    }

    var body: some View {
        let roseTop = Color(red: 0.98, green: 0.14, blue: 0.28)
        let roseBottom = Color(red: 0.72, green: 0.06, blue: 0.24)
        let subtitleText = [effectiveArtist, effectiveAlbum].filter { !$0.isEmpty }.joined(separator: " — ")

        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                // Square Album Artwork (iOS Apple Music Widget hero element)
                Button { openAppleMusic() } label: {
                    Group {
                        if let artwork {
                            Image(uiImage: artwork)
                                .resizable()
                                .scaledToFill()
                        } else {
                            ZStack {
                                LinearGradient(
                                    colors: [Color.white.opacity(0.24), Color.white.opacity(0.10)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                                Image(systemName: "music.note")
                                    .font(.system(size: 30, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.92))
                            }
                        }
                    }
                    .frame(width: 76, height: 76)
                    .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 15, style: .continuous)
                            .strokeBorder(.white.opacity(0.22), lineWidth: 0.6)
                    }
                    .shadow(color: .black.opacity(0.28), radius: 8, y: 4)
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 4) {
                    // Top status row: Apple Music pill + Now Playing indicator
                    HStack(spacing: 6) {
                        Button { openAppleMusic() } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "applelogo")
                                    .font(.system(size: 10, weight: .semibold))
                                Text("Music")
                                    .font(.caption2.weight(.bold))
                            }
                            .foregroundStyle(.white.opacity(0.95))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.white.opacity(0.18), in: Capsule())
                        }
                        .buttonStyle(.plain)

                        Spacer(minLength: 4)

                        HStack(spacing: 4) {
                            Image(systemName: isPlaying ? "waveform" : (effectiveState == "paused" ? "pause.fill" : "music.note.list"))
                                .font(.system(size: 10, weight: .bold))
                                .symbolEffect(.variableColor.iterative, isActive: isPlaying)
                            Text(isPlaying ? "正在播放" : (effectiveState == "paused" ? "已暂停" : "Apple Music"))
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(.white.opacity(0.88))
                    }

                    Spacer(minLength: 2)

                    Text(effectiveTitle)
                        .font(.system(.title3, design: .default, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    if !subtitleText.isEmpty {
                        Text(subtitleText)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.78))
                            .lineLimit(1)
                    }
                }
            }

            // Progress bar (when track duration is known)
            if durationSeconds > 0 {
                let fraction = min(1, max(0, positionSeconds / durationSeconds))
                VStack(spacing: 5) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(.white.opacity(0.24))
                            Capsule()
                                .fill(.white.opacity(0.92))
                                .frame(width: max(4, geo.size.width * fraction))
                        }
                    }
                    .frame(height: 4)

                    HStack {
                        Text(formatClock(positionSeconds))
                        Spacer()
                        Text("-\(formatClock(max(0, durationSeconds - positionSeconds)))")
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.68))
                }
            }

            // Native iOS Transport Controls + Open Apple Music
            HStack(spacing: 0) {
                Button { skipPrevious() } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: 44, height: 34)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("上一首")

                Spacer(minLength: 8)

                Button { togglePlayPause() } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 22, weight: .bold))
                        .frame(width: 52, height: 36)
                        .background(.white.opacity(0.18), in: Capsule())
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(isPlaying ? "暂停" : "播放")

                Spacer(minLength: 8)

                Button { skipNext() } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: 44, height: 34)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("下一首")

                Spacer(minLength: 14)

                Button { openAppleMusic() } label: {
                    HStack(spacing: 4) {
                        Text("打开音乐")
                            .font(.caption.weight(.semibold))
                        Image(systemName: "arrow.up.forward")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(.white.opacity(0.20), in: Capsule())
                }
            }
            .foregroundStyle(.white)
            .buttonStyle(.plain)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                if let ambientBackdrop {
                    Image(uiImage: ambientBackdrop)
                        .resizable()
                        .scaledToFill()
                    LinearGradient(
                        colors: [Color.black.opacity(0.28), Color.black.opacity(0.56)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                } else {
                    LinearGradient(
                        colors: [roseTop, roseBottom],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    LinearGradient(
                        colors: [Color.white.opacity(0.10), Color.black.opacity(0.18)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(.white.opacity(0.22), lineWidth: 0.6)
        }
        .task(id: artworkLookupKey) {
            await loadArtworkAndSyncPlayer()
        }
        .onReceive(NotificationCenter.default.publisher(for: .MPMusicPlayerControllerNowPlayingItemDidChange)) { _ in
            guard tracksActivePlayer else { return }
            syncFromSystemPlayer(reloadArtwork: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: .MPMusicPlayerControllerPlaybackStateDidChange)) { _ in
            guard tracksActivePlayer else { return }
            syncFromSystemPlayer(reloadArtwork: false)
        }
        .task(id: tracksActivePlayer && isPlaying) {
            guard tracksActivePlayer, isPlaying else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, tracksActivePlayer else { break }
                let player = MPMusicPlayerController.systemMusicPlayer
                let pos = player.currentPlaybackTime
                if pos.isFinite && pos >= 0 { livePosition = pos }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("result.facts")
    }

    private func formatClock(_ totalSeconds: Double) -> String {
        let s = max(0, Int(totalSeconds.rounded()))
        let m = s / 60
        let r = s % 60
        return String(format: "%d:%02d", m, r)
    }

    private func openAppleMusic() {
        if let url = URL(string: "music://") { openURL(url) }
    }

    private func togglePlayPause() {
        let player = MPMusicPlayerController.systemMusicPlayer
        player.beginGeneratingPlaybackNotifications()
        tracksActivePlayer = true
        if isPlaying {
            player.pause()
            liveState = "paused"
        } else {
            player.play()
            liveState = "playing"
        }
    }

    private func skipNext() {
        let player = MPMusicPlayerController.systemMusicPlayer
        player.beginGeneratingPlaybackNotifications()
        tracksActivePlayer = true
        player.skipToNextItem()
        syncFromSystemPlayer(reloadArtwork: true)
    }

    private func skipPrevious() {
        let player = MPMusicPlayerController.systemMusicPlayer
        player.beginGeneratingPlaybackNotifications()
        tracksActivePlayer = true
        player.skipToPreviousItem()
        syncFromSystemPlayer(reloadArtwork: true)
    }

    private func loadArtworkAndSyncPlayer() async {
        let player = MPMusicPlayerController.systemMusicPlayer
        let nowItem = player.nowPlayingItem
        let pidStr = map["persistentId"]
        let matchesNowPlaying: Bool = {
            guard let nowItem else { return false }
            if let pidStr, let pid = UInt64(pidStr), nowItem.persistentID == pid { return true }
            return nowItem.title == map["title"] && (map["artist"] == nil || nowItem.artist == map["artist"])
        }()

        if matchesNowPlaying {
            player.beginGeneratingPlaybackNotifications()
            tracksActivePlayer = true
            syncFromSystemPlayer(reloadArtwork: false)
        }

        if let cached = MusicWidgetArtworkCache.shared.cachedPair(key: artworkLookupKey) {
            artwork = cached.cover
            ambientBackdrop = cached.backdrop
            return
        }

        // 1. Try cached artwork file written by MusicSkills
        var rawImage: UIImage?
        if let file = map["artworkFile"],
           let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let url = caches.appendingPathComponent("music-artwork", isDirectory: true).appendingPathComponent(file)
            if let data = try? Data(contentsOf: url) { rawImage = UIImage(data: data) }
        }

        // 2. Fallback: live nowPlayingItem artwork
        if rawImage == nil, matchesNowPlaying {
            rawImage = nowItem?.artwork?.image(at: CGSize(width: 256, height: 256))
        }

        // 3. Fallback: historical trace lookup in local media library by persistentId or title
        if rawImage == nil, MPMediaLibrary.authorizationStatus() == .authorized {
            if let pidStr, let pid = UInt64(pidStr), pid != 0 {
                let q = MPMediaQuery.songs()
                q.addFilterPredicate(MPMediaPropertyPredicate(value: NSNumber(value: pid), forProperty: MPMediaItemPropertyPersistentID))
                rawImage = q.items?.first?.artwork?.image(at: CGSize(width: 256, height: 256))
            } else if let title = map["title"], !title.isEmpty {
                let q = MPMediaQuery.songs()
                q.addFilterPredicate(MPMediaPropertyPredicate(value: title, forProperty: MPMediaItemPropertyTitle, comparisonType: .equalTo))
                let match = q.items?.first(where: { map["artist"] == nil || $0.artist == map["artist"] }) ?? q.items?.first
                rawImage = match?.artwork?.image(at: CGSize(width: 256, height: 256))
            }
        }

        if let rawImage {
            let pair = MusicWidgetArtworkCache.shared.prepare(key: artworkLookupKey, image: rawImage)
            artwork = pair.cover
            ambientBackdrop = pair.backdrop
        }
    }

    private func syncFromSystemPlayer(reloadArtwork: Bool) {
        let player = MPMusicPlayerController.systemMusicPlayer
        let st: String = switch player.playbackState {
        case .playing: "playing"
        case .paused, .interrupted: "paused"
        default: "stopped"
        }
        liveState = st
        if let item = player.nowPlayingItem {
            if let t = item.title, !t.isEmpty { liveTitle = t }
            liveArtist = item.artist
            liveAlbum = item.albumTitle
            if item.playbackDuration.isFinite && item.playbackDuration > 0 { liveDuration = item.playbackDuration }
            let pos = player.currentPlaybackTime
            if pos.isFinite && pos >= 0 { livePosition = pos }
            if reloadArtwork, let img = item.artwork?.image(at: CGSize(width: 256, height: 256)) {
                let pidKey = item.persistentID != 0 ? "\(item.persistentID)" : (item.title ?? artworkLookupKey)
                let pair = MusicWidgetArtworkCache.shared.prepare(key: pidKey, image: img)
                artwork = pair.cover
                ambientBackdrop = pair.backdrop
            }
        }
    }
}

private struct NativeMusicLibraryWidgetCard: View {
    let map: [String: String]
    let facts: [AgentStep.Fact]
    @Environment(\.openURL) private var openURL

    private struct LibraryRow: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let detail: String
        let artworkFile: String
    }

    private var rows: [LibraryRow] {
        facts
            .filter { $0.label.hasPrefix("m") && Int($0.label.dropFirst()) != nil }
            .compactMap { f -> LibraryRow? in
                let parts = f.value.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                guard !parts.isEmpty, !parts[0].isEmpty else { return nil }
                return LibraryRow(
                    id: f.label,
                    title: parts[0],
                    subtitle: parts.count > 1 ? parts[1] : "",
                    detail: parts.count > 2 ? parts[2] : "",
                    artworkFile: parts.count > 3 ? parts[3] : ""
                )
            }
    }

    private var headerTitle: String {
        if let src = map["sourceLabel"], !src.isEmpty { return src }
        switch map["kind"] {
        case "favorites": return "喜爱的歌曲"
        case "songs": return "资料库歌曲"
        case "albums": return "专辑"
        case "artists": return "歌手"
        default: return "我的歌单"
        }
    }

    var body: some View {
        let rose = Color(red: 0.98, green: 0.14, blue: 0.28)
        let list = rows
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(LinearGradient(colors: [rose, Color(red: 0.80, green: 0.08, blue: 0.24)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    Image(systemName: map["kind"] == "favorites" ? "star.fill" : "music.note.list")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                }
                .frame(width: 24, height: 24)
                Text(headerTitle)
                    .font(.subheadline.weight(.bold))
                Spacer(minLength: 6)
                if let count = map["count"] {
                    Text("\(count) 项")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }
                Button {
                    if let url = URL(string: "music://") { openURL(url) }
                } label: {
                    Image(systemName: "arrow.up.forward")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(rose)
                        .frame(width: 24, height: 24)
                        .background(rose.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
            }

            if list.isEmpty {
                Text("资料库中暂无匹配内容")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { idx, row in
                        if idx > 0 { Divider().padding(.leading, 46) }
                        HStack(spacing: 10) {
                            LibraryArtworkThumb(fileName: row.artworkFile, accent: rose)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.title)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                let sub = [row.subtitle, row.detail].filter { !$0.isEmpty }.joined(separator: " · ")
                                if !sub.isEmpty {
                                    Text(sub)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 6)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(rose.opacity(0.24), lineWidth: 0.5)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("result.facts")
    }
}

private struct LibraryArtworkThumb: View {
    let fileName: String
    let accent: Color
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    accent.opacity(0.14)
                    Image(systemName: "music.note")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)
                }
            }
        }
        .frame(width: 36, height: 36)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .task(id: fileName) {
            guard !fileName.isEmpty else { return }
            if let pair = MusicWidgetArtworkCache.shared.cachedPair(key: fileName) {
                image = pair.cover
                return
            }
            if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
                let url = caches.appendingPathComponent("music-artwork", isDirectory: true).appendingPathComponent(fileName)
                if let data = try? Data(contentsOf: url), let raw = UIImage(data: data) {
                    image = MusicWidgetArtworkCache.shared.prepare(key: fileName, image: raw).cover
                }
            }
        }
    }
}


#endif
// MARK: - 11. Apple Batteries & Device Widget Card

private struct NativeDeviceBatteryWidgetCard: View {
    let map: [String: String]

    var body: some View {
        let pct = max(0, min(100, Int(map["battery"] ?? "") ?? 0))
        let charging = map["charging"] == "charging" || map["charging"] == "full"
        let lowPower = map["lowPower"] == "1"
        let ringColor: Color = lowPower ? .yellow : (pct <= 20 ? .red : .green)

        HStack(spacing: 14) {
            ZStack {
                Circle().stroke(ringColor.opacity(0.20), lineWidth: 5)
                Circle()
                    .trim(from: 0, to: CGFloat(pct) / 100.0)
                    .stroke(ringColor, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: charging ? "bolt.fill" : "iphone")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(charging ? ringColor : .primary)
            }
            .frame(width: 48, height: 48)

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(pct)%")
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    if charging {
                        Text("充电中")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.green)
                    } else if lowPower {
                        Text("低电量模式")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                    }
                }
                let details = [
                    map["system"],
                    map["freeGB"].flatMap { f in map["totalGB"].map { "可用 \(f) / \($0) GB" } ?? "可用 \(f) GB" },
                ].compactMap { $0 }.joined(separator: " · ")
                if !details.isEmpty {
                    Text(details)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(ToolCardStyle.stroke, lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("result.facts")
    }
}

// MARK: - 12. Apple Fitness / Motion Activity Card

private struct NativeMotionActivityWidgetCard: View {
    let map: [String: String]

    private var activityLabel: String? {
        switch map["activity"] {
        case "walking": return "步行中"
        case "running": return "跑步中"
        case "cycling": return "骑行中"
        case "driving": return "乘车中"
        case "stationary": return "静止"
        default: return nil
        }
    }

    var body: some View {
        let flame = Color(red: 1.0, green: 0.36, blue: 0.14)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "figure.walk")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(flame)
                Text("今日步数")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(flame)
                Spacer(minLength: 0)
                if let act = activityLabel {
                    Text(act)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(map["steps"] ?? "0")
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text("步")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                let sub = [
                    map["km"].map { "\($0) 公里" },
                    map["floors"].map { "\($0) 层" },
                ].compactMap { $0 }.joined(separator: " · ")
                if !sub.isEmpty {
                    Text(sub)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(flame.opacity(0.22), lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("result.facts")
    }
}

// MARK: - 13. Apple Settings / Control Center Network Card

private struct NativeNetworkWidgetCard: View {
    let map: [String: String]

    var body: some View {
        let online = map["online"] == "1"
        let iface = map["interface"] ?? "none"
        let (symbol, title, tint): (String, String, Color) = switch iface {
        case "wifi": ("wifi", "无线局域网（Wi-Fi）", .blue)
        case "cellular": ("antenna.radiowaves.left.and.right", "蜂窝网络", .green)
        case "ethernet": ("cable.connector", "有线网络", .blue)
        default: ("wifi.slash", online ? "已联网" : "未连接网络", online ? .blue : .secondary)
        }

        HStack(spacing: 12) {
            ZStack {
                Circle().fill(tint.opacity(0.16))
                Image(systemName: symbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
            }
            .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                let tags = [
                    online ? "网络正常" : "当前离线",
                    map["lowData"] == "1" ? "低数据模式" : nil,
                    map["expensive"] == "1" ? "按流量计费" : nil,
                ].compactMap { $0 }.joined(separator: " · ")
                Text(tags)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(ToolCardStyle.stroke, lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("result.facts")
    }
}

// MARK: - 14. Apple Files Widget Card

private struct NativeFilesWidgetCard: View {
    let map: [String: String]
    let facts: [AgentStep.Fact]

    private struct FileRow: Identifiable {
        let id: String
        let name: String
        let isFolder: Bool
        let bytes: Int64
    }

    private var files: [FileRow] {
        facts
            .filter { $0.label.hasPrefix("f") && Int($0.label.dropFirst()) != nil }
            .compactMap { fact -> FileRow? in
                let parts = fact.value.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                guard parts.count >= 3, !parts[0].isEmpty else { return nil }
                return FileRow(id: fact.label, name: parts[0], isFolder: parts[1] == "1", bytes: Int64(parts[2]) ?? 0)
            }
    }

    private func fileVisual(_ row: FileRow) -> (symbol: String, tint: Color) {
        if row.isFolder { return ("folder.fill", .blue) }
        let ext = (row.name as NSString).pathExtension.lowercased()
        switch ext {
        case "pdf": return ("doc.richtext.fill", .red)
        case "png", "jpg", "jpeg", "heic", "webp": return ("photo.fill", .blue)
        case "mp3", "m4a", "wav": return ("waveform", .purple)
        case "mp4", "mov": return ("film.fill", .indigo)
        default: return ("doc.text.fill", .secondary)
        }
    }

    var body: some View {
        let list = files
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "folder.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.blue)
                Text("iTalk 文件夹")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
                if let count = map["count"] {
                    Text("\(count) 项")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            if list.isEmpty {
                Text("文件夹为空")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { idx, row in
                        if idx > 0 { Divider().padding(.leading, 30) }
                        let vis = fileVisual(row)
                        HStack(spacing: 10) {
                            Image(systemName: vis.symbol)
                                .font(.subheadline)
                                .foregroundStyle(vis.tint)
                                .frame(width: 20)
                            Text(row.name)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 6)
                            if !row.isFolder {
                                Text(ByteCountFormatter.string(fromByteCount: row.bytes, countStyle: .file))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 7)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(ToolCardStyle.stroke, lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("result.facts")
    }
}

// MARK: - 15. Apple Home Widget Card

private struct NativeHomeWidgetCard: View {
    let map: [String: String]
    let facts: [AgentStep.Fact]

    private struct AccessoryRow: Identifiable {
        let id: String
        let name: String
        let room: String
        let isOn: Bool
    }

    private var accessories: [AccessoryRow] {
        facts
            .filter { $0.label.hasPrefix("h") && Int($0.label.dropFirst()) != nil }
            .compactMap { fact -> AccessoryRow? in
                let parts = fact.value.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                guard parts.count >= 3, !parts[0].isEmpty else { return nil }
                return AccessoryRow(id: fact.label, name: parts[0], room: parts[1], isOn: parts[2] == "1")
            }
    }

    var body: some View {
        let amber = Color(red: 1.0, green: 0.62, blue: 0.04)
        let list = accessories
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "house.fill")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(amber)
                Text(map["homeName"] ?? "家庭")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
            }
            if !list.isEmpty {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(list) { acc in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Image(systemName: acc.isOn ? "lightbulb.fill" : "lightbulb")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(acc.isOn ? amber : .secondary)
                                Spacer()
                                Text(acc.isOn ? "开启" : "关闭")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(acc.isOn ? amber : .secondary)
                            }
                            Text(acc.name)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if !acc.room.isEmpty {
                                Text(acc.room)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            acc.isOn ? amber.opacity(0.14) : ToolCardStyle.inset.opacity(0.75),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(ToolCardStyle.stroke, lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("result.facts")
    }
}

// MARK: - 16. Apple Translate Widget Card

private struct NativeTranslateWidgetCard: View {
    let map: [String: String]
    @State private var copied = false

    var body: some View {
        let translation = map["translation"] ?? ""
        VStack(alignment: .leading, spacing: 10) {
            if let source = map["source"], !source.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text((map["from"] ?? "原文").uppercased())
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                    Text(source)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Divider()
            }
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text((map["to"] ?? "译文").uppercased())
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.blue)
                    Text(translation)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.blue)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                Button {
                    #if os(iOS)
                    UIPasteboard.general.string = translation
                    #else
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(translation, forType: .string)
                    #endif
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(copied ? .green : .blue)
                        .frame(width: 30, height: 30)
                        .background(Color.blue.opacity(0.10), in: Circle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.blue.opacity(0.20), lineWidth: 0.5)
        }
        .accessibilityIdentifier("result.facts")
    }
}

// MARK: - 17. Apple Fitness Workouts Widget Card

private struct NativeWorkoutsWidgetCard: View {
    let map: [String: String]
    let facts: [AgentStep.Fact]

    private struct WorkoutRow: Identifiable {
        let id: String
        let date: String
        let minutes: String
        let km: String
        let kcal: String
    }

    private var rows: [WorkoutRow] {
        facts
            .filter { $0.label.hasPrefix("w") && Int($0.label.dropFirst()) != nil }
            .compactMap { fact -> WorkoutRow? in
                let parts = fact.value.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                guard parts.count >= 4 else { return nil }
                return WorkoutRow(id: fact.label, date: parts[0], minutes: parts[1], km: parts[2], kcal: parts[3])
            }
    }

    var body: some View {
        let green = Color(red: 0.20, green: 0.78, blue: 0.35)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "figure.run")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(green)
                Text("体能训练")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(green)
                Spacer(minLength: 0)
                if let count = map["count"] {
                    Text("\(count) 次")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(rows) { row in
                HStack(spacing: 10) {
                    ZStack {
                        Circle().fill(green.opacity(0.16))
                        Image(systemName: "figure.run")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(green)
                    }
                    .frame(width: 30, height: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(row.minutes) 分钟")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                        let detail = [
                            row.km.isEmpty ? nil : "\(row.km) 公里",
                            row.kcal.isEmpty ? nil : "\(row.kcal) 千卡",
                        ].compactMap { $0 }.joined(separator: " · ")
                        if !detail.isEmpty {
                            Text(detail).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Text(row.date).font(.caption2.monospacedDigit()).foregroundStyle(.tertiary)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(green.opacity(0.24), lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("result.facts")
    }
}

// MARK: - 18. Apple Photos, Vision, Camera Widget Cards

#if os(iOS)
@MainActor private final class PhotosThumbCache {
    static let shared = PhotosThumbCache()
    private let cache = NSCache<NSString, UIImage>()
    private init() { cache.countLimit = 64 }
    func get(_ id: String) -> UIImage? { cache.object(forKey: id as NSString) }
    func set(_ img: UIImage, for id: String) { cache.setObject(img, forKey: id as NSString) }
}

private struct NativePhotosWidgetCard: View {
    let map: [String: String]
    let facts: [AgentStep.Fact]

    private struct PhotoItem: Identifiable {
        let id: String
        let localId: String
        let isVideo: Bool
        let day: String
        let fav: Bool
        let duration: String
    }

    private var items: [PhotoItem] {
        facts
            .filter { $0.label.hasPrefix("p") && Int($0.label.dropFirst()) != nil }
            .compactMap { f -> PhotoItem? in
                let parts = f.value.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                guard !parts.isEmpty, !parts[0].isEmpty else { return nil }
                return PhotoItem(
                    id: f.label,
                    localId: parts[0],
                    isVideo: parts.count > 1 && parts[1] == "video",
                    day: parts.count > 2 ? parts[2] : "",
                    fav: parts.count > 3 && parts[3] == "1",
                    duration: parts.count > 4 ? parts[4] : ""
                )
            }
    }

    var body: some View {
        let list = items
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(LinearGradient(colors: [.pink, .orange, .yellow, .green, .blue, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
                    Image(systemName: "photo.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                }
                .frame(width: 24, height: 24)
                Text("照片")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
                if let total = map["total"] {
                    Text("\(total) 项")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }
            }

            if list.isEmpty {
                Text("没有找到匹配的照片或视频")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                    ForEach(list) { item in
                        PhotoThumbTile(
                            localId: item.localId,
                            isVideo: item.isVideo,
                            fav: item.fav,
                            duration: item.duration,
                            day: item.day
                        )
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(ToolCardStyle.stroke, lineWidth: 0.5)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("result.facts")
    }
}

private struct PhotoThumbTile: View {
    let localId: String
    let isVideo: Bool
    let fav: Bool
    let duration: String
    let day: String

    @State private var thumb: UIImage?

    var body: some View {
        Button {
            Task { await openFullImage() }
        } label: {
            ZStack {
                if let thumb {
                    Image(uiImage: thumb)
                        .resizable()
                        .scaledToFill()
                } else {
                    Color(uiColor: .tertiarySystemGroupedBackground)
                        .overlay {
                            Image(systemName: isVideo ? "video.fill" : "photo")
                                .font(.body)
                                .foregroundStyle(.quaternary)
                        }
                }
            }
            .frame(height: 86)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(alignment: .bottomLeading) {
                if isVideo, !duration.isEmpty {
                    Text(formatDuration(duration))
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.52), in: Capsule())
                        .padding(5)
                } else if !day.isEmpty {
                    Text(day)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.42), in: Capsule())
                        .padding(4)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if fav {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.45), radius: 2)
                        .padding(6)
                }
            }
        }
        .buttonStyle(.plain)
        .task(id: localId) {
            if let cached = PhotosThumbCache.shared.get(localId) {
                thumb = cached
                return
            }
            let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            guard status == .authorized || status == .limited else { return }
            guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localId], options: nil).firstObject else { return }
            let opts = PHImageRequestOptions()
            opts.deliveryMode = .opportunistic
            opts.resizeMode = .fast
            opts.isNetworkAccessAllowed = true
            let img: UIImage? = await withCheckedContinuation { c in
                var resumed = false
                PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 240, height: 240), contentMode: .aspectFill, options: opts) { image, info in
                    let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                    if !degraded || image != nil {
                        if !resumed {
                            resumed = true
                            c.resume(returning: image)
                        }
                    }
                }
            }
            if let img {
                PhotosThumbCache.shared.set(img, for: localId)
                thumb = img
            }
        }
    }

    private func formatDuration(_ raw: String) -> String {
        guard let sec = Int(raw) else { return raw }
        return String(format: "%d:%02d", sec / 60, sec % 60)
    }

    private func openFullImage() async {
        guard !isVideo else { return }
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited,
              let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localId], options: nil).firstObject else { return }
        let opts = PHImageRequestOptions()
        opts.deliveryMode = .highQualityFormat
        opts.isNetworkAccessAllowed = true
        let fullImg: UIImage? = await withCheckedContinuation { c in
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 1440, height: 1440), contentMode: .aspectFit, options: opts) { img, _ in
                c.resume(returning: img)
            }
        }
        if let fullImg {
            ImageViewerPresenter.shared.open(ImageViewerItem(id: "photo.\(localId)", image: fullImg, cornerRadius: 14))
        }
    }
}


#endif
private struct NativePhotosSavedWidgetCard: View {
    let map: [String: String]

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(LinearGradient(colors: [.pink, .orange, .blue], startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: map["kind"] == "video" ? "video.fill" : "photo.badge.checkmark")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 2) {
                Text("已保存到“照片”")
                    .font(.subheadline.weight(.semibold))
                if let file = map["file"] {
                    Text(file).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(.green)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(ToolCardStyle.stroke, lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("result.facts")
    }
}

private struct NativeVisionWidgetCard: View {
    let map: [String: String]

    var body: some View {
        let purple = Color.purple
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ZStack {
                    Circle().fill(purple.opacity(0.16))
                    Image(systemName: "sparkles.rectangle.stack")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(purple)
                }
                .frame(width: 28, height: 28)
                Text("视觉图像识别")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(purple)
                Spacer(minLength: 0)
                if let faces = map["faces"], let n = Int(faces), n > 0 {
                    Label("\(n) 人脸", systemImage: "face.smiling")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }
            }

            if let labels = map["labels"], !labels.isEmpty {
                let tags = labels.split(separator: "·").map(String.init)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(tags, id: \.self) { tag in
                            Text(tag)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(purple)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(purple.opacity(0.12), in: Capsule())
                        }
                    }
                }
            }

            if let text = map["text"], !text.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("识别文字（实况文本）")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(text)
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(ToolCardStyle.inset, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }

            if let codes = map["codes"], !codes.isEmpty {
                let parts = codes.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                HStack(spacing: 6) {
                    Image(systemName: "qrcode.viewfinder")
                        .foregroundStyle(purple)
                    Text(parts.count > 1 && !parts[1].isEmpty ? "条码/二维码：\(parts[1])" : "检测到 \(parts[0]) 个条码")
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                }
                .foregroundStyle(.primary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(purple.opacity(0.22), lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("result.facts")
    }
}

// MARK: - 19. Apple Messages, Mail & Phone Widget Cards

private struct NativeMessagesWidgetCard: View {
    let map: [String: String]

    var body: some View {
        let green = Color(red: 0.20, green: 0.78, blue: 0.35)
        let status = map["status"] ?? ""
        let statusLabel = status == "sent" ? "已发送" : (status == "cancelled" ? "已取消" : "未发送")

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(LinearGradient(colors: [Color(red: 0.39, green: 0.90, blue: 0.45), green], startPoint: .top, endPoint: .bottom))
                    Image(systemName: "message.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                }
                .frame(width: 26, height: 26)
                Text("信息")
                    .font(.subheadline.weight(.bold))
                if let r = map["recipients"], !r.isEmpty {
                    Text("发给 \(r)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(statusLabel)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(status == "sent" ? green : Color.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background((status == "sent" ? green : Color.secondary).opacity(0.14), in: Capsule())
            }
            if let bodyText = map["body"], !bodyText.isEmpty {
                Text(bodyText)
                    .font(.subheadline)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 9)
                    .background(green, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(green.opacity(0.24), lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("result.facts")
    }
}

private struct NativeMailWidgetCard: View {
    let map: [String: String]

    var body: some View {
        let status = map["status"] ?? ""
        let statusLabel = status == "sent" ? "已发送" : (status == "cancelled" ? "已取消" : "草稿")
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(LinearGradient(colors: [Color(red: 0.24, green: 0.62, blue: 0.99), Color(red: 0.08, green: 0.44, blue: 0.92)], startPoint: .top, endPoint: .bottom))
                    Image(systemName: "envelope.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                }
                .frame(width: 26, height: 26)
                Text("邮件")
                    .font(.subheadline.weight(.bold))
                Spacer(minLength: 4)
                Text(statusLabel)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(status == "sent" ? Color.blue : Color.secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background((status == "sent" ? Color.blue : Color.secondary).opacity(0.14), in: Capsule())
            }
            if let to = map["to"], !to.isEmpty {
                Text("收件人：\(to)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let subject = map["subject"], !subject.isEmpty {
                Text(subject)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
            if let bodyText = map["body"], !bodyText.isEmpty {
                Text(bodyText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.blue.opacity(0.22), lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("result.facts")
    }
}

private struct NativePhoneWidgetCard: View {
    let map: [String: String]
    @Environment(\.openURL) private var openURL

    var body: some View {
        let kind = map["kind"] ?? "phone"
        let isFT = kind.hasPrefix("facetime")
        let title = kind == "facetime" ? "FaceTime 视频通话" : (kind == "facetime-audio" ? "FaceTime 语音通话" : "电话")
        let symbol = kind == "facetime" ? "video.fill" : "phone.fill"
        let green = Color(red: 0.20, green: 0.78, blue: 0.35)

        HStack(spacing: 12) {
            ZStack {
                Circle().fill(green.opacity(0.16))
                Image(systemName: symbol)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(green)
            }
            .frame(width: 42, height: 42)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(green)
                Text(map["number"] ?? "")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if let raw = map["url"], let url = URL(string: raw) {
                Button { openURL(url) } label: {
                    Text("呼叫")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(green, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(green.opacity(0.24), lineWidth: 0.5)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("result.facts")
    }
}

// MARK: - 20. Apple Clock List & Notifications Widget Cards

private struct NativeAlarmListWidgetCard: View {
    let map: [String: String]
    let facts: [AgentStep.Fact]

    private struct AlarmRow: Identifiable {
        let id: String
        let when: String
        let label: String
        let state: String
    }

    private var alarms: [AlarmRow] {
        facts
            .filter { $0.label.hasPrefix("a") && Int($0.label.dropFirst()) != nil }
            .compactMap { f -> AlarmRow? in
                let parts = f.value.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                guard parts.count >= 3 else { return nil }
                return AlarmRow(id: f.label, when: parts[0], label: parts[1], state: parts[2])
            }
    }

    var body: some View {
        let orange = Color(red: 1.0, green: 0.62, blue: 0.04)
        let list = alarms
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "alarm.fill").foregroundStyle(orange)
                Text("闹钟与计时").font(.subheadline.weight(.bold)).foregroundStyle(orange)
                Spacer(minLength: 0)
                if let count = map["count"] {
                    Text("\(count) 项").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
            }
            if list.isEmpty {
                Text("暂无进行中的闹钟或计时")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { idx, item in
                        if idx > 0 { Divider() }
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.when)
                                    .font(.system(size: 24, weight: .light).monospacedDigit())
                                Text(item.label)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(item.state.contains("paused") ? "已暂停" : "已开启")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(orange)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(orange.opacity(0.14), in: Capsule())
                        }
                        .padding(.vertical, 6)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(orange.opacity(0.24), lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("result.facts")
    }
}

private struct NativeNotificationsWidgetCard: View {
    let map: [String: String]
    let facts: [AgentStep.Fact]

    private struct NotifRow: Identifiable {
        let id: String
        let title: String
        let when: String
        let body: String
    }

    private var rows: [NotifRow] {
        facts
            .filter { $0.label.hasPrefix("n") && Int($0.label.dropFirst()) != nil }
            .compactMap { f -> NotifRow? in
                let parts = f.value.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                guard !parts.isEmpty, !parts[0].isEmpty else { return nil }
                return NotifRow(
                    id: f.label,
                    title: parts[0],
                    when: parts.count > 1 ? parts[1] : "",
                    body: parts.count > 2 ? parts[2] : ""
                )
            }
    }

    var body: some View {
        let mode = map["mode"] ?? "scheduled"
        let list = rows
        VStack(alignment: .leading, spacing: 10) {
            if mode == "list" {
                HStack {
                    Image(systemName: "bell.badge.fill").foregroundStyle(.red)
                    Text("待发送通知").font(.subheadline.weight(.bold))
                    Spacer(minLength: 0)
                    if let c = map["count"] { Text("\(c) 条").font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
                }
                if list.isEmpty {
                    Text("没有待发送的通知").font(.subheadline).foregroundStyle(.secondary)
                } else {
                    ForEach(list) { item in
                        HStack(spacing: 10) {
                            Image(systemName: "bell.fill").font(.caption).foregroundStyle(.red)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                if !item.body.isEmpty {
                                    Text(item.body).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            Spacer()
                            if !item.when.isEmpty {
                                Text(item.when).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            } else {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(mode == "cancelled" ? Color.secondary.opacity(0.2) : Color.red.opacity(0.15))
                        Image(systemName: mode == "cancelled" ? "bell.slash.fill" : "bell.badge.fill")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(mode == "cancelled" ? Color.secondary : Color.red)
                    }
                    .frame(width: 40, height: 40)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(map["title"] ?? "通知")
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Spacer(minLength: 6)
                            if let at = map["at"], !at.isEmpty {
                                Text(at)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if let body = map["body"], !body.isEmpty {
                            Text(body)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(ToolCardStyle.stroke, lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("result.facts")
    }
}

// MARK: - 21. Apple Watch, Control Center (Brightness / Torch), Bluetooth, NFC & Clipboard Cards

private struct NativeWatchWidgetCard: View {
    let map: [String: String]

    var body: some View {
        let paired = map["paired"] == "1"
        let installed = map["installed"] == "1"
        let reachable = map["reachable"] == "1"
        let tint: Color = paired ? .green : .secondary

        HStack(spacing: 14) {
            ZStack {
                Circle().stroke(tint.opacity(0.25), lineWidth: 4.5)
                Image(systemName: "applewatch")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(paired ? .primary : .secondary)
            }
            .frame(width: 48, height: 48)

            VStack(alignment: .leading, spacing: 4) {
                Text(paired ? "Apple Watch 已配对" : "未配对 Apple Watch")
                    .font(.subheadline.weight(.semibold))
                if paired {
                    HStack(spacing: 6) {
                        statusTag(installed ? "已安装 iTalk" : "未安装手表端", active: installed)
                        statusTag(reachable ? "附近可连接" : "锁屏/后台同步", active: reachable)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(ToolCardStyle.stroke, lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("result.facts")
    }

    private func statusTag(_ label: String, active: Bool) -> some View {
        Text(label)
            .font(.caption2.weight(.medium))
            .foregroundStyle(active ? Color.green : Color.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background((active ? Color.green : Color.secondary).opacity(0.12), in: Capsule())
    }
}

#if os(iOS)
private struct NativeControlBrightnessCard: View {
    let map: [String: String]
    @State private var level: Double = 0.5
    @State private var initialized = false

    var body: some View {
        let pct = Int((level * 100).rounded())
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "sun.max.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.yellow)
                Text("屏幕亮度")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(pct)%")
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: $level, in: 0.05...1.0) { editing in
                if !editing { applyBrightness(level) }
            }
            .onChange(of: level) { _, val in applyBrightness(val) }
            .tint(.yellow)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(ToolCardStyle.stroke, lineWidth: 0.5)
        }
        .onAppear {
            guard !initialized else { return }
            initialized = true
            let raw = (Double(map["pct"] ?? "") ?? 50) / 100.0
            level = min(1.0, max(0.05, raw))
        }
        .accessibilityIdentifier("result.facts")
    }

    private func applyBrightness(_ v: Double) {
        if let scene = UIApplication.shared.connectedScenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene {
            scene.screen.brightness = CGFloat(v)
        }
    }
}


#endif
private struct NativeFlashlightCard: View {
    let map: [String: String]
    @State private var isOn = false
    @State private var initialized = false

    var body: some View {
        let amber = Color.orange
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(isOn ? amber : Color.primary.opacity(0.08))
                Image(systemName: isOn ? "flashlight.on.fill" : "flashlight.off.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(isOn ? Color.white : Color.secondary)
            }
            .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 2) {
                Text("手电筒")
                    .font(.subheadline.weight(.semibold))
                Text(isOn ? "已开启 · 亮度 \(map["level"] ?? "100")%" : "已关闭")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button { toggleTorch() } label: {
                Text(isOn ? "关闭" : "打开")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isOn ? .white : .primary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(isOn ? amber : Color.primary.opacity(0.08), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder((isOn ? amber : ToolCardStyle.stroke), lineWidth: 0.5)
        }
        .onAppear {
            guard !initialized else { return }
            initialized = true
            isOn = map["on"] == "1"
        }
        .accessibilityIdentifier("result.facts")
    }

    private func toggleTorch() {
        guard let dev = AVCaptureDevice.default(for: .video), dev.hasTorch else { return }
        do {
            try dev.lockForConfiguration()
            defer { dev.unlockForConfiguration() }
            if isOn {
                dev.torchMode = .off
                isOn = false
            } else {
                try dev.setTorchModeOn(level: 1.0)
                isOn = true
            }
        } catch {}
    }
}

private struct NativeBluetoothWidgetCard: View {
    let map: [String: String]
    let facts: [AgentStep.Fact]

    private struct BLEItem: Identifiable {
        let id: String
        let name: String
        let rssi: Int
    }

    private var devices: [BLEItem] {
        facts
            .filter { $0.label.hasPrefix("b") && Int($0.label.dropFirst()) != nil }
            .compactMap { f -> BLEItem? in
                let parts = f.value.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                guard !parts.isEmpty else { return nil }
                return BLEItem(id: f.label, name: parts[0], rssi: Int(parts.count > 1 ? parts[1] : "-80") ?? -80)
            }
    }

    var body: some View {
        let list = devices
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.blue)
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                }
                .frame(width: 24, height: 24)
                Text("附近蓝牙设备")
                    .font(.subheadline.weight(.bold))
                Spacer()
                if let count = map["count"] {
                    Text("\(count) 个")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            if list.isEmpty {
                Text("未扫描到广播中的蓝牙设备").font(.subheadline).foregroundStyle(.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { idx, d in
                        if idx > 0 { Divider() }
                        HStack {
                            Text(d.name.isEmpty ? "未知设备" : d.name)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Spacer()
                            Text("\(d.rssi) dBm")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 6)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(ToolCardStyle.stroke, lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("result.facts")
    }
}

private struct NativeNFCWidgetCard: View {
    let map: [String: String]
    let facts: [AgentStep.Fact]
    @Environment(\.openURL) private var openURL

    private var records: [String] {
        facts.filter { $0.label.hasPrefix("n") && Int($0.label.dropFirst()) != nil }.map(\.value)
    }

    var body: some View {
        let list = records
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "wave.3.right.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.blue)
                Text("NFC 标签记录")
                    .font(.subheadline.weight(.bold))
                Spacer()
                if let count = map["count"] {
                    Text("\(count) 条").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
            }
            if list.isEmpty {
                Text("标签内容为空").font(.subheadline).foregroundStyle(.secondary)
            } else {
                ForEach(Array(list.enumerated()), id: \.offset) { _, rec in
                    if let url = URL(string: rec), url.scheme == "https" || url.scheme == "http" {
                        Button { openURL(url) } label: {
                            HStack {
                                Text(rec).font(.caption).foregroundStyle(.blue).lineLimit(1)
                                Spacer()
                                Image(systemName: "arrow.up.forward").font(.caption2).foregroundStyle(.blue)
                            }
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Text(rec).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(ToolCardStyle.stroke, lineWidth: 0.5)
        }
        .accessibilityIdentifier("result.facts")
    }
}

private struct NativeClipboardWidgetCard: View {
    let map: [String: String]
    @State private var copied = false

    var body: some View {
        let preview = map["preview"] ?? ""
        let isWrite = map["action"] == "write"
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(Color.indigo.opacity(0.15))
                Image(systemName: "doc.on.clipboard.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.indigo)
            }
            .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 2) {
                Text(isWrite ? "已拷贝到剪贴板" : "剪贴板内容")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.indigo)
                Text(preview.isEmpty ? "（无文本内容）" : preview)
                    .font(.subheadline)
                    .foregroundStyle(preview.isEmpty ? .secondary : .primary)
                    .lineLimit(2)
            }
            Spacer(minLength: 6)
            if !preview.isEmpty {
                Button {
                    #if os(iOS)
                    UIPasteboard.general.string = preview
                    #else
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(preview, forType: .string)
                    #endif
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(copied ? .green : .indigo)
                        .frame(width: 30, height: 30)
                        .background(Color.indigo.opacity(0.10), in: Circle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(ToolCardStyle.stroke, lineWidth: 0.5)
        }
        .accessibilityIdentifier("result.facts")
    }
}

// MARK: - 22. Apple Files Item, Books PDF & Voice Memos Audio Cards

private struct NativeFileItemWidgetCard: View {
    let map: [String: String]

    private var actionTitle: String {
        switch map["action"] {
        case "write": return "已保存文件"
        case "import": return "已导入文件"
        case "shared": return "已分享文件"
        case "deleted": return "已移至最近删除"
        case "cancelled": return "已取消分享"
        default: return "已读取文件"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: map["action"] == "deleted" ? "trash.fill" : "doc.text.fill")
                    .font(.title3)
                    .foregroundStyle(map["action"] == "deleted" ? .red : .blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text(map["name"] ?? "文件")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(actionTitle)
                        if let chars = map["chars"], let n = Int(chars), n > 0 {
                            Text("· \(n) 字符")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            if let snippet = map["snippet"], !snippet.isEmpty {
                Text(snippet)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ToolCardStyle.inset, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(ToolCardStyle.stroke, lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("result.facts")
    }
}

#if os(iOS)
private struct NativePDFWidgetCard: View {
    let map: [String: String]
    let facts: [AgentStep.Fact]

    @State private var cover: UIImage?

    private var matches: [(page: String, text: String)] {
        facts
            .filter { $0.label.hasPrefix("m") && Int($0.label.dropFirst()) != nil }
            .compactMap { f in
                let parts = f.value.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                guard parts.count >= 2 else { return nil }
                return (parts[0], parts[1])
            }
    }

    var body: some View {
        let hitList = matches
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Group {
                    if let cover {
                        Image(uiImage: cover).resizable().scaledToFill()
                    } else {
                        ZStack {
                            Color.red.opacity(0.14)
                            Image(systemName: "doc.richtext.fill")
                                .font(.title2)
                                .foregroundStyle(.red)
                        }
                    }
                }
                .frame(width: 44, height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(map["title"] ?? "PDF 文档")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    let subtitle = [
                        map["pages"].map { "共 \($0) 页" },
                        map["range"].map { "第 \($0) 页" },
                        map["matches"].map { "匹配 \($0) 处" },
                    ].compactMap { $0 }.joined(separator: " · ")
                    if !subtitle.isEmpty {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }

            if !hitList.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(hitList.enumerated()), id: \.offset) { _, hit in
                        HStack(alignment: .top, spacing: 8) {
                            Text("P.\(hit.page)")
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .foregroundStyle(.red)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.red.opacity(0.12), in: Capsule())
                            Text(hit.text)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(ToolCardStyle.stroke, lineWidth: 0.5)
        }
        .task(id: map["path"] ?? "") {
            guard let relPath = map["path"], !relPath.isEmpty,
                  let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
            let url = docs.appendingPathComponent("iTalkFiles").appendingPathComponent(relPath)
            guard let doc = PDFDocument(url: url), let page = doc.page(at: 0) else { return }
            cover = page.thumbnail(of: CGSize(width: 96, height: 128), for: .cropBox)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("result.facts")
    }
}


#endif
private struct NativeAudioTranscriptWidgetCard: View {
    let map: [String: String]

    var body: some View {
        let sec = Int(map["seconds"] ?? "") ?? 0
        let durationStr = String(format: "%d:%02d", sec / 60, sec % 60)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "waveform.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.red)
                Text(map["name"] ?? "语音转写")
                    .font(.subheadline.weight(.bold))
                    .lineLimit(1)
                Spacer()
                Text(durationStr)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.red)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.red.opacity(0.12), in: Capsule())
            }
            if let text = map["text"], !text.isEmpty {
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineLimit(4)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.red.opacity(0.22), lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("result.facts")
    }
}

// MARK: - 23. Apple Home Scene, Maps Launch, App Launcher, Safari, Shortcuts, Calculator, World Clock, NLP & Spotlight Cards

private struct NativeHomeSceneWidgetCard: View {
    let map: [String: String]

    var body: some View {
        let amber = Color(red: 1.0, green: 0.62, blue: 0.04)
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(amber.opacity(0.18))
                Image(systemName: "house.and.flag.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(amber)
            }
            .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 2) {
                Text(map["homeName"] ?? "家庭场景")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(amber)
                Text("已运行场景：\(map["scene"] ?? "")")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(amber.opacity(0.25), lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("result.facts")
    }
}

private struct NativeMapsOpenWidgetCard: View {
    let map: [String: String]
    @Environment(\.openURL) private var openURL

    private var appLabel: String {
        switch map["app"] {
        case "amap": return "高德地图"
        case "baidu": return "百度地图"
        default: return "Apple 地图"
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(LinearGradient(colors: [.green, .blue], startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: map["navigate"] == "1" ? "location.north.line.fill" : "map.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 42, height: 42)

            VStack(alignment: .leading, spacing: 2) {
                Text(map["destination"] ?? "地图导航")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                if let address = map["address"], !address.isEmpty {
                    Text(address).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                }
                Text("\(appLabel) · \(map["navigate"] == "1" ? "路线规划" : "查看地点")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if let lat = Double(map["lat"] ?? ""), let lon = Double(map["lon"] ?? ""),
               let url = MapNavigationLink.url(app: map["app"] ?? "apple", name: map["destination"] ?? "",
                latitude: lat, longitude: lon, navigate: map["navigate"] == "1", mode: map["mode"] ?? "driving",
                mainlandMapData: (map["address"] ?? "").contains("中国") || (map["address"] ?? "").lowercased().contains("china")) {
                Button { openURL(url) } label: {
                    Text("再次打开")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Color.blue, in: Capsule())
                }
                .buttonStyle(.plain)
            } else {
                Text("请重新搜索").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(ToolCardStyle.stroke, lineWidth: 0.5)
        }
        .accessibilityIdentifier("result.facts")
    }
}

private struct NativeAppLauncherWidgetCard: View {
    let map: [String: String]
    @Environment(\.openURL) private var openURL

    private var visual: (symbol: String, tint: Color) {
        switch map["appId"] {
        case "wechat": return ("message.fill", .green)
        case "alipay": return ("qrcode.viewfinder", .blue)
        case "music", "qqmusic": return ("music.note", .pink)
        case "neteasemusic": return ("music.note", .red)
        case "maps", "amap", "baidumap": return ("map.fill", .green)
        case "camera": return ("camera.fill", .gray)
        case "shortcuts": return ("square.stack.3d.up.fill", .indigo)
        case "settings": return ("gearshape.fill", .gray)
        case "bilibili": return ("play.tv.fill", .pink)
        default: return ("app.fill", .blue)
        }
    }

    var body: some View {
        let vis = visual
        let appName = map["app"] ?? "App"
        let actionLabel: String = switch map["action"] {
        case "search": "搜索「\(map["query"] ?? "")」"
        case "scan": "扫一扫"
        default: "已打开"
        }

        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(vis.tint.opacity(0.16))
                Image(systemName: vis.symbol)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(vis.tint)
            }
            .frame(width: 42, height: 42)

            VStack(alignment: .leading, spacing: 2) {
                Text(appName).font(.subheadline.weight(.semibold))
                Text(actionLabel).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if let raw = map["url"], let url = URL(string: raw) {
                Button { openURL(url) } label: {
                    Text("打开")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(vis.tint)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(vis.tint.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(ToolCardStyle.stroke, lineWidth: 0.5)
        }
        .accessibilityIdentifier("result.facts")
    }
}

private struct NativeSafariLinkWidgetCard: View {
    let map: [String: String]
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(Color.blue.opacity(0.14))
                Image(systemName: "safari.fill")
                    .font(.title3)
                    .foregroundStyle(.blue)
            }
            .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 2) {
                Text(map["host"] ?? "网页链接")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if let urlStr = map["url"] {
                    Text(urlStr)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let raw = map["url"], let url = URL(string: raw) {
                Button { openURL(url) } label: {
                    Image(systemName: "arrow.up.forward.app.fill")
                        .font(.title3)
                        .foregroundStyle(.blue)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(ToolCardStyle.stroke, lineWidth: 0.5)
        }
        .accessibilityIdentifier("result.facts")
    }
}

private struct NativeShortcutWidgetCard: View {
    let map: [String: String]
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.99, green: 0.31, blue: 0.45), Color(red: 0.25, green: 0.42, blue: 0.96)], startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 42, height: 42)

            VStack(alignment: .leading, spacing: 2) {
                Text("快捷指令")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.80))
                Text(map["name"] ?? "")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if let inp = map["input"], !inp.isEmpty {
                    Text(inp)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let raw = map["url"], let url = URL(string: raw) {
                Button { openURL(url) } label: {
                    Image(systemName: "play.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(.white.opacity(0.22), in: Circle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                colors: [Color(red: 0.95, green: 0.30, blue: 0.44), Color(red: 0.26, green: 0.36, blue: 0.88)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
        .accessibilityIdentifier("result.facts")
    }
}

private struct NativeCalculatorWidgetCard: View {
    let map: [String: String]

    var body: some View {
        let orange = Color(red: 1.0, green: 0.62, blue: 0.04)
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(orange)
                Image(systemName: "equal")
                    .font(.body.weight(.bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 38, height: 38)

            VStack(alignment: .trailing, spacing: 2) {
                Text(map["expression"] ?? "")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(1)
                Text(map["result"] ?? "0")
                    .font(.system(size: 28, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(red: 0.11, green: 0.11, blue: 0.12), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(.white.opacity(0.14), lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("result.facts")
    }
}

private struct NativeDateTimeWidgetCard: View {
    let map: [String: String]

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(map["date"] ?? "")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                Text(map["time"] ?? "--:--")
                    .font(.system(size: 32, weight: .light).monospacedDigit())
                    .foregroundStyle(.primary)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(map["weekday"] ?? "")
                    .font(.subheadline.weight(.semibold))
                if let tz = map["tz"] {
                    Text(tz)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(ToolCardStyle.stroke, lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("result.facts")
    }
}

private struct NativeTextAnalyzeWidgetCard: View {
    let map: [String: String]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "text.magnifyingglass")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.teal)
                Text("自然语言分析")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.teal)
                Spacer()
                if let lang = map["lang"], !lang.isEmpty {
                    Text(lang.uppercased())
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.teal)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.teal.opacity(0.14), in: Capsule())
                }
                if let sent = map["sentiment"], let s = Double(sent) {
                    Text(s > 0.15 ? "积极" : (s < -0.15 ? "消极" : "中性"))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            if let ents = map["entities"], !ents.isEmpty {
                let items = ents.split(separator: "·").map(String.init)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(items, id: \.self) { item in
                            Text(item)
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Color.primary.opacity(0.06), in: Capsule())
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(ToolCardStyle.stroke, lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("result.facts")
    }
}

private struct NativeSpotlightWidgetCard: View {
    let map: [String: String]
    let facts: [AgentStep.Fact]

    private var hits: [(title: String, snippet: String)] {
        facts
            .filter { $0.label.hasPrefix("s") && Int($0.label.dropFirst()) != nil }
            .compactMap { f in
                let parts = f.value.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                guard !parts.isEmpty else { return nil }
                return (parts[0], parts.count > 1 ? parts[1] : "")
            }
    }

    var body: some View {
        let list = hits
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.blue)
                Text("对话检索：\(map["query"] ?? "")")
                    .font(.subheadline.weight(.bold))
                    .lineLimit(1)
                Spacer()
                if let count = map["count"] {
                    Text("\(count) 段").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
            }
            if list.isEmpty {
                Text("未找到匹配的历史对话").font(.subheadline).foregroundStyle(.secondary)
            } else {
                ForEach(Array(list.enumerated()), id: \.offset) { idx, hit in
                    if idx > 0 { Divider() }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(hit.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        if !hit.snippet.isEmpty {
                            Text(hit.snippet).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(ToolCardStyle.stroke, lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("result.facts")
    }
}

private struct NativeWidgetsRefreshCard: View {
    let map: [String: String]

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.blue.opacity(0.14))
                Image(systemName: "square.grid.2x2.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.blue)
            }
            .frame(width: 38, height: 38)
            VStack(alignment: .leading, spacing: 2) {
                Text("桌面小组件与控制中心").font(.subheadline.weight(.semibold))
                Text(map["status"] ?? "已刷新时间线").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(ToolCardStyle.stroke, lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("result.facts")
    }
}

// MARK: - 24. Localized Clean Fallback Card

private struct LocalizedFallbackFactsCard: View {
    let title: String
    let symbol: String
    let summary: String
    let facts: [AgentStep.Fact]
    @State private var expanded = false

    private static let labelMap: [String: String] = [
        "place": "地点", "city": "城市", "address": "地址", "count": "数量",
        "minutes": "耗时（分）", "km": "距离（公里）", "mode": "方式", "arrival": "预计到达",
        "destination": "目的地", "temperature": "温度", "weather": "天气",
        "status": "状态", "name": "名称", "result": "结果", "value": "数值",
        "total": "总数", "duration": "时长", "size": "大小", "type": "类型",
        "provider": "服务", "message": "信息", "date": "日期", "time": "时间",
        "success": "执行状态", "opened": "打开状态", "title": "标题"
    ]
    private static let valueMap = ["driving": "驾车", "walking": "步行", "transit": "公交", "true": "是", "false": "否"]

    private var visibleFacts: [AgentStep.Fact] {
        facts.filter { !$0.label.hasPrefix("__") && !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { AgentStep.Fact(Self.labelMap[$0.label] ?? $0.label.replacingOccurrences(of: "_", with: " "), Self.valueMap[$0.value] ?? $0.value) }
    }

    var body: some View {
        let items = visibleFacts
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ServiceCardIcon(symbol: symbol, tint: .blue)
                Text(title.isEmpty ? "工具结果" : title).font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Text("工具结果").font(.caption2.weight(.medium)).foregroundStyle(ToolCardStyle.label)
            }
            if !summary.isEmpty {
                Text(summary).font(.subheadline).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if !items.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array((expanded ? items : Array(items.prefix(4))).enumerated()), id: \.offset) { index, fact in
                        if index > 0 { Divider().padding(.leading, 12) }
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: 14) {
                                Text(fact.label).font(.caption).foregroundStyle(ToolCardStyle.label)
                                Spacer(minLength: 8)
                                Text(fact.value).font(.subheadline.weight(.medium)).multilineTextAlignment(.trailing).textSelection(.enabled)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(fact.label).font(.caption).foregroundStyle(ToolCardStyle.label)
                                Text(fact.value).font(.subheadline.weight(.medium)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            }
                        }.padding(12)
                    }
                }.background(ToolCardStyle.inset, in: RoundedRectangle(cornerRadius: 14))
                if items.count > 4 {
                    Button { expanded.toggle() } label: {
                        Label(expanded ? "收起详情" : "查看全部 \(items.count) 项", systemImage: expanded ? "chevron.up" : "chevron.down")
                            .font(.footnote.weight(.medium)).frame(maxWidth: .infinity, minHeight: 44)
                    }.buttonStyle(.plain).foregroundStyle(.primary)
                }
            } else if summary.isEmpty {
                Text("没有可展示的结果字段").font(.footnote).foregroundStyle(ToolCardStyle.label)
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 20))
        .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(ToolCardStyle.stroke, lineWidth: 0.75) }
        .accessibilityElement(children: .contain).accessibilityIdentifier("result.facts")
    }
}

// MARK: - Third-party native service cards

private struct ServiceCardIcon: View {
    let symbol: String
    let tint: Color
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 17, weight: .semibold)).foregroundStyle(tint)
            .frame(width: 38, height: 38)
            .background(ToolCardStyle.inset, in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(ToolCardStyle.stroke, lineWidth: 0.5) }
            .accessibilityHidden(true)
    }
}

#if os(iOS)
private struct NativeServiceResultCard: View {
    let payload: ServiceCardPayload
    @Environment(\.openURL) private var openURL
    @State private var mapOpenError = false
    @State private var expanded = false
    @State private var copied = false

    private var design: (String, String, UIColor) {
        switch payload.kind {
        case .productComparison: ("商品比价", "bag", .systemOrange)
        case .logistics: ("物流追踪", "shippingbox", .systemBlue)
        case .merchant: ("本地生活", "storefront", .systemGreen)
        case .ride: ("用车信息", "car.side", .systemBlue)
        case .travel: ("旅行与预订", "airplane", .systemIndigo)
        case .content: ("内容与作品", "play.rectangle", .systemPurple)
        case .workspace: ("办公与协作", "checklist", .systemTeal)
        case .payment: ("订单与支付信息", "receipt", .systemIndigo)
        case .mapPlaces: ("地点检索", "map", .systemGreen)
        case .serviceResponse: ("服务响应", "puzzlepiece.extension", .systemBlue)
        }
    }
    private var tint: Color { ToolCardStyle.tint(design.2) }
    private var visibleRows: [ServiceCardPayload.Row] { expanded ? payload.rows : Array(payload.rows.prefix(4)) }
    private var timeline: Bool { payload.kind == .logistics || payload.kind == .travel }
    private var receipt: Bool { payload.kind == .payment }
    private var listSymbol: String {
        switch payload.kind {
        case .productComparison: "tag"
        case .merchant: "storefront"
        case .mapPlaces: "mappin"
        case .ride: "car"
        case .content: "play.rectangle"
        case .workspace: "doc.text"
        default: "circle"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ServiceCardIcon(symbol: design.1, tint: tint)
                VStack(alignment: .leading, spacing: 3) {
                    Text(design.0).font(.subheadline.weight(.semibold))
                    Text(payload.provider).font(.caption).foregroundStyle(ToolCardStyle.label)
                }
                Spacer(minLength: 4)
                if let status = payload.status, status.count <= 24 {
                    Text(status).font(.caption.weight(.medium)).foregroundStyle(tint)
                        .padding(.horizontal, 9).padding(.vertical, 6)
                        .background(ToolCardStyle.inset, in: Capsule())
                        .overlay { Capsule().strokeBorder(ToolCardStyle.stroke, lineWidth: 0.5) }
                }
            }
            VStack(alignment: .leading, spacing: 7) {
                if payload.title != design.0 {
                    Text(payload.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                }
                if let metric = payload.metric {
                    Text(metric).font(.title2.weight(.semibold).monospacedDigit()).foregroundStyle(tint)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                if let subtitle = payload.subtitle {
                    Text(subtitle).font(.footnote).foregroundStyle(ToolCardStyle.label).fixedSize(horizontal: false, vertical: true)
                }
                if let status = payload.status, status.count > 24 {
                    Text(status).font(.footnote.weight(.medium)).foregroundStyle(tint).fixedSize(horizontal: false, vertical: true)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if payload.kind == .mapPlaces {
                if visibleRows.isEmpty {
                    Label("暂无可展示地点", systemImage: "mappin.slash")
                        .font(.subheadline).foregroundStyle(ToolCardStyle.label)
                        .frame(maxWidth: .infinity, minHeight: 64)
                        .background(ToolCardStyle.inset, in: RoundedRectangle(cornerRadius: 15))
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(visibleRows.enumerated()), id: \.offset) { index, row in
                            if index > 0 { Divider().padding(.leading, 44) }
                            placeRow(row, index: index)
                        }
                    }.background(ToolCardStyle.inset, in: RoundedRectangle(cornerRadius: 15))
                }
            } else if !visibleRows.isEmpty {
                if timeline {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(visibleRows.enumerated()), id: \.offset) { index, row in
                            timelineRow(row, last: index == visibleRows.count - 1)
                        }
                    }.padding(12).background(ToolCardStyle.inset, in: RoundedRectangle(cornerRadius: 15))
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(visibleRows.enumerated()), id: \.offset) { index, row in
                            if index > 0 { Divider().padding(.leading, 12) }
                            listRow(row)
                        }
                    }.background(ToolCardStyle.inset, in: RoundedRectangle(cornerRadius: 15))
                }
            }
            if let detail = payload.detail {
                Text(detail).font(.footnote).foregroundStyle(ToolCardStyle.label)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if payload.totalRows > payload.rows.count {
                Text("已展示 \(payload.rows.count) / \(payload.totalRows) 项").font(.caption2).foregroundStyle(ToolCardStyle.label)
            }
            Divider()
            HStack(alignment: .center, spacing: 10) {
                Label(payload.host, systemImage: "link").font(.caption2)
                    .foregroundStyle(ToolCardStyle.label).lineLimit(2)
                Spacer(minLength: 0)
                if payload.rows.count > 4 {
                    Button { expanded.toggle() } label: {
                        Label(expanded ? "收起" : "全部", systemImage: expanded ? "chevron.up" : "chevron.down")
                            .font(.footnote.weight(.medium)).frame(minHeight: 44)
                    }.buttonStyle(.plain).accessibilityIdentifier("serviceCard.expand")
                }
                Button {
                    let lines = [payload.title, payload.metric, payload.subtitle, payload.status, payload.detail].compactMap { $0 }
                        + payload.rows.map { [$0.title, $0.subtitle, $0.value, $0.detail].compactMap { $0 }.joined(separator: " · ") }
                    UIPasteboard.general.string = lines.joined(separator: "\n")
                    copied = true
                } label: {
                    Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.footnote.weight(.medium)).frame(minHeight: 44)
                }.buttonStyle(.plain).accessibilityIdentifier("serviceCard.copy")
            }
        }
        .padding(15).frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(ToolCardStyle.stroke, lineWidth: 0.75) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("result.facts")
        .alert("无法打开地图 App", isPresented: $mapOpenError) {
            Button("好", role: .cancel) {}
        } message: { Text("请确认已安装该地图 App。未启动导航。") }
    }

    private func placeRow(_ row: ServiceCardPayload.Row, index: Int) -> some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                Circle().fill(ToolCardStyle.surface).frame(width: 30, height: 30)
                Text(String(index + 1)).font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(tint)
            }.accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(row.title).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                if let locality = row.detail ?? row.value {
                    Text(locality).font(.caption.weight(.medium)).foregroundStyle(tint)
                }
                if let address = row.subtitle {
                    Text(address).font(.caption).foregroundStyle(ToolCardStyle.label).fixedSize(horizontal: false, vertical: true)
                }
                if let point = row.point,
                   let url = point.markerURL(name: row.title, address: row.subtitle ?? "", providerHost: payload.host) {
                    Button {
                        openURL(url) { accepted in
                            if !accepted { mapOpenError = true }
                        }
                    } label: {
                        Label("在地图查看", systemImage: "arrow.up.right").font(.caption.weight(.medium))
                            .foregroundStyle(tint).frame(minHeight: 44)
                    }.buttonStyle(.plain).accessibilityIdentifier("serviceCard.map.\(index)")
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(12)
    }

    private func timelineRow(_ row: ServiceCardPayload.Row, last: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 0) {
                Circle().strokeBorder(tint, lineWidth: 2).frame(width: 10, height: 10).padding(.top, 4)
                if !last { Rectangle().fill(ToolCardStyle.stroke).frame(width: 1).frame(maxHeight: .infinity) }
            }.frame(width: 12).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                if let value = row.value { Text(value).font(.caption).foregroundStyle(ToolCardStyle.label) }
                Text(row.title).font(.subheadline.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                if let subtitle = row.subtitle { Text(subtitle).font(.caption).foregroundStyle(ToolCardStyle.label).fixedSize(horizontal: false, vertical: true) }
                if let detail = row.detail { Text(detail).font(.caption).foregroundStyle(ToolCardStyle.label).fixedSize(horizontal: false, vertical: true) }
            }.padding(.bottom, last ? 2 : 14).frame(maxWidth: .infinity, alignment: .leading)
        }.fixedSize(horizontal: false, vertical: true)
    }

    private func listRow(_ row: ServiceCardPayload.Row) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if !receipt {
                Image(systemName: listSymbol).font(.system(size: 15, weight: .medium)).foregroundStyle(tint)
                    .frame(width: 27, height: 27)
                    .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: 8)).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(row.title).font(.subheadline.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                if let subtitle = row.subtitle { Text(subtitle).font(.caption).foregroundStyle(ToolCardStyle.label).fixedSize(horizontal: false, vertical: true) }
                if let detail = row.detail { Text(detail).font(.caption).foregroundStyle(ToolCardStyle.label).fixedSize(horizontal: false, vertical: true) }
                if let value = row.value {
                    Text(value).font(.subheadline.weight(.semibold).monospacedDigit()).foregroundStyle(tint)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(12)
    }
}



#endif
