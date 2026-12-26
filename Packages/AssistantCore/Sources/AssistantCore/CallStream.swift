import Foundation
import CoreGraphics
import Synchronization


/// One writer (the session), one reader (the audio render thread). No lock, task or allocation on the reader.
/// Producer publishes only complete samples. Consumer releases slots after copying, including at wrap-around.
public final class CallPCMBuffer: @unchecked Sendable {
    public static let rate = 24000
    private let capacity: Int
    private let samples: UnsafeMutablePointer<Float>
    private let writeHead = Atomic<Int>(0)
    private let readHead = Atomic<Int>(0)
    private let discardThrough = Atomic<Int>(0)
    private let finishedThrough = Atomic<Int>(0)
    private let starved = Atomic<Int>(0)

    // Only the render thread accesses these fields.
    private var playing = false
    private var threshold = 2880 // 120 ms
    private var waiting = 0
    private var lastDiscard = 0
    private var playedSinceStart = 0

    public init(seconds: Int = 2) {
        capacity = Self.rate * min(30, max(1, seconds))
        samples = .allocate(capacity: capacity)
        samples.initialize(repeating: 0, count: capacity)
    }

    deinit {
        samples.deinitialize(count: capacity)
        samples.deallocate()
    }

    public var queued: Int {
        max(0, writeHead.load(ordering: .acquiring) - max(readHead.load(ordering: .acquiring), discardThrough.load(ordering: .acquiring)))
    }
    public var underruns: Int { starved.load(ordering: .relaxed) }

    /// Returns peak magnitude, or nil if the packet is malformed or would overwrite buffered samples.
    public func push(_ data: Data, offset: Int = 0) -> Float? {
        guard offset >= 0, offset < data.count, (data.count - offset).isMultiple(of: 2) else { return nil }
        let n = (data.count - offset) / 2
        let start = writeHead.load(ordering: .relaxed)
        guard n <= capacity - (start - readHead.load(ordering: .acquiring)) else { return nil }
        var peak: Float = 0
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var dst = start % capacity
            for i in 0..<n {
                let raw = bytes.loadUnaligned(fromByteOffset: offset + i * 2, as: Int16.self)
                let value = Float(Int16(littleEndian: raw)) / 32768
                samples[dst] = value
                peak = max(peak, abs(value))
                dst += 1
                if dst == capacity { dst = 0 }
            }
        }
        writeHead.store(start + n, ordering: .releasing)
        return peak
    }

    public func finishBurst() {
        finishedThrough.store(writeHead.load(ordering: .relaxed), ordering: .releasing)
    }

    public func discard() {
        discardThrough.store(writeHead.load(ordering: .relaxed), ordering: .releasing)
    }

    /// Always fills the requested block, including during start, loss recovery and silence.
    @discardableResult public func render(into output: UnsafeMutablePointer<Float>, count: Int) -> Int {
        guard count > 0 else { return 0 }
        output.update(repeating: 0, count: count)
        let tail = writeHead.load(ordering: .acquiring)
        let drop = discardThrough.load(ordering: .acquiring)
        if drop > lastDiscard {
            lastDiscard = drop
            readHead.store(drop, ordering: .releasing)
            playing = false; waiting = 0; threshold = 2880; playedSinceStart = 0
        }
        let head = readHead.load(ordering: .relaxed)
        let available = max(0, tail - head)
        let end = finishedThrough.load(ordering: .acquiring)
        if !playing {
            guard available > 0 else { return 0 }
            waiting += count
            // A packet-only provider may not have a response.done event. Bound tail latency.
            guard available >= threshold || end > head || waiting >= 5760 else { return 0 }
            playing = true; waiting = 0; playedSinceStart = 0
        }
        let n = min(available, count)
        let index = head % capacity
        let first = min(n, capacity - index)
        output.update(from: samples + index, count: first)
        if n > first { (output + first).update(from: samples, count: n - first) }
        readHead.store(head + n, ordering: .releasing)
        playedSinceStart += n
        if playedSinceStart >= Self.rate * 5 { threshold = 2880 }
        if n < count || (n == available && head + n == end) {
            playing = false
            if head + n != end {
                // Don't alternate a packet with a gap during a burst of delayed arrivals.
                _ = starved.wrappingAdd(1, ordering: .relaxed)
                threshold = min(5760, threshold + 1440)
            } else { threshold = 2880 }
        }
        return n
    }
}

public enum ExpressivePlayout {
    /// Limit input only to bound the autoregressive cache. Count source characters so streaming
    /// and final delivery have identical boundaries, even if punctuation is still arriving.
    static func boundary(in text: ArraySlice<Character>, final: Bool) -> Int? {
        let start = text.startIndex
        guard text.count > 180 else { return final ? text.endIndex : nil }
        let width = text.prefix(180).allSatisfy { $0.isASCII } ? 400 : 180
        guard text.count > width + 12 else { return final ? text.endIndex : nil }
        let quotes: [Character: Character] = ["“":"”", "‘":"’", "「":"」", "『":"』", "\"":"\"", "（":"）", "(":")"]
        var closers: [Character] = []
        var sentence: Int?, clause: Int?, fallback: Int?
        for i in start..<(start + width) {
            let c = text[i], next = text[i + 1]
            let closing = c == closers.last
            if closing { closers.removeLast() }
            else if let closer = quotes[c] { closers.append(closer) }
            guard closers.isEmpty, i >= start + 20 else { continue }
            if c.isASCII && next.isASCII && !c.isWhitespace && !next.isWhitespace
                && (c.isLetter || c.isNumber || ".,".contains(c)) && (next.isLetter || next.isNumber || ".,".contains(next)) { continue }
            fallback = i + 1
            if "。！？!?\n".contains(c) || (c == "." && next.isWhitespace) || closing {
                sentence = i + 1
            } else if c.isWhitespace || "，；、,;".contains(c) {
                clause = i + 1
            }
        }
        if let sentence, sentence >= start + width / 2 { return sentence }
        return clause ?? sentence ?? fallback ?? start + width
    }

