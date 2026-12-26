import CoreGraphics
import SwiftUI
import UIKit


/// Native SwiftUI port of Rare UI's `GridReveal` recursive BSP tile-splitting reveal animation.
/// Works identically for streaming (SSE partial frames) and non-streaming image & video generation.
struct RareGridRevealView: View {
    /// Final or latest partial image. Nil while still generating without pixels.
    let image: UIImage?
    /// True once `image` is the final landed image/poster; false while waiting or showing a streaming partial frame.
    let isFinal: Bool
    /// Target aspect ratio (width / height).
    let aspectRatio: CGFloat
    // IT-1224-ORDER (ReplyLayout.swift). A downloaded still already has
    // measured dimensions. Loading placeholders and video posters stay bounded.
    var useMeasuredAspect = false
    /// Estimated generation duration in seconds used for asymptotic self-paced splitting while waiting.
    var estimatedDuration: Double = 8.0
    /// Optional external progress (0...1), e.g., from SSE partial frames. Nil = self-paced curve.
    var progress: Double? = nil
    /// Optional quiet bottom-left shimmer caption (nil for clean image-only look; e.g. video status/timer).
    var caption: String? = nil
    /// Set false for already-revealed historical cards so they render directly with zero animation/overhead.
    var animateReveal: Bool = true
    /// Called once when the reveal animation reaches the settled sharp photo.
    var onRevealComplete: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var engine = GridRevealEngine()
    @State private var lastImageIdentity: ObjectIdentifier?
    @State private var lastFinalState = false

    private var clampedAspect: CGFloat {
        useMeasuredAspect ? aspectRatio : min(1.9, max(0.52, aspectRatio))
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if isFinal && (!animateReveal || reduceMotion || engine.settled), let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: useMeasuredAspect ? .fit : .fill)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: reduceMotion || engine.settled)) { timeline in
                    Canvas { ctx, size in
                        engine.tick(
                            now: timeline.date.timeIntervalSinceReferenceDate,
                            ready: isFinal && image != nil,
                            externalProgress: progress,
                            estimatedDuration: estimatedDuration,
                            reduced: reduceMotion
                        )
                        engine.draw(
                            in: &ctx,
                            size: size,
                            dark: colorScheme == .dark,
                            displayImage: image
                        )
                    }
                }
            }

            if let caption, !caption.isEmpty, !(isFinal && engine.settled) {
                RareGridCaptionPill(text: caption, reduced: reduceMotion)
                    .padding(12)
                    .transition(.opacity)
            }
        }
        .aspectRatio(clampedAspect, contentMode: .fit)
        .onAppear {
            engine.configure(aspect: Double(clampedAspect), onComplete: onRevealComplete)
            syncImageIfNeeded()
        }
        .onChange(of: isFinal) { _, _ in syncImageIfNeeded() }
        .onChange(of: image?.size) { _, _ in syncImageIfNeeded() }
        .onChange(of: ObjectIdentifier(image ?? GridRevealEngine.sentinelImage)) { _, _ in syncImageIfNeeded() }
    }

    private func syncImageIfNeeded() {
        guard animateReveal else {
            if isFinal && image != nil { engine.markImmediatelySettled() }
            return
        }
        let nextId = image.map(ObjectIdentifier.init)
        if nextId == lastImageIdentity && isFinal == lastFinalState { return }
        lastImageIdentity = nextId
        lastFinalState = isFinal
        if let image {
            engine.ingest(image: image, isFinal: isFinal)
            if reduceMotion && isFinal {
                engine.markImmediatelySettled()
                onRevealComplete?()
            }
        }
    }
}

