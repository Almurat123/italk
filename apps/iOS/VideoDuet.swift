import SwiftUI

struct VideoDuet: View {
    let active: Bool
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            if active && scene == .active && !reduceTransparency {
                Edge(reduceMotion: reduceMotion)
                    .transition(.asymmetric(insertion: .identity, removal: .opacity))
            }
        }
        .animation(reduceMotion || scene != .active ? nil : .easeOut(duration: 0.48), value: active)
        .ignoresSafeArea(.container)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private struct Edge: View {
        let reduceMotion: Bool
        @State private var start = Date.now

        var body: some View {
            GeometryReader { geometry in
                let corners = geometry.containerCornerInsets
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { clock in
                    let time = reduceMotion ? 0.66 : max(0, clock.date.timeIntervalSince(start))
                    Rectangle().fill(.white)
                        .colorEffect(ShaderLibrary.iTalkDuet(.float2(geometry.size),
                            .float4(Float(corners.topLeading.width), Float(corners.topTrailing.width),
                                    Float(corners.bottomLeading.width), Float(corners.bottomTrailing.width)),
                            .float(Float(time))))
                }
            }
        }
    }
}

// The incoming text is the only clock. Reveal a small appended run without
// queuing a second typewriter stream that would fall behind audio playback.
struct VideoDuetCaption: View {
    let text: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progress = 1.0
    @State private var added = 0

    var body: some View {
        Text(verbatim: String(text.suffix(160)))
            .font(.callout.weight(.medium))
            .multilineTextAlignment(.leading)
            .lineSpacing(3)
            .lineLimit(3)
            .truncationMode(.head)
            .textRenderer(Reveal(fraction: reduceMotion ? 1 : progress, count: added))
            .shadow(color: .black.opacity(0.62), radius: 3, y: 1)
            .accessibilityIdentifier("assistant.video.caption")
            .onChange(of: text, initial: true) { before, after in
                guard !reduceMotion, !after.isEmpty else { progress = 1; return }
                let count = before != after && after.hasPrefix(before) ? after.count - before.count : after.count
                added = min(count, 18)
                progress = 0
                withAnimation(.easeOut(duration: 0.22)) { progress = 1 }
            }
    }

    private struct Reveal: TextRenderer {
        var fraction: Double
        let count: Int
        var animatableData: Double {
            get { fraction }
            set { fraction = newValue }
        }

        func draw(layout: Text.Layout, in context: inout GraphicsContext) {
            guard fraction < 1, count > 0 else {
                for line in layout { context.draw(line) }
                return
            }
            let glyphs = layout.flatMap { $0 }.flatMap { $0 }
            let start = max(0, glyphs.count - count)
            for (index, glyph) in glyphs.enumerated() {
                var layer = context
                if index >= start {
                    let offset = Double(index - start) / Double(max(1, glyphs.count - start))
                    let shown = min(1, max(0, (fraction - offset * 0.45) / 0.55))
                    layer.opacity *= shown
                    layer.translateBy(x: -5 * (1 - shown), y: 0)
                }
                layer.draw(glyph)
            }
        }
    }
}
