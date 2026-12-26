import Foundation
import SwiftUI
import AVFoundation
import AssistantCore
import AgentRuntime

// IT-1225-PRIVATE. A drawing belongs to one authorized frame in the current conversation.
// Keep the camera overlay and audio sink independent of the transport.
struct GuideMark: Codable, Sendable {
    enum Kind: String, Codable { case arrow, ellipse, box, pen, label }
    enum Ink: String, Codable {
        case yellow, mint, cyan, red, white
        var color: Color {
            switch self {
            case .yellow: Color(red: 1, green: 0.86, blue: 0.21)
            case .mint: .mint
            case .cyan: .cyan
            case .red: .red
            case .white: .white
            }
        }
    }
    let kind: Kind
    let color: Ink
    let points: [Double]
    let label: String

    var valid: Bool {
        guard points.count.isMultiple(of: 2), points.allSatisfy({ $0.isFinite && (0...1).contains($0) }),
              label.count <= 48, !label.contains("\n") else { return false }
        switch kind {
        case .label: return points.count == 2 && !label.isEmpty
        case .pen: return (4...128).contains(points.count)
        default: return points.count == 4
        }
    }
}

struct GuideFrame: Identifiable {
    let id = UUID()
    let image: UIImage
    let bytes: Data
    let marks: [GuideMark]

    init?(_ data: Data, marks: [GuideMark]) {
        guard (1...8).contains(marks.count), marks.allSatisfy(\.valid),
              data.count <= LiveFrameEncoding.byteLimit, let image = UIImage(data: data),
              max(image.size.width, image.size.height) <= 1920 else { return nil }
        self.image = image; bytes = data; self.marks = marks
    }
}

// IT-1225-CONTINUITY (AssistantCore/CallStream.swift). Keep the preview, safe areas and controls in place.
// Retain the unmarked image only until the first fresh sample arrives after a restart.
struct GuidedCamera: View {
    let buffer: LiveCameraBuffer
    let frame: GuideFrame?
    var mirrored = false
    @State private var held: GuideFrame?

    var body: some View {
        ZStack {
            LiveCameraPreview(buffer: buffer, matchGuideViewport: true).accessibilityHidden(true)
            if let visible = frame ?? held {
                GuideCanvas(frame: visible, mirrored: mirrored, showMarks: frame != nil)
                    .id(visible.id)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped().ignoresSafeArea().allowsHitTesting(false)
        .task(id: frame?.id) {
            if let frame { held = frame; return }
            guard held != nil else { return }
            for _ in 0..<80 where buffer.latest() == nil && buffer.errorMessage == nil {
                do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
            }
            if !Task.isCancelled { held = nil }
        }
    }
}

// IT-1225-MIC (AssistantView.swift). The lower vignette backs this label.
// Sampling the middle of the camera would give the wrong contrast here.
struct VideoProgressText: View {
    let title: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ActivityText(text: title, active: true)
            .font(.headline)
            .multilineTextAlignment(.center)
            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.72), radius: 2, y: 1)
            .contentTransition(.opacity)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: title)
            .accessibilityIdentifier("assistant.video.state")
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, alignment: .center)
            .allowsHitTesting(false)
    }
}

private struct GuideCanvas: View {
    let frame: GuideFrame
    let mirrored: Bool
    let showMarks: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var drawn = false

    var body: some View {
        GeometryReader { view in
            let viewport = CameraViewport(image: frame.image.size, viewport: view.size, mirrored: mirrored)
            Image(uiImage: frame.image).resizable()
                .frame(width: viewport.rect.width, height: viewport.rect.height)
                .scaleEffect(x: mirrored ? -1 : 1, y: 1)
                .position(x: viewport.rect.midX, y: viewport.rect.midY)
            if showMarks {
                Canvas { ctx, size in
                    for mark in frame.marks { draw(mark, in: size, viewport: viewport, context: &ctx) }
                }.opacity(drawn ? 1 : 0)
            }
        }
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("已定格画面 " + frame.marks.map(\.label).joined(separator: " "))
        .accessibilityIdentifier("guide.canvas")
        .onAppear { withAnimation(reduced ? nil : .easeOut(duration: 0.25)) { drawn = true } }
    }