private struct RareGridCaptionPill: View {
    let text: String
    let reduced: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduced)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let cycle = (t / 2.1).truncatingRemainder(dividingBy: 1.0)
            let sweep = min(1.0, cycle / 0.76)

            Text(text)
                .font(.caption2.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(Color.white.opacity(reduced ? 0.80 : 0.62))
                .overlay {
                    if !reduced {
                        GeometryReader { geo in
                            LinearGradient(
                                colors: [.clear, Color.white.opacity(0.98), .clear],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(width: max(36, geo.size.width * 0.45))
                            .offset(x: (geo.size.width + 60) * sweep - 45)
                        }
                        .mask {
                            Text(text)
                                .font(.caption2.weight(.medium))
                                .monospacedDigit()
                        }
                    }
                }
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.black.opacity(0.45), in: Capsule())
                .background(.ultraThinMaterial.opacity(0.35), in: Capsule())
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Recursive BSP Grid Engine (Exact Rare UI Math & Pacing)

@MainActor @Observable final class GridRevealEngine {
    static let sentinelImage = UIImage()

    private static let cellCount = 180
    private static let openingCells = 4
    private static let holdCeiling = 0.90
    private static let waitCap = 0.72
    private static let lastSplit = 0.92
    private static let morphSpan = 0.055
    private static let sampleSize = 128
    private static let colorFadeDuration = 0.42
    private static let gutterFrom = 0.35
    private static let gutterTo = 0.75
    private static let photoFrom = 0.93

    private final class Cell {
        let x: Double
        let y: Double
        let w: Double
        let h: Double
        var r: Double = 0
        var g: Double = 0
        var b: Double = 0
        let tone: Double
        var detail: Double = 0
        var splitAt: Double = 0
        weak var parent: Cell?
        var kids: (Cell, Cell)?

        init(x: Double, y: Double, w: Double, h: Double, parent: Cell?) {
            self.x = x; self.y = y; self.w = w; self.h = h
            self.tone = GridRevealEngine.hash(x + 3.1, y + 1.7, w * 31.7)
            self.parent = parent
        }
    }

    private struct Patch {
        var x: Double, y: Double, w: Double, h: Double
        var r: Double, g: Double, b: Double
        var tone: Double
    }

    private(set) var settled = false

    @ObservationIgnored private var root: Cell?
    @ObservationIgnored private var branches: [Cell] = []
    @ObservationIgnored private var builtAspect: Double = 0
    @ObservationIgnored private var lastTickTime: Double = 0
    @ObservationIgnored private var elapsed: Double = 0
    @ObservationIgnored private var eased: Double = 0
    @ObservationIgnored private var split: Double = 0
    @ObservationIgnored private var hasColors = false
    @ObservationIgnored private var colorStartedAt: Double = -1
    @ObservationIgnored private var finalLoadedAt: Double = -1
    @ObservationIgnored private var firedComplete = false
    @ObservationIgnored private var onComplete: (() -> Void)?

    func configure(aspect: Double, onComplete: (() -> Void)?) {
        self.onComplete = onComplete
        if root == nil || abs(builtAspect - aspect) > 0.05 {
            buildTree(aspect: max(0.3, aspect))
        }
    }

    func markImmediatelySettled() {
        settled = true
        split = 1
        eased = 1
    }

    func ingest(image: UIImage, isFinal: Bool) {
        if root == nil { buildTree(aspect: max(0.3, Double(image.size.width / max(1, image.size.height)))) }
        guard let root else { return }
        if let pixels = Self.sampleRGBA(image: image, size: Self.sampleSize) {
            Self.measureTree(root: root, pixels: pixels, size: Self.sampleSize)
            Self.orderByDetail(branches: branches, openedBefore: split)
            let now = Date.timeIntervalSinceReferenceDate
            if !hasColors {
                colorStartedAt = now
                hasColors = true
            }
            if isFinal && finalLoadedAt < 0 {
                finalLoadedAt = now
                // If an already-finished image mounts directly, start with partial mosaic so the reveal feels crisp and snappy (~0.95s).
                if elapsed < 0.08 {
                    eased = max(eased, 0.34)
                    split = max(split, 0.24)
                }
            }
        }
    }

    func tick(now: Double, ready: Bool, externalProgress: Double?, estimatedDuration: Double, reduced: Bool) {
        guard !settled else { return }
        if reduced {
            split = ready ? 1.0 : Self.waitCap
            eased = split
            if ready { finish() }
            return
        }
        if lastTickTime == 0 { lastTickTime = now }
        let dt = min(max(0, now - lastTickTime), 0.05)
        lastTickTime = now
        elapsed += dt

        let target: Double
        if ready {
            target = 1.0
        } else if let externalProgress {
            target = min(Self.clamp01(externalProgress), Self.holdCeiling)
        } else {
            let span = max(1.0, estimatedDuration)
            target = Self.holdCeiling * (1.0 - exp(-elapsed / span))
        }

        eased += (target - eased) * (1.0 - exp(-dt * 5.5))
        let wanted = min(eased, ready ? 1.0 : Self.waitCap)
        split += (wanted - split) * (1.0 - exp(-dt * 4.2))

        if ready && !firedComplete && eased > 0.992 && split > 0.985 && (finalLoadedAt < 0 || now - finalLoadedAt > Self.colorFadeDuration) {
            firedComplete = true
            let callback = onComplete
            DispatchQueue.main.async { [weak self] in
                self?.settled = true
                callback?()
            }
        }
    }

    private func finish() {
        guard !firedComplete else { return }
        firedComplete = true
        let callback = onComplete
        DispatchQueue.main.async { [weak self] in
            self?.settled = true
            callback?()
        }
    }

    func draw(in ctx: inout GraphicsContext, size: CGSize, dark: Bool, displayImage: UIImage?) {
        guard let root, size.width > 1, size.height > 1 else { return }
        let now = lastTickTime > 0 ? lastTickTime : Date.timeIntervalSinceReferenceDate
        let fade = colorStartedAt < 0 ? 0.0 : Self.smoothstep(0, Self.colorFadeDuration, now - colorStartedAt)
        let tint = hasColors ? fade : 0.0
        let width = Double(size.width)
        let height = Double(size.height)

        let baseGrey = Self.greyOf(tone: root.tone, dark: dark, clock: elapsed)
        let bgR = Self.mix(baseGrey, root.r, tint) * 0.92 / 255.0
        let bgG = Self.mix(baseGrey, root.g, tint) * 0.92 / 255.0
        let bgB = Self.mix(baseGrey, root.b, tint) * 0.92 / 255.0
        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: bgR, green: bgG, blue: bgB)))

        let soft = 1.0 - Self.smoothstep(Self.gutterFrom, Self.gutterTo, split)
        let gutter = 1.15 * soft
        let rounded = soft > 0.01

        func paint(_ p: Patch) {
            let x = p.x.rounded()
            let y = p.y.rounded()
            let w = (p.x + p.w).rounded() - x
            let h = (p.y + p.h).rounded() - y

            let onLeft = x <= 0
            let onTop = y <= 0
            let onRight = x + w >= width
            let onBottom = y + h >= height

            let left = onLeft ? 0 : gutter
            let top = onTop ? 0 : gutter
            let innerW = w - left - (onRight ? 0 : gutter)
            let innerH = h - top - (onBottom ? 0 : gutter)
            guard innerW > 0, innerH > 0 else { return }

            let grey = Self.greyOf(tone: p.tone, dark: dark, clock: elapsed)
            let r = Self.mix(grey, p.r, tint) / 255.0
            let g = Self.mix(grey, p.g, tint) / 255.0
            let b = Self.mix(grey, p.b, tint) / 255.0
            let rect = CGRect(x: x + left, y: y + top, width: innerW, height: innerH)

            if rounded {
                let rad = min(innerW, innerH) * 0.12 * soft
                let path = Path(roundedRect: rect, cornerRadii: RectangleCornerRadii(
                    topLeading: (!onLeft && !onTop) ? rad : 0,
                    bottomLeading: (!onLeft && !onBottom) ? rad : 0,
                    bottomTrailing: (!onRight && !onBottom) ? rad : 0,
                    topTrailing: (!onRight && !onTop) ? rad : 0
                ))
                ctx.fill(path, with: .color(Color(red: r, green: g, blue: b)))
            } else {
                ctx.fill(Path(rect), with: .color(Color(red: r, green: g, blue: b)))
            }
        }

        func walk(_ cell: Cell, _ p: Patch) {
            guard let kids = cell.kids, split >= cell.splitAt else {
                paint(p)
                return
            }
            let t = Self.easeOut(Self.clamp01((split - cell.splitAt) / Self.morphSpan))
            for kid in [kids.0, kids.1] {
                walk(kid, Patch(
                    x: Self.mix(p.x, kid.x * width, t),
                    y: Self.mix(p.y, kid.y * height, t),
                    w: Self.mix(p.w, kid.w * width, t),
                    h: Self.mix(p.h, kid.h * height, t),
                    r: Self.mix(p.r, kid.r, t),
                    g: Self.mix(p.g, kid.g, t),
                    b: Self.mix(p.b, kid.b, t),
                    tone: Self.mix(p.tone, kid.tone, t)
                ))
            }
        }

        walk(root, Patch(x: 0, y: 0, w: width, h: height, r: root.r, g: root.g, b: root.b, tone: root.tone))

        guard let displayImage, finalLoadedAt >= 0 else { return }
        let photoAlpha = hasColors ? Self.smoothstep(Self.photoFrom, 1.0, split) * fade : fade
        guard photoAlpha > 0.004 else { return }
        let drawRect = Self.coverRect(imageSize: displayImage.size, bounds: size)
        ctx.opacity = photoAlpha
        ctx.draw(Image(uiImage: displayImage), in: drawRect)
        ctx.opacity = 1.0
    }

    // MARK: BSP Tree Construction & Pixel Sampling

    private func buildTree(aspect: Double) {
        builtAspect = aspect
        let rootCell = Cell(x: 0, y: 0, w: 1, h: 1, parent: nil)
        var leaves: [Cell] = [rootCell]
        var branchList: [Cell] = []

        while leaves.count < Self.cellCount {
            var pick = 0
            var widest = -1.0
            for i in leaves.indices {
                let c = leaves[i]
                let area = c.w * aspect * c.h * (1.0 + 0.12 * Self.hash(c.x, c.y, 7.3))
                if area > widest { widest = area; pick = i }
            }
            let parent = leaves.remove(at: pick)
            let wide = parent.w * aspect >= parent.h
            let half = wide ? parent.w / 2.0 : parent.h / 2.0
            let a = wide
                ? Cell(x: parent.x, y: parent.y, w: half, h: parent.h, parent: parent)
                : Cell(x: parent.x, y: parent.y, w: parent.w, h: half, parent: parent)
            let b = wide
                ? Cell(x: parent.x + half, y: parent.y, w: half, h: parent.h, parent: parent)
                : Cell(x: parent.x, y: parent.y + half, w: parent.w, h: half, parent: parent)
            parent.kids = (a, b)
            branchList.append(parent)
            leaves.append(a)
            leaves.append(b)
        }

        let opening = Self.openingCells - 1
        let rest = max(1, branchList.count - opening)
        for (i, cell) in branchList.enumerated() {
            cell.splitAt = i < opening ? -Self.morphSpan : (Self.lastSplit * Double(i - opening + 1)) / Double(rest)
        }
        self.root = rootCell
        self.branches = branchList
    }

    private static func sampleRGBA(image: UIImage, size: Int) -> [UInt8]? {
        guard let cgImage = image.cgImage else { return nil }
        var bytes = [UInt8](repeating: 0, count: size * size * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &bytes,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let drawRect = coverRect(imageSize: CGSize(width: cgImage.width, height: cgImage.height), bounds: CGSize(width: size, height: size))
        // Flip vertically so row 0 corresponds to top of image, matching SwiftUI Canvas coordinates.
        ctx.translateBy(x: 0, y: CGFloat(size))
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(cgImage, in: CGRect(x: drawRect.minX, y: CGFloat(size) - drawRect.maxY, width: drawRect.width, height: drawRect.height))
        return bytes
    }

    private static func measureTree(root: Cell, pixels: [UInt8], size: Int) {
        struct Sums { var n = 0; var r = 0.0; var g = 0.0; var b = 0.0; var l = 0.0; var l2 = 0.0 }
        @discardableResult
        func gather(_ cell: Cell) -> Sums {
            var s = Sums()
            if let kids = cell.kids {
                let a = gather(kids.0)
                let b = gather(kids.1)
                s = Sums(n: a.n + b.n, r: a.r + b.r, g: a.g + b.g, b: a.b + b.b, l: a.l + b.l, l2: a.l2 + b.l2)
            } else {
                let x0 = min(size - 1, max(0, Int((cell.x * Double(size)).rounded())))
                let y0 = min(size - 1, max(0, Int((cell.y * Double(size)).rounded())))
                let x1 = min(size, max(x0 + 1, Int(((cell.x + cell.w) * Double(size)).rounded())))
                let y1 = min(size, max(y0 + 1, Int(((cell.y + cell.h) * Double(size)).rounded())))
                for y in y0..<y1 {
                    for x in x0..<x1 {
                        let idx = (y * size + x) * 4
                        let r = Double(pixels[idx])
                        let g = Double(pixels[idx + 1])
                        let b = Double(pixels[idx + 2])
                        let l = 0.299 * r + 0.587 * g + 0.114 * b
                        s.n += 1; s.r += r; s.g += g; s.b += b; s.l += l; s.l2 += l * l
                    }
                }
            }
            let n = Double(max(1, s.n))
            cell.r = s.r / n; cell.g = s.g / n; cell.b = s.b / n
            cell.detail = max(0, s.l2 / n - (s.l / n) * (s.l / n))
            return s
        }
        gather(root)
    }

    private static func orderByDetail(branches: [Cell], openedBefore: Double) {
        let pending = branches.filter { $0.splitAt > openedBefore }
        guard pending.count >= 2 else { return }
        let slots = pending.map(\.splitAt).sorted()
        var queue = pending.filter { $0.parent == nil || ($0.parent?.splitAt ?? -1) <= openedBefore }
        var next = 0
        while !queue.isEmpty && next < slots.count {
            var pick = 0
            for i in 1..<queue.count where queue[i].detail > queue[pick].detail { pick = i }
            let cell = queue.remove(at: pick)
            cell.splitAt = slots[next]
            next += 1
            if let kids = cell.kids {
                if kids.0.kids != nil { queue.append(kids.0) }
                if kids.1.kids != nil { queue.append(kids.1) }
            }
        }
    }

    private static func coverRect(imageSize: CGSize, bounds: CGSize) -> CGRect {
        let iw = max(1, imageSize.width), ih = max(1, imageSize.height)
        let s = max(bounds.width / iw, bounds.height / ih)
        let dw = iw * s, dh = ih * s
        return CGRect(x: (bounds.width - dw) / 2, y: (bounds.height - dh) / 2, width: dw, height: dh)
    }

    private static func clamp01(_ v: Double) -> Double { v > 0 ? (v < 1 ? v : 1) : 0 }
    private static func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
    private static func easeOut(_ t: Double) -> Double { 1.0 - pow(1.0 - t, 3.0) }
    private static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = clamp01((x - a) / max(0.0001, b - a))
        return t * t * (3.0 - 2.0 * t)
    }
    private nonisolated static func hash(_ x: Double, _ y: Double, _ z: Double) -> Double {
        let n = sin(x * 127.1 + y * 311.7 + z * 74.7) * 43758.5453
        return n - floor(n)
    }
    private static func greyOf(tone: Double, dark: Bool, clock: Double) -> Double {
        (dark ? 30.0 : 228.0) + tone * 13.0 + sin(clock * 1.5 + tone * 6.28) * 3.0
    }
}
