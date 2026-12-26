import SwiftUI
import AppKit
import MapKit
import AgentRuntime

extension NSColor {
    static var label: NSColor { .labelColor }
}

// Platform adapters for the shared iOS/macOS declarative renderer.
// Never interpret a phone's local file path as a local Mac file or execute a
// mirrored UI's agent action. The original runtime owns those capabilities.
enum MarkdownStyle {
    static let lineSpacing: CGFloat = 5
    static let blockSpacing: CGFloat = 14
    static let listSpacing: CGFloat = 6
    static let codeBackground = Color.primary.opacity(0.045)
    static let codeBanner = Color.primary.opacity(0.08)
    static let corner: CGFloat = 14
    static let surface = Color.primary.opacity(0.045)
    static let hairline = Color.primary.opacity(0.13)
    static let inlineCode = Color.primary.opacity(0.08)
    static let link = Color.accentColor
}
enum ToolCardStyle {
    private static func adaptive(_ light: NSColor, _ dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }
    static let surface = adaptive(NSColor(red: 0.949, green: 0.957, blue: 0.973, alpha: 1), NSColor(red: 0.125, green: 0.129, blue: 0.145, alpha: 1))
    static let inset = adaptive(.white, NSColor(red: 0.17, green: 0.175, blue: 0.195, alpha: 1))
    static let stroke = adaptive(NSColor(red: 0.82, green: 0.84, blue: 0.88, alpha: 1), NSColor(white: 1, alpha: 0.12))
    static let label = adaptive(NSColor(red: 0.32, green: 0.36, blue: 0.42, alpha: 1), NSColor(white: 0.72, alpha: 1))
}
enum AppFeedback {
    @MainActor static func medium() { NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now) }
}
struct MarkdownAnswerView: View, Equatable {
    let text: String
    let streaming: Bool
    var body: some View { DesktopMarkdownAnswer(text: text, streaming: streaming).equatable() }
}
struct CodeBlockView: View {
    let language: String
    let code: String
    var body: some View { DesktopMarkdownAnswer(text: "```\(language)\n\(code)\n```", streaming: false) }
}
struct ChatWebsiteLink: View {
    let title: String
    let url: URL
    let subtitle: String
    let compact: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if MainlandNetworkPolicy.allows(url) { Link(title.isEmpty ? url.absoluteString : title, destination: url) }
            else { Text(title.isEmpty ? url.absoluteString : title) }
            if !subtitle.isEmpty { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
        }
    }
}
struct AnswerImage: View {
    let alt: String
    let url: URL
    @State private var load = false
    var body: some View {
        if load && MainlandNetworkPolicy.allows(url) {
            AsyncImage(url: url) { image in image.resizable().scaledToFit() } placeholder: { ProgressView() }
                .frame(maxHeight: 400)
        } else {
            Button(alt.isEmpty ? "加载图片" : alt) { load = true }
                .disabled(!MainlandNetworkPolicy.allows(url))
        }
    }
}
enum GeneratedVideoFenceView {
    static func resolveVideoURL(url: String, path: String) -> URL? {
        guard let value = URL(string: url), value.scheme == "https", MainlandNetworkPolicy.allows(value) else { return nil }
        return value
    }
}
enum GeneratedImageRecord {
    static func parseAspectRatio(_ value: String) -> CGFloat {
        let parts = value.split(separator: ":").compactMap { Double($0) }
        guard parts.count == 2, parts[0].isFinite, parts[1].isFinite, parts[0] > 0, parts[1] > 0 else { return 16.0 / 9.0 }
        return CGFloat(parts[0] / parts[1])
    }
}
struct NativeVideoFileCardView: View {
    let url: URL
    let title: String?
    let aspectRatio: CGFloat?
    let durationHint: Int?
    var body: some View { Link(destination: url) { Label(title ?? "打开视频", systemImage: "play.rectangle") } }
}
struct TableBlockView: View {
    let header: [String]
    let alignments: [MarkdownBlock.TableAlignment]
    let rows: [[String]]
    let bodySize: CGFloat
    let color: NSColor

    private func alignment(_ column: Int) -> Alignment {
        switch column < alignments.count ? alignments[column] : .leading {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    var body: some View {
        let size = bodySize * 0.92
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(header.enumerated()), id: \.offset) { c, cell in
                        MarkdownInline.text(cell, baseSize:size, color:color).font(.system(size: size, weight: .semibold))
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 12).padding(.vertical, 9)
                            .frame(minWidth: 64, maxWidth: 260, maxHeight: .infinity, alignment: alignment(c))
                    }
                }
                .background(MarkdownStyle.surface)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    Rectangle().fill(MarkdownStyle.hairline).frame(height: 0.5).gridCellUnsizedAxes(.horizontal)
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { c, cell in
                            MarkdownInline.text(cell, baseSize:size, color:color).font(.system(size: size))
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 12).padding(.vertical, 9)
                                .frame(minWidth: 64, maxWidth: 260, maxHeight: .infinity, alignment: alignment(c))
                        }
                    }
                }
            }
            .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(MarkdownStyle.hairline, lineWidth: 0.5) }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.vertical, 1)
        }
        .scrollIndicators(.visible).scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .textSelection(.enabled)
        .accessibilityIdentifier("markdown.table")
    }
}

struct StaticMapPin: Hashable {
    enum Style: Hashable { case blueDot; case marker(symbol: String, colorName: String) }
    let lat: Double
    let lon: Double
    let style: Style
}
struct StaticMapSnapshotView: View {
    let region: MKCoordinateRegion
    let pins: [StaticMapPin]
    let height: CGFloat
    var showsPOIs: Bool = false
    var body: some View {
        Map(initialPosition: .region(region), interactionModes: []) {
            ForEach(Array(pins.enumerated()), id: \.offset) { _, pin in
                Marker("", coordinate: CLLocationCoordinate2D(latitude: pin.lat, longitude: pin.lon))
            }
        }.mapStyle(.standard(pointsOfInterest: showsPOIs ? .all : .excludingAll)).frame(height: height)
    }
}
