import ActivityKit
import WidgetKit
import SwiftUI

private enum IslandPalette {
    static func accent(for phase: AgentActivityAttributes.ContentState.Phase) -> Color {
        switch phase {
        case .listening: Color(red: 0.20, green: 0.78, blue: 1.0)
        case .thinking: Color(red: 0.28, green: 0.62, blue: 1.0)
        case .working: Color(red: 0.56, green: 0.44, blue: 1.0)
        case .speaking: Color(red: 0.24, green: 0.72, blue: 1.0)
        case .waitingForYou: .orange
        case .done: .green
        case .failed: .red
        case .paused: Color(red: 0.62, green: 0.78, blue: 1.0)
        }
    }

    static func isLive(_ phase: AgentActivityAttributes.ContentState.Phase) -> Bool {
        phase == .listening || phase == .thinking || phase == .working || phase == .speaking
    }

    static func symbol(for phase: AgentActivityAttributes.ContentState.Phase) -> String {
        switch phase {
        case .listening: "waveform"
        case .thinking: "sparkles"
        case .working: "gearshape.2.fill"
        case .speaking: "waveform"
        case .waitingForYou: "hand.tap.fill"
        case .paused: "sparkles"
        case .done: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        }
    }
}

/// Exact 1:1 visual match of iTalk's `VoiceOrbView` / app icon character:
/// vibrant sky-blue top (`skyRGB` -> `depthRGB` -> `mistRGB`), soft curved white cloud wave rising from the bottom-left,
/// and twin crisp pure-white rounded-rectangle eyes set cleanly in the upper-right blue sky.
private struct BrandPhaseOrb: View {
    let phase: AgentActivityAttributes.ContentState.Phase
    var size: CGFloat = 34

    private static let skyBlue = Color(red: 0.26, green: 0.66, blue: 0.99)
    private static let depthBlue = Color(red: 0.14, green: 0.46, blue: 0.94)
    private static let mistBlue = Color(red: 0.82, green: 0.94, blue: 1.0)

    private var eyeWidths: (CGFloat, CGFloat) {
        let base = size * 0.115
        return (base, base)
    }

    private var eyeHeights: (CGFloat, CGFloat) {
        switch phase {
        case .paused: (size * 0.055, size * 0.055)
        case .thinking: (size * 0.145, size * 0.112)
        case .listening: (size * 0.155, size * 0.145)
        case .failed: (size * 0.095, size * 0.145)
        default: (size * 0.142, size * 0.142)
        }
    }

    private var eyeOffset: CGSize {
        switch phase {
        case .thinking: CGSize(width: size * 0.095, height: -size * 0.145)
        case .working: CGSize(width: size * 0.075, height: -size * 0.13)
        default: CGSize(width: size * 0.075, height: -size * 0.13)
        }
    }

    private var lowerAccentGlow: Color? {
        switch phase {
        case .failed: Color(red: 1.0, green: 0.38, blue: 0.38).opacity(0.32)
        case .waitingForYou: Color.orange.opacity(0.28)
        case .done: Color(red: 0.25, green: 0.85, blue: 0.55).opacity(0.22)
        default: nil
        }
    }

    private func cloudPath(in rect: CGRect, verticalShift: CGFloat) -> Path {
        let d = min(rect.width, rect.height)
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.midX + x * d, y: rect.midY + (y + verticalShift) * d)
        }
        var path = Path()
        path.move(to: p(-0.66, -0.18))
        path.addCurve(to: p(-0.02, 0.16),
                      control1: p(-0.37, -0.30),
                      control2: p(-0.24, 0.08))
        path.addCurve(to: p(0.66, -0.02),
                      control1: p(0.26, 0.38),
                      control2: p(0.46, 0.02))
        path.addLine(to: p(0.66, 0.66))
        path.addLine(to: p(-0.66, 0.66))
        path.closeSubpath()
        return path
    }

    var body: some View {
        let widths = eyeWidths
        let heights = eyeHeights
        let corner = max(0.8, widths.0 * 0.28)
        ZStack {
            // 1. Canonical VoiceOrbView sky -> depth -> mist base gradient
            LinearGradient(
                stops: [
                    .init(color: Self.skyBlue, location: 0.0),
                    .init(color: Self.depthBlue, location: 0.48),
                    .init(color: Self.mistBlue, location: 1.0),
                ],
                startPoint: UnitPoint(x: 0.35, y: 0.0),
                endPoint: UnitPoint(x: 0.75, y: 1.0)
            )

            // 2. Signature curved white cloud wave sweeping from bottom-left under the blue sky
            GeometryReader { geo in
                let rect = CGRect(origin: .zero, size: geo.size)
                ZStack {
                    cloudPath(in: rect, verticalShift: 0.0)
                        .fill(
                            LinearGradient(
                                stops: [
                                    .init(color: .white, location: 0.0),
                                    .init(color: .white.opacity(0.96), location: 0.42),
                                    .init(color: Self.mistBlue, location: 0.78),
                                    .init(color: Self.skyBlue.opacity(0.30), location: 1.0),
                                ],
                                startPoint: UnitPoint(x: 0.28, y: 0.32),
                                endPoint: UnitPoint(x: 0.60, y: 1.0)
                            )
                        )
                        .blur(radius: size * 0.065)

                    cloudPath(in: rect, verticalShift: 0.09)
                        .fill(.white.opacity(0.55))
                        .blur(radius: size * 0.04)
                }
            }

            if let glow = lowerAccentGlow {
                RadialGradient(
                    colors: [glow, .clear],
                    center: UnitPoint(x: 0.5, y: 0.85),
                    startRadius: 1,
                    endRadius: size * 0.65
                )
            }

            // 3. Crisp pure-white rounded-rectangle eyes set in the upper-right blue sky
            HStack(spacing: size * 0.105) {
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(.white)
                    .frame(width: widths.0, height: heights.0)
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(.white)
                    .frame(width: widths.1, height: heights.1)
            }
            .offset(eyeOffset)
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(
            Circle()
                .strokeBorder(.white.opacity(0.24), lineWidth: max(0.5, size * 0.022))
        )
    }
}