    /// IT-1225-PROSODY. Keep the recent production rate local to this prompt. The first
    /// packet includes prefill, so do not extrapolate that delay into every subsequent packet.
    public struct Pace: Sendable {
        private var lastWall = 0.0
        private var lastAudio = 0.0
        private var recent: Double?
        public init() {}

        public mutating func lead(characters: Int, generated: Double, elapsed: Double,
                                  speed: Double, warming: Bool, hot: Bool, recovering: Bool) -> Double {
            let audio = generated - lastAudio
            if lastAudio > 0, audio >= 0.3, elapsed > lastWall {
                let cost = (elapsed - lastWall) / audio
                recent = recent.map { ($0 + cost) * 0.5 } ?? cost
            }
            lastAudio = generated
            lastWall = elapsed
            let mean = elapsed / max(generated, 0.001)
            let sustained = max(mean, recent ?? 0)
            // A call can slow down mid-utterance. Budget for a further rate drop
            // on a warm device without changing the user's voice or playback rate.
            let margin = characters > 55 && (warming || hot || recovering) ? 1.20 : 1
            let expected = sustained * margin
            return ExpressivePlayout.leadSeconds(characters: characters, generated: generated,
                elapsed: elapsed, speed: speed, thermalPressure: hot || recovering, workEstimate: expected)
        }
    }

    /// Reserve enough wall-clock lead for the next codec block plus the estimated deficit
    /// over the rest of this turn. A short finished utterance always flushes immediately.
    public static func leadSeconds(characters: Int, generated: Double, elapsed: Double,
                                   speed: Double, thermalPressure: Bool, workEstimate: Double? = nil) -> Double {
        let rate = max(0.5, min(2, speed))
        let remaining = max(0, Double(characters) * 0.30 - generated)
        let work = workEstimate ?? (elapsed / max(generated, 0.001))
        let reserve = characters > 55 ? 3.6 : 2.1
        let deficit = remaining * max(0, work - 1 / rate)
        return reserve + deficit + (thermalPressure ? 1.6 : 0)
    }
}

// IT-1225-PROSODY. The synchronous inference loop checks this before each frame.
// Never submit new work while inactive. Hold state briefly for transient system UI,
// but wake and reject immediately on a real background transition.
public final class SpeechActivityGate: @unchecked Sendable {
    public enum Phase: Sendable { case active, interrupted, background }
    private let signal = NSCondition()
    private var phase: Phase
    private var backgroundGeneration = 0

    public init(_ phase: Phase) { self.phase = phase }

    public func update(_ next: Phase) {
        signal.lock()
        phase = next
        if next == .background { backgroundGeneration &+= 1 }
        signal.broadcast()
        signal.unlock()
    }

    public func canCompute(grace: TimeInterval = 1.25) -> Bool {
        signal.lock()
        defer { signal.unlock() }
        guard phase == .interrupted, !Thread.isMainThread else { return phase == .active && !Task.isCancelled }
        let epoch = backgroundGeneration
        let until = Date(timeIntervalSinceNow: grace)
        while phase == .interrupted && epoch == backgroundGeneration && !Task.isCancelled {
            let remaining = until.timeIntervalSinceNow
            guard remaining > 0 else { return false }
            _ = signal.wait(until: Date(timeIntervalSinceNow: min(remaining, 0.05)))
        }
        return phase == .active && epoch == backgroundGeneration && !Task.isCancelled
    }
}

public struct CameraViewport: Sendable {
    public let rect: CGRect
    public let mirrored: Bool

    public init(image: CGSize, viewport: CGSize, mirrored: Bool) {
        let scale = max(viewport.width / max(1, image.width), viewport.height / max(1, image.height))
        let w = max(viewport.width, image.width * scale)
        let h = max(viewport.height, image.height * scale)
        let origin = CGPoint(x: (viewport.width - w) * 0.5, y: (viewport.height - h) * 0.5)
        rect = CGRect(origin: origin, size: CGSize(width: w, height: h))
        self.mirrored = mirrored
    }

    // IT-1225-PARTS (apps/iOS/VideoGuidance.swift). Invert the preview's center crop before encoding
    // a camera frame so the model can only select what the caller sees.
    public static func visibleRect(image: CGRect, viewport: CGSize) -> CGRect {
        guard image.width > 0, image.height > 0, viewport.width > 0, viewport.height > 0 else { return image }
        let scale = min(image.width / viewport.width, image.height / viewport.height)
        let width = (viewport.width * scale).rounded()
        let height = (viewport.height * scale).rounded()
        return CGRect(x: (image.midX - width / 2).rounded(), y: (image.midY - height / 2).rounded(),
                      width: width, height: height).intersection(image)
    }

    public func point(x: Double, y: Double) -> CGPoint {
        let px = rect.origin.x + CGFloat(mirrored ? 1 - x : x) * rect.size.width
        return CGPoint(x: px, y: rect.origin.y + CGFloat(y) * rect.size.height)
    }
}