    private func draw(_ mark: GuideMark, in size: CGSize, viewport: CameraViewport, context: inout GraphicsContext) {
        let points = stride(from: 0, to: mark.points.count, by: 2).map {
            viewport.point(x: mark.points[$0], y: mark.points[$0 + 1])
        }
        guard let start = points.first, let end = points.last else { return }
        var path = Path()
        let bounds = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                            width: abs(end.x - start.x), height: abs(end.y - start.y))
        switch mark.kind {
        case .pen: path.addLines(points)
        case .box: path.addRoundedRect(in: bounds, cornerSize: .init(width: 9, height: 9))
        case .ellipse: path.addEllipse(in: bounds)
        case .arrow:
            path.move(to: start); path.addLine(to: end)
            let angle = atan2(end.y - start.y, end.x - start.x)
            for d in [-0.52, 0.52] {
                path.move(to: end)
                path.addLine(to: CGPoint(x: end.x - 16 * cos(angle + d), y: end.y - 16 * sin(angle + d)))
            }
        case .label: path.addEllipse(in: CGRect(x: start.x - 4, y: start.y - 4, width: 8, height: 8))
        }
        context.stroke(path, with: .color(.black.opacity(0.64)), style: .init(lineWidth: 6, lineCap: .round, lineJoin: .round))
        context.stroke(path, with: .color(mark.color.color), style: .init(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
        // A second copy of a tiny key's legend would cover its neighbor.
        let keycap = (mark.kind == .box || mark.kind == .ellipse) && mark.label.count == 1
            && mark.label.first?.isASCII == true && mark.label.first?.isLetter == true && bounds.width <= 68
        if !mark.label.isEmpty && !keycap {
            let label = context.resolve(Text(mark.label).font(.system(size: 14, weight: .semibold)).foregroundColor(.white))
            let measured = label.measure(in: CGSize(width: max(40, size.width - 30), height: 70))
            let w = measured.width + 18, h = measured.height + 10
            let x = max(0, min(start.x - w / 2, size.width - w))
            let y = start.y > h + 12 ? start.y - h - 10 : min(size.height - h, start.y + 10)
            let rect = CGRect(x: x, y: y, width: w, height: h)
            context.fill(Path(roundedRect: rect, cornerRadius: 9), with: .color(.black.opacity(0.84)))
            context.draw(label, in: rect.insetBy(dx: 9, dy: 5))
        }
    }
}

@MainActor @Observable final class VideoGuidance {
    static let shared = VideoGuidance()
    private(set) var frozen: GuideFrame?
    @ObservationIgnored private var binding: (conversation: UUID, attachment: UUID, bytes: Data)?
    @ObservationIgnored private(set) var epoch = UUID()

    func reset() {
        epoch = UUID()
        binding = nil
        frozen = nil
    }

    func bind(_ image: ModelImage?, conversation: UUID, epoch: UUID) {
        guard epoch == self.epoch else { return }
        binding = nil
        guard let image, let data = try? Data(contentsOf: URL(fileURLWithPath: image.filePath)),
              data.count <= LiveFrameEncoding.byteLimit else { return }
        binding = (conversation, image.attachmentId, data)
    }

    func display(_ args: JSONValue, context: ToolContext) throws -> ToolOutput {
        guard let binding, binding.conversation == context.conversationId, binding.attachment == context.liveCameraAttachment,
              UIApplication.shared.applicationState == .active, AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
              AgentPlatform.shared.settings.isOn(.vision), AgentPlatform.shared.settings.isOn(.camera)
        else { throw AppFailure.message("没有本轮可标注的相机画面，请重新对准目标。") }
        guard let raw = args["marks"], let marks = try? JSONDecoder().decode([GuideMark].self, from: Data(raw.compactString.utf8)),
              let frame = GuideFrame(binding.bytes, marks: marks) else { throw AppFailure.message("请提供有效的画面标注和归一化坐标。") }
        frozen = frame
        return ToolOutput(value: .object(["displayed": .bool(true), "count": .number(Double(marks.count))]),
                          summary: "已在通话画面上标注 \(marks.count) 处")
    }
}

// IT-1225-CONTINUITY (AssistantCore/CallStream.swift). Only the device render clock consumes PCM.
// Both real-time transports use the same sink; no UI callbacks or scheduling per network packet.
@MainActor final class LiveSpeaker {
    let queue: CallPCMBuffer
    private let engine = AVAudioEngine()
    private let source: AVAudioSourceNode
    private let format: AVAudioFormat

    init(seconds: Int = 2) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(CallPCMBuffer.rate), channels: 1)
        else { throw AppFailure.message("无法初始化通话音频。") }
        self.format = format
        let queue = CallPCMBuffer(seconds: seconds)
        self.queue = queue
        source = AVAudioSourceNode(format: format, renderBlock: Self.callback(queue))
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
    }

    private nonisolated static func callback(_ queue: CallPCMBuffer) -> AVAudioSourceNodeRenderBlock {
        { silent, _, frames, audio in
            let block = audio.pointee.mBuffers
            guard let dest = block.mData, block.mNumberChannels == 1, block.mDataByteSize >= frames * 4
            else { return kAudio_ParamError }
            let n = queue.render(into: dest.assumingMemoryBound(to: Float.self), count: Int(frames))
            silent.pointee = ObjCBool(n == 0)
            return noErr
        }
    }

    func start() throws { engine.prepare(); try engine.start() }
    func stop() { engine.stop(); queue.discard() }
}