/// Lock Screen (native iOS 26 Liquid Glass) and Dynamic Island (Apple HIG / Flighty-style balanced geometry).
struct AgentLiveActivity: Widget {
    private func subtitle(for context: ActivityViewContext<AgentActivityAttributes>) -> String {
        let d = context.state.detail.trimmingCharacters(in: .whitespacesAndNewlines)
        if !d.isEmpty, d != context.state.phase.label { return d }
        return context.attributes.title
    }

    private func deepLinkURL(for context: ActivityViewContext<AgentActivityAttributes>) -> URL? {
        if let cid = context.state.conversationId, !cid.isEmpty {
            return URL(string: "italk://conversation/\(cid)")
        }
        return URL(string: "italk://open")
    }

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AgentActivityAttributes.self) { context in
            // MARK: Lock Screen Banner — explicit `.clear` strips the default opaque dark platter so iOS 26/27 renders Liquid Glass
            let accent = IslandPalette.accent(for: context.state.phase)
            let live = IslandPalette.isLive(context.state.phase)
            HStack(spacing: 14) {
                BrandPhaseOrb(phase: context.state.phase, size: 42)
                VStack(alignment: .leading, spacing: 3) {
                    Text(context.state.phase.label)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(subtitle(for: context))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if let p = context.state.progress {
                    VStack(alignment: .trailing, spacing: 4) {
                        Text(p, format: .percent.precision(.fractionLength(0)))
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(accent)
                        ProgressView(value: p)
                            .tint(accent)
                            .frame(width: 54)
                    }
                } else if live {
                    HStack(spacing: 6) {
                        Image(systemName: IslandPalette.symbol(for: context.state.phase))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(accent)
                            .symbolEffect(.pulse, isActive: true)
                        Text(timerInterval: context.attributes.startedAt...Date.distantFuture, countsDown: false)
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 48, alignment: .trailing)
                    }
                } else {
                    Image(systemName: IslandPalette.symbol(for: context.state.phase))
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(accent)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .activityBackgroundTint(.clear)
            .widgetURL(deepLinkURL(for: context))
        } dynamicIsland: { context in
            // MARK: Dynamic Island — symmetrical top (.leading/.trailing) + clean full-width .bottom
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 7) {
                        BrandPhaseOrb(phase: context.state.phase, size: 26)
                        Text("iTalk")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.9))
                    }
                    .padding(.leading, 4)
                    .padding(.top, 2)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    let accent = IslandPalette.accent(for: context.state.phase)
                    let live = IslandPalette.isLive(context.state.phase)
                    if let p = context.state.progress {
                        Text(p, format: .percent.precision(.fractionLength(0)))
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(accent)
                            .padding(.trailing, 4)
                            .padding(.top, 2)
                    } else if live {
                        Text(timerInterval: context.attributes.startedAt...Date.distantFuture, countsDown: false)
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(accent)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 52, alignment: .trailing)
                            .padding(.trailing, 4)
                            .padding(.top, 2)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    let accent = IslandPalette.accent(for: context.state.phase)
                    let live = IslandPalette.isLive(context.state.phase)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .center, spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(context.state.phase.label)
                                    .font(.headline.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text(subtitle(for: context))
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.68))
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: IslandPalette.symbol(for: context.state.phase))
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(accent)
                                .symbolEffect(.pulse, isActive: live)
                        }
                        if let p = context.state.progress {
                            ProgressView(value: p)
                                .tint(accent)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.top, 4)
                    .padding(.bottom, 2)
                }
            } compactLeading: {
                BrandPhaseOrb(phase: context.state.phase, size: 22)
            } compactTrailing: {
                let accent = IslandPalette.accent(for: context.state.phase)
                if IslandPalette.isLive(context.state.phase) {
                    // Explicit fixed width prevents WidgetKit timer from stretching the compact pill across the status bar.
                    Text(timerInterval: context.attributes.startedAt...Date.distantFuture, countsDown: false)
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(accent)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 34, alignment: .trailing)
                } else {
                    Image(systemName: IslandPalette.symbol(for: context.state.phase))
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(accent)
                }
            } minimal: {
                BrandPhaseOrb(phase: context.state.phase, size: 22)
            }
            .keylineTint(IslandPalette.accent(for: context.state.phase))
            .widgetURL(deepLinkURL(for: context))
        }
    }
}
