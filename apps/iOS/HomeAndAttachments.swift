import SwiftUI
import PhotosUI
import UIKit
import AgentRuntime
import AppleSkills
@preconcurrency import AVFoundation
import CoreImage
import AssistantCore

/// Empty-conversation brand mark. Quiet on purpose: the content is the composer, not the logo.
struct HomeWordmark: View {
    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 0) {
                Text("i").foregroundStyle(.tint)
                Text("Talk").foregroundStyle(.primary)
            }
            .font(.system(size: 46, weight: .semibold, design: .rounded)).tracking(-0.8)
            Text("想到什么，就说给我听").font(.subheadline).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel("iTalk").accessibilityIdentifier("assistant.wordmark")
        .frame(maxWidth: .infinity, maxHeight: .infinity).offset(y: -24)
    }
}

/// Compact horizontally scrolling prompts that sit directly above the composer. They never auto-scroll.
struct SuggestionCapsules: View {
    let suggestions: [PromptSuggestion]
    let icon: (PromptSuggestion) -> String
    let choose: (PromptSuggestion) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                EffortCapsule()
                ComputerPermissionCapsule()
                ForEach(suggestions) { suggestion in
                    Button { choose(suggestion) } label: {
                        Label(suggestion.title, systemImage: icon(suggestion))
                            .font(.subheadline).lineLimit(1).labelStyle(CapsuleLabelStyle())
                            .padding(.horizontal, 14).frame(height: 36).contentShape(Capsule())
                    }
                    .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .capsule)
                    .accessibilityIdentifier("assistant.suggestion.\(suggestion.kind.rawValue)")
                }
            }.padding(.horizontal, 12)
        }
        // Keep the native scroll viewport clipped: a scrolled-off glass pill must
        // never become visible over the drawer when the chat page moves right.
        .scrollIndicators(.hidden)
    }
}

struct ActionCapsule: Identifiable {
    let id: String
    let title: String
    let icon: String
    var enabled = true
    let action: () -> Void
}

/// The user chooses one of two approval modes. Host scope and safety checks remain independent.
struct ComputerPermissionCapsule: View {
    @Environment(RemoteDeviceCenter.self) private var devices
    @State private var confirmFull = false
    var body: some View {
        if devices.hasDevices {
            // IT-1222-HANDOFF (RemoteAgent/Client.swift). One menu identity
            // across reads, network changes and reconnection.
            let display = devices.approvalDisplay
            Menu {
                if devices.desktopBridgeOffline {
                    Text("Mac 在线，控制服务未连接。请在 Mac 上打开 iTalk Desktop 并保持运行。")
                    Button("重新检查", systemImage: "arrow.clockwise") {
                        Task { await devices.refresh(); await devices.syncComputerApprovalMode() }
                    }
                }
                if devices.computerApprovalModeAvailable {
                    Button { devices.selectComputerApprovalMode(false); AppFeedback.medium() } label: {
                        Label("逐步审批", systemImage: devices.fullComputerPermissions ? "shield" : "checkmark")
                    }
                    Button { if !devices.fullComputerPermissions || display.current?.personalAccess != true { confirmFull = true } } label: {
                        Label("全部权限", systemImage: devices.fullComputerPermissions ? "checkmark" : "shield.lefthalf.filled")
                    }
                } else {
                    if let message = devices.approvalModeError { Text(message) }
                    if display.stale {
                        Text(display.last == nil ? "等待电脑连接" : "显示上次确认的权限，连接恢复后将重新核对。")
                    } else if display.current?.available == false {
                        Text("当前共享的授权由 Mac 管理。")
                    } else {
                        Text("请确认已选择要连接的电脑。")
                    }
                    Button("重新连接", systemImage: "arrow.clockwise") {
                        Task { await devices.refresh(); await devices.syncComputerApprovalMode() }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: devices.fullComputerPermissions ? "shield.lefthalf.filled" : "shield").foregroundStyle(.tint)
                    Text(devices.approvalModeChanging ? "同步中…" : devices.approvalLabel)
                    Image(systemName: display.stale ? "wifi.slash" : devices.desktopBridgeOffline ? "exclamationmark.triangle" : "chevron.down")
                        .font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.secondary)
                        .frame(width: 13)
                }
                .font(.subheadline).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 13).frame(minWidth: 126, minHeight: 36).contentShape(Capsule())
            }
            .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .capsule)
            .disabled(devices.approvalModeChanging)
            .accessibilityHint(devices.approvalModeError ?? (display.stale ? "上次确认的权限，正在重连" : "与电脑同步权限设置"))
            .accessibilityIdentifier("composer.computerPermission")
            .confirmationDialog("启用全部权限？", isPresented: $confirmFull, titleVisibility: .visible) {
                Button("启用全部权限") { devices.selectComputerApprovalMode(true); AppFeedback.medium() }
                Button("取消", role: .cancel) { }
            } message: {
                // IT-1222-CU-ROUTE (ComputerInputRouting.swift). Describe existing focus separately from activation.
                Text("共享窗口内的点击和输入会直接执行，包括用途不明的网页操作，可能提交表单或删除内容。持续共享所有普通应用时，已授权的配对手机还可截取主屏、读取私密信息、关闭窗口，并在共享目录运行已验证的只读命令。其他终端命令仍需确认。系统权限及受保护应用限制仍有效。切回逐步审批、停止共享或解除配对即可撤销。")
            }
        }
    }
}

/// Compact thinking-effort capsule placed at the front of the composer's bottom pill row whenever the active model supports reasoning.
struct EffortCapsule: View {
    @Environment(LocalModelCenter.self) private var models
    @State private var platform = AgentPlatform.shared

    @MainActor static func isSupported(models: LocalModelCenter) -> Bool {
        guard !models.usesImageModel && !models.usesVideoModel else { return false }
        if !models.usesCloud { return true }
        guard let cloudId = models.selectedCloudId else { return false }
        let mode = models.modelMetadata(cloudId)?.reasoningMode ?? "unknown"
        return LocalModelCenter.hybridEffortModes.contains(mode)
            || LocalModelCenter.alwaysEffortModes.contains(mode)
            || LocalModelCenter.toggleOnlyModes.contains(mode)
            || mode == "always"
    }

    var body: some View {
        if !models.usesImageModel && !models.usesVideoModel {
            if models.usesCloud, let cloudId = models.selectedCloudId {
                let meta = models.modelMetadata(cloudId)
                let mode = meta?.reasoningMode ?? "unknown"
                let current = models.reasoningEffort(for: cloudId)
                if LocalModelCenter.hybridEffortModes.contains(mode) || LocalModelCenter.alwaysEffortModes.contains(mode) {
                    Menu {
                        Picker("思考程度", selection: Binding(
                            get: { models.reasoningEffort(for: cloudId) },
                            set: { value in
                                if models.setCloudReasoningEffort(value, for: cloudId) { AppFeedback.medium() }
                            }
                        )) {
                            ForEach(models.reasoningOptions(for: cloudId), id: \.self) { level in
                                Text(level == "none" ? "关闭" : Self.effortLabel(level))
                                    .tag(level)
                            }
                        }
                        .pickerStyle(.inline)
                        .menuActionDismissBehavior(.enabled)
                    } label: {
                        effortPill(text: "思考 · \(Self.effortLabel(current))", showsChevron: true, highlighted: current != "none")
                    }
                    .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .capsule)
                    .menuActionDismissBehavior(.enabled)
                    .accessibilityLabel("思考程度")
                    .accessibilityValue(current == "none" ? "关闭" : Self.effortLabel(current))
                    .accessibilityIdentifier("composer.effort")
                } else if LocalModelCenter.toggleOnlyModes.contains(mode) {
                    let isOn = current != "none"
                    Button {
                        if models.setCloudReasoningEffort(isOn ? "none" : "high", for: cloudId) { AppFeedback.medium() }
                    } label: {
                        effortPill(text: isOn ? "思考 · 开" : "思考 · 关", showsChevron: false, highlighted: isOn)
                    }
                    .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .capsule)
                    .accessibilityIdentifier("composer.effort")
                } else if mode == "always" {
                    effortPill(text: "思考 · 常开", showsChevron: false, highlighted: true)
                        .glassEffect(.regular, in: .capsule)
                        .opacity(0.75)
                        .accessibilityIdentifier("composer.effort")
                }
            } else if !models.usesCloud {
                let isOn = platform.reasoningEnabled
                Button {
                    platform.setReasoning(!isOn)
                    AppFeedback.medium()
                } label: {
                    effortPill(text: isOn ? "思考 · 开" : "思考 · 关", showsChevron: false, highlighted: isOn)
                }
                .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .capsule)
                .accessibilityIdentifier("composer.effort")
            }
        }
    }

    private func effortPill(text: String, showsChevron: Bool, highlighted: Bool) -> some View {
        HStack(spacing: 5) {
            if highlighted {
                Image(systemName: "ellipsis.circle.fill")
                    .font(.footnote.weight(.medium))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Color.accentColor)
            } else {
                Image(systemName: "ellipsis.circle")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.tint)
            }
            Text(text)
                .font(.subheadline.weight(highlighted ? .semibold : .regular))
                .foregroundStyle(highlighted ? Color.accentColor : .primary)
                .lineLimit(1)
            if showsChevron {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 13)
        .frame(height: 36)
        .contentShape(Capsule())
    }

    static func effortLabel(_ effort: String) -> String {
        switch effort {
        case "none": "关"
        case "minimal": "极低"
        case "low": "低"
        case "medium": "中"
        case "high": "高"
        case "xhigh": "超高"
        case "max": "最高"
        default: effort
        }
    }
}

/// Compact row of working shortcuts above the composer once a conversation exists.
struct ActionCapsules: View {
    let actions: [ActionCapsule]
    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                EffortCapsule()
                ComputerPermissionCapsule()
                ForEach(actions) { item in
                    Button(action: item.action) {
                        Label(item.title, systemImage: item.icon)
                            .font(.subheadline).lineLimit(1).labelStyle(CapsuleLabelStyle())
                            .padding(.horizontal, 14).frame(height: 36).contentShape(Capsule())
                    }
                    .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .capsule).disabled(!item.enabled).opacity(item.enabled ? 1 : 0.45)
                    .accessibilityIdentifier("conversation.action.\(item.id)")
                }
            }.padding(.horizontal, 12)
        }
        .scrollIndicators(.hidden)
    }
}

private struct CapsuleLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.font(.footnote.weight(.medium)).foregroundStyle(.tint)
            configuration.title.foregroundStyle(.primary)
        }
    }
}

/// Live parameter control pills shown above the composer whenever an Image or Video model is active
/// (including empty conversations), keeping image/video controls distinct from text-model shortcuts.
struct MediaParameterCapsules: View {
    @Environment(LocalModelCenter.self) private var models
    let attachmentCount: Int
    let busy: Bool
    let onPickPhoto: () -> Void

    @AppStorage(ImageGenerationService.defaultAspectRatioKey) private var imageAspectRatio = "1:1"
    @AppStorage(VideoGenerationService.defaultAspectRatioKey) private var videoAspectRatio = "16:9"
    @AppStorage(VideoGenerationService.defaultResolutionKey) private var videoResolution = "480p"
    @AppStorage(VideoGenerationService.defaultDurationKey) private var videoDuration = 5
    @AppStorage(VideoGenerationService.defaultAudioKey) private var videoAudioEnabled = true
    @AppStorage(VideoGenerationService.linkPreviousKey) private var videoLinkPrevious = false

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                if models.usesImageModel {
                    imageCapsules
                } else if models.usesVideoModel {
                    videoCapsules
                }
            }
            .padding(.horizontal, 12)
        }
        .scrollIndicators(.hidden)
        .disabled(busy)
        .opacity(busy ? 0.55 : 1)
    }

    @ViewBuilder private var imageCapsules: some View {
        let current = models.selectedImageModel
        let activeRatio = current.supportedAspectRatios.contains(imageAspectRatio)
            ? imageAspectRatio
            : (current.supportedAspectRatios.first ?? "1:1")

        Menu {
            ForEach(current.supportedAspectRatios, id: \.self) { ratio in
                Button {
                    imageAspectRatio = ratio
                    AppFeedback.medium()
                } label: {
                    if ratio == activeRatio {
                        Label(Self.ratioTitle(ratio), systemImage: "checkmark")
                    } else {
                        Text(Self.ratioTitle(ratio))
                    }
                }
            }
        } label: {
            pillLabel(icon: "aspectratio", text: "画幅 \(activeRatio)", showsChevron: true)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityIdentifier("media.param.image.aspect")

        Button(action: onPickPhoto) {
            pillLabel(
                icon: attachmentCount > 0 ? "photo.on.rectangle.angled" : "photo.badge.plus",
                text: attachmentCount > 0 ? "图生图 · \(attachmentCount)张" : "参考图",
                showsChevron: false,
                highlighted: attachmentCount > 0
            )
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityIdentifier("media.param.image.reference")

        Menu {
            ForEach(models.availableImageModels) { item in
                Button {
                    models.selectImageModel(item, activateForChat: true)
                    AppFeedback.medium()
                } label: {
                    if item.id == current.id {
                        Label("\(item.displayName) · \(item.providerLabel)", systemImage: "checkmark")
                    } else {
                        Text("\(item.displayName) · \(item.providerLabel)")
                    }
                }
            }
        } label: {
            pillLabel(icon: current.supportsEditing ? "photo.on.rectangle.angled" : "sparkles", text: current.shortName, showsChevron: true)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityIdentifier("media.param.image.model")
    }

    @ViewBuilder private var videoCapsules: some View {
        let current = models.selectedVideoModel
        let activeRatio = current.supportedAspectRatios.contains(videoAspectRatio)
            ? videoAspectRatio
            : (current.supportedAspectRatios.first ?? "16:9")
        let activeRes = current.supportedResolutions.contains(videoResolution)
            ? videoResolution
            : current.defaultResolution
        let activeDur = current.supportedDurations.contains(videoDuration)
            ? videoDuration
            : current.defaultDuration

        Button {
            videoLinkPrevious.toggle()
            AppFeedback.medium()
        } label: {
            pillLabel(icon: "link", text: videoLinkPrevious ? "续接上段 开" : "续接上段 关", showsChevron: false, highlighted: videoLinkPrevious)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityIdentifier("media.param.video.linkPrevious")
        .accessibilityHint("开启后使用本对话上一段视频的尾帧作为新视频首帧")

        Menu {
            ForEach(current.supportedAspectRatios, id: \.self) { ratio in
                Button {
                    videoAspectRatio = ratio
                    AppFeedback.medium()
                } label: {
                    if ratio == activeRatio {
                        Label(Self.ratioTitle(ratio), systemImage: "checkmark")
                    } else {
                        Text(Self.ratioTitle(ratio))
                    }
                }
            }
        } label: {
            pillLabel(icon: "aspectratio", text: "画幅 \(activeRatio)", showsChevron: true)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityIdentifier("media.param.video.aspect")

        Menu {
            ForEach(current.supportedDurations, id: \.self) { sec in
                Button {
                    videoDuration = sec
                    AppFeedback.medium()
                } label: {
                    if sec == activeDur {
                        Label("\(sec) 秒", systemImage: "checkmark")
                    } else {
                        Text("\(sec) 秒")
                    }
                }
            }
        } label: {
            pillLabel(icon: "clock", text: "时长 \(activeDur)秒", showsChevron: true)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityIdentifier("media.param.video.duration")

        Menu {
            ForEach(current.supportedResolutions, id: \.self) { res in
                Button {
                    videoResolution = res
                    AppFeedback.medium()
                } label: {
                    let label = res == "480p" ? "480p（最省额度）" : res
                    if res == activeRes {
                        Label(label, systemImage: "checkmark")
                    } else {
                        Text(label)
                    }
                }
            }
        } label: {
            pillLabel(icon: "sparkles.tv", text: activeRes, showsChevron: true)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityIdentifier("media.param.video.resolution")

        if current.supportsAudio {
            Button {
                videoAudioEnabled.toggle()
                AppFeedback.medium()
            } label: {
                pillLabel(
                    icon: videoAudioEnabled ? "speaker.wave.2" : "speaker.slash",
                    text: videoAudioEnabled ? "音效 开" : "音效 关",
                    showsChevron: false,
                    highlighted: videoAudioEnabled
                )
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
            .accessibilityIdentifier("media.param.video.audio")
        }

        if current.supportsImageToVideo {
            Button(action: onPickPhoto) {
                pillLabel(
                    icon: attachmentCount > 0 ? "video.badge.plus" : "photo.badge.plus",
                    text: attachmentCount > 0 ? "图生视频 · \(attachmentCount)帧" : (current.supportsLastFrame ? "首尾帧" : "首帧图"),
                    showsChevron: false,
                    highlighted: attachmentCount > 0
                )
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
            .accessibilityIdentifier("media.param.video.frames")
        }

        Menu {
            ForEach(models.availableVideoModels) { item in
                Button {
                    models.selectVideoModel(item, activateForChat: true)
                    AppFeedback.medium()
                } label: {
                    if item.id == current.id {
                        Label("\(item.displayName) · \(item.priceLabel)", systemImage: "checkmark")
                    } else {
                        Text("\(item.displayName) · \(item.priceLabel)")
                    }
                }
            }
        } label: {
            pillLabel(icon: "film", text: current.shortName, showsChevron: true)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityIdentifier("media.param.video.model")
    }

    private func pillLabel(icon: String, text: String, showsChevron: Bool, highlighted: Bool = false) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.footnote.weight(.medium))
                .foregroundStyle(highlighted ? Color.accentColor : Color.accentColor)
            Text(text)
                .font(.subheadline.weight(highlighted ? .semibold : .regular))
                .foregroundStyle(highlighted ? Color.accentColor : .primary)
                .lineLimit(1)
            if showsChevron {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 13)
        .frame(height: 36)
        .contentShape(Capsule())
    }

    private static func ratioTitle(_ ratio: String) -> String {
        switch ratio {
        case "1:1": "1:1 · 方形"
        case "3:4": "3:4 · 竖版海报"
        case "4:3": "4:3 · 横版插画"
        case "16:9": "16:9 · 横屏宽画"
        case "9:16": "9:16 · 手机竖屏"
        case "3:2": "3:2 · 经典横画"
        case "2:3": "2:3 · 经典竖画"
        default: ratio
        }
    }
}

private final class StillCamera: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "italk.still.camera", qos: .userInitiated)
    private let output = AVCapturePhotoOutput()
    private var input: AVCaptureDeviceInput?
    private var completion: (@MainActor @Sendable (Data?, String?) -> Void)?
    private var captureID: Int64?
    private var active = false

    func start(position: AVCaptureDevice.Position, report: @escaping @MainActor @Sendable (Bool, Bool, String?) -> Void) {
        queue.async { [self] in
            active = true
            guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
                Task { @MainActor in report(false, false, "请在系统设置中允许相机访问") }
                return
            }
            if input?.device.position != position || !session.outputs.contains(output) {
                session.beginConfiguration()
                if session.canSetSessionPreset(.photo) { session.sessionPreset = .photo }
                let old = input
                if let old { session.removeInput(old) }
                input = nil
                if let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
                   let next = try? AVCaptureDeviceInput(device: device), session.canAddInput(next) {
                    session.addInput(next); input = next
                } else if let old, session.canAddInput(old) {
                    session.addInput(old); input = old
                }
                if !session.outputs.contains(output), session.canAddOutput(output) { session.addOutput(output) }
                session.commitConfiguration()
            }
            guard let device = input?.device, device.position == position, session.outputs.contains(output) else {
                if session.isRunning { session.stopRunning() }
                Task { @MainActor in report(false, false, "相机不可用，请重试") }
                return
            }
            if !session.isRunning { session.startRunning() }
            let ready = session.isRunning, flash = device.hasFlash
            Task { @MainActor in report(ready, flash, ready ? nil : "相机启动失败，请重试") }
        }
    }

    func stop() {
        queue.async { [self] in
            active = false
            completion = nil
            captureID = nil
            if session.isRunning { session.stopRunning() }
        }
    }

    func takePhoto(flash: Bool, completion callback: @escaping @MainActor @Sendable (Data?, String?) -> Void) {
        queue.async { [self] in
            guard active, session.isRunning, completion == nil else {
                Task { @MainActor in callback(nil, "相机尚未就绪") }; return
            }
            if let connection = output.connection(with: .video) {
                if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
                if connection.isVideoMirroringSupported {
                    connection.automaticallyAdjustsVideoMirroring = false
                    connection.isVideoMirrored = input?.device.position == .front
                }
            }
            let settings = AVCapturePhotoSettings()
            if flash, input?.device.hasFlash == true { settings.flashMode = .on }
            completion = callback
            captureID = settings.uniqueID
            output.capturePhoto(with: settings, delegate: self)
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let data = error == nil ? photo.fileDataRepresentation() : nil
        let id = photo.resolvedSettings.uniqueID
        queue.async { [self] in
            guard active, captureID == id, let callback = completion else { return }
            completion = nil
            captureID = nil
            Task { @MainActor in callback(data, data == nil ? "拍摄失败，请重试" : nil) }
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        guard error != nil else { return }
        let id = resolvedSettings.uniqueID
        queue.async { [self] in
            guard captureID == id, let callback = completion else { return }
            captureID = nil; completion = nil
            Task { @MainActor in callback(nil, "拍摄失败，请重试") }
        }
    }
}

private struct StillCameraPreview: UIViewRepresentable {
    let camera: StillCamera
    func makeUIView(context: Context) -> LiveCameraPreview.Surface {
        let view = LiveCameraPreview.Surface()
        view.preview.session = camera.session
        view.preview.videoGravity = .resizeAspect
        return view
    }
    func updateUIView(_ uiView: LiveCameraPreview.Surface, context: Context) { uiView.setNeedsLayout() }
}

/// The same normalized, top-left coordinate space is used by OCR, finger
/// selection, overlay drawing, and the pixel crop. Letterbox margins never
/// participate in the gesture.
private struct PhotoSelectionCanvas: View {
    let page: UIImage
    let regions: [ImageAnalysis.Region]
    @Binding var selection: CGRect?
    @State private var drag: Drag?
    private enum Mode { case draw, move, resize(CGPoint) }
    private struct Drag {
        let start: CGPoint
        let previous: CGRect?
        let mode: Mode
    }
    private let corners: [CGPoint] = [.init(x: 0, y: 0), .init(x: 1, y: 0), .init(x: 0, y: 1), .init(x: 1, y: 1)]

    var body: some View {
        GeometryReader { proxy in
            let imageSize = page.size
            let scale = min(proxy.size.width / max(1, imageSize.width), proxy.size.height / max(1, imageSize.height))
            let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
            ZStack(alignment: .topLeading) {
                Image(uiImage: page).resizable().frame(width: size.width, height: size.height)
                if let selection {
                    let r = pixels(selection, in: size)
                    Path { path in
                        path.addRect(CGRect(origin: .zero, size: size))
                        path.addRect(r)
                    }.fill(.black.opacity(0.48), style: FillStyle(eoFill: true))
                    Rectangle().strokeBorder(.white, lineWidth: 1.5)
                        .frame(width: r.width, height: r.height).position(x: r.midX, y: r.midY)
                    ForEach(0..<corners.count, id: \.self) { i in
                        let c = corners[i]
                        RoundedRectangle(cornerRadius: 2).fill(.white)
                            .frame(width: 10, height: 10)
                            .position(x: r.minX + r.width * c.x, y: r.minY + r.height * c.y)
                    }
                } else {
                    ForEach(regions) { region in
                        let r = pixels(region.rect, in: size)
                        RoundedRectangle(cornerRadius: 3).strokeBorder(.white.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .frame(width: r.width, height: r.height)
                            .position(x: r.midX, y: r.midY)
                    }
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { value in
                    guard size.width > 0, size.height > 0 else { return }
                    if drag == nil { drag = begin(value.startLocation, size: size) }
                    guard let drag, hypot(value.translation.width, value.translation.height) >= 5 else { return }
                    selection = changed(drag, at: value.location, size: size)
                }
                .onEnded { value in
                    defer { drag = nil }
                    guard let drag else { return }
                    if hypot(value.translation.width, value.translation.height) < 5 {
                        let p = normalized(value.location, in: size)
                        if drag.previous == nil, let region = regions.filter({ $0.rect.contains(p) }).min(by: {
                            $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height
                        }) { selection = region.rect; AppFeedback.light() }
                    } else if let rect = changed(drag, at: value.location, size: size),
                              rect.width * size.width >= 14, rect.height * size.height >= 14 {
                        selection = rect; AppFeedback.light()
                    } else { selection = drag.previous }
                })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("图片选区")
            .accessibilityValue(selection == nil ? "原图" : "已选择区域")
            .accessibilityHint("拖动手指框选，拖动四角调整大小")
            .accessibilityIdentifier("smartCamera.selection")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func pixels(_ rect: CGRect, in size: CGSize) -> CGRect {
        CGRect(x: rect.minX * size.width, y: rect.minY * size.height,
               width: rect.width * size.width, height: rect.height * size.height)
    }
    private func normalized(_ p: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(x: min(1, max(0, p.x / max(1, size.width))), y: min(1, max(0, p.y / max(1, size.height))))
    }
    private func begin(_ point: CGPoint, size: CGSize) -> Drag {
        let start = normalized(point, in: size)
        if let selection {
            let r = pixels(selection, in: size)
            if let corner = corners.first(where: {
                hypot(point.x - (r.minX + r.width * $0.x), point.y - (r.minY + r.height * $0.y)) <= 24
            }) {
                return Drag(start: start, previous: selection,
                    mode: .resize(CGPoint(x: selection.minX + selection.width * (1 - corner.x),
                                          y: selection.minY + selection.height * (1 - corner.y))))
            }
            if selection.contains(start) { return Drag(start: start, previous: selection, mode: .move) }
        }
        return Drag(start: start, previous: selection, mode: .draw)
    }
    private func changed(_ drag: Drag, at point: CGPoint, size: CGSize) -> CGRect? {
        let p = normalized(point, in: size)
        switch drag.mode {
        case .move:
            guard let r = drag.previous else { return nil }
            return CGRect(x: min(1 - r.width, max(0, r.minX + p.x - drag.start.x)),
                          y: min(1 - r.height, max(0, r.minY + p.y - drag.start.y)), width: r.width, height: r.height)
        case .draw: return ImageAnalysis.selectionRect(from: drag.start, to: p)
        case .resize(let anchor): return ImageAnalysis.selectionRect(from: anchor, to: p)
        }
    }
}

struct SmartCameraSheet: View {
    let submitted: (ImageAttachment, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var question: String
    @State private var camera = StillCamera()
    @State private var page: UIImage?
    @State private var regions: [ImageAnalysis.Region] = []
    @State private var selection: CGRect?
    @State private var ready = false
    @State private var capturing = false
    @State private var preparing = false
    @State private var hasFlash = false
    @State private var flash = false
    @State private var front = false
    @State private var problem: String?
    @State private var cameraGeneration = UUID()
    @State private var photo: PhotosPickerItem?
    @FocusState private var questionFocused: Bool

    init(question: String, submitted: @escaping (ImageAttachment, String) -> Void) {
        _question = State(initialValue: question); self.submitted = submitted
    }
    static var isAvailable: Bool {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            GeometryReader { proxy in
                if let page {
                    PhotoSelectionCanvas(page: page, regions: regions, selection: $selection)
                        .allowsHitTesting(!preparing)
                } else {
                    ZStack {
                        StillCameraPreview(camera: camera)
                            .aspectRatio(3 / 4 as CGFloat, contentMode: .fit)
                        if !ready && problem == nil {
                            ProgressView().tint(.white)
                        }
                        if let problem {
                            VStack(spacing: 12) {
                                Image(systemName: "camera.fill").font(.title2)
                                Text(problem).font(.subheadline).multilineTextAlignment(.center)
                                Button("重试") { restartCamera() }.buttonStyle(.glass)
                            }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }.frame(maxWidth: proxy.size.width, maxHeight: proxy.size.height)
                }
            }.clipped()
            if page == nil { shutterBar } else { reviewBar }
        }
        .background(Color.black.ignoresSafeArea())
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .environment(\.colorScheme, .dark)
        .task(id: page == nil && scenePhase == .active) {
            if page == nil && scenePhase == .active { await startCamera() }
            else { stopCamera() }
        }
        .task(id: page) {
            guard let cg = page?.cgImage else { return }
            let result = (try? await ImageAnalysis.regions(cg)) ?? []
            guard !Task.isCancelled else { return }
            regions = result.filter { !$0.rect.isEmpty && !$0.rect.isNull }
        }
        .task(id: photo) {
            guard let photo else { return }
            stopCamera(); preparing = true
            defer { preparing = false }
            do {
                guard let data = try await photo.loadTransferable(type: Data.self) else {
                    if !Task.isCancelled { self.photo = nil; restartCamera() }
                    return
                }
                guard !Task.isCancelled else { return }
                await review(data)
                if !Task.isCancelled, page == nil { self.photo = nil; restartCamera() }
            } catch {
                if !Task.isCancelled { self.photo = nil; restartCamera() }
            }
        }
        .onDisappear { stopCamera() }
    }

    private var header: some View {
        HStack {
            Button { stopCamera(); dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 17, weight: .medium)).frame(width: 42, height: 42)
            }.buttonStyle(.glass).buttonBorderShape(.circle).accessibilityLabel("关闭").accessibilityIdentifier("smartCamera.close")
            Spacer()
            Text(page == nil ? "相机" : "智能选区").font(.system(size: 17, weight: .semibold))
                .accessibilityIdentifier("smartCamera.title")
            Spacer()
            if page != nil {
                Button(action: retake) {
                    Image(systemName: "camera").font(.system(size: 19)).frame(width: 42, height: 42)
                }.buttonStyle(.glass).buttonBorderShape(.circle).accessibilityLabel("重拍").accessibilityIdentifier("smartCamera.retake")
                    .disabled(preparing)
            } else {
                Button { flash.toggle(); AppFeedback.light() } label: {
                    Image(systemName: flash ? "bolt.fill" : "bolt.slash").font(.system(size: 18)).frame(width: 42, height: 42)
                }.buttonStyle(.glass).buttonBorderShape(.circle).tint(flash ? .yellow : .white)
                    .disabled(!hasFlash || capturing).accessibilityLabel(flash ? "关闭闪光灯" : "开启闪光灯")
            }
        }.padding(.horizontal, 20).padding(.vertical, 8)
    }

    private var shutterBar: some View {
        HStack {
            PhotosPicker(selection: $photo, matching: .images) {
                Image(systemName: "photo.on.rectangle").font(.system(size: 21)).frame(width: 46, height: 46)
            }.buttonStyle(.glass).buttonBorderShape(.circle).accessibilityLabel("相册").disabled(capturing || preparing)
            Spacer()
            Button(action: takePhoto) {
                ZStack {
                    Circle().strokeBorder(.white, lineWidth: 2.5).frame(width: 72, height: 72)
                    Circle().fill(.white).frame(width: 60, height: 60)
                    if capturing || preparing { ProgressView().tint(.black) }
                }
            }.buttonStyle(.plain).disabled(!ready || capturing || preparing)
                .accessibilityLabel("拍照").accessibilityIdentifier("smartCamera.shutter")
            Spacer()
            Button {
                front.toggle(); flash = false; restartCamera(); AppFeedback.light()
            } label: {
                Image(systemName: "arrow.trianglehead.clockwise.rotate.90").font(.system(size: 22)).frame(width: 46, height: 46)
            }.buttonStyle(.glass).buttonBorderShape(.circle)
                .disabled(capturing || preparing || !ready).accessibilityLabel("切换相机")
        }.padding(.horizontal, 34).padding(.top, 20).padding(.bottom, 22)
    }

    private var reviewBar: some View {
        VStack(spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: selection == nil ? "viewfinder" : "checkmark.viewfinder").font(.system(size: 14))
                Text(selection == nil ? "拖动框选，也可直接发送原图" : "已框选").font(.footnote)
                Spacer()
                if selection != nil {
                    Button("使用原图") { selection = nil; AppFeedback.light() }
                        .font(.footnote.weight(.medium)).buttonStyle(.plain)
                        .padding(.horizontal, 12).frame(minHeight: 36)
                        .glassEffect(.regular.interactive(), in: .capsule)
                        .accessibilityIdentifier("smartCamera.original")
                }
            }.foregroundStyle(.white.opacity(0.75)).frame(minHeight: 36)
            HStack(spacing: 10) {
                TextField("询问这张图片…", text: $question, axis: .vertical)
                    .font(.system(size: 16)).lineLimit(1...3).focused($questionFocused)
                    .accessibilityIdentifier("smartCamera.question")
                    .padding(.leading, 15).padding(.vertical, 12)
                Button(action: submit) {
                    ZStack {
                        Circle().fill(Color.accentColor).frame(width: 40, height: 40)
                        if preparing { ProgressView().tint(.white) }
                        else { Image(systemName: "arrow.up").font(.system(size: 18, weight: .semibold)).foregroundStyle(.white) }
                    }
                }.buttonStyle(.plain).disabled(preparing || question.count > 3000)
                    .accessibilityLabel(selection == nil ? "发送原图" : "发送选区")
                    .accessibilityIdentifier("smartCamera.send")
                    .padding(.trailing, 6)
            }
            .frame(minHeight: 52)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26))
            if let problem { Text(problem).font(.caption).foregroundStyle(.orange) }
        }.padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 12)
    }

    private func startCamera() async {
        guard page == nil, photo == nil, scenePhase == .active else { return }
        let token = UUID(); cameraGeneration = token

        ready = false; problem = nil
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        let allowed = status == .authorized ? true : (status == .notDetermined ? await AVCaptureDevice.requestAccess(for: .video) : false)
        guard !Task.isCancelled, token == cameraGeneration, page == nil else { return }
        guard allowed else { problem = "请在系统设置中允许相机访问"; return }
        camera.start(position: front ? .front : .back) { success, flashAvailable, error in
            guard cameraGeneration == token, page == nil else { return }
            ready = success; hasFlash = flashAvailable; problem = error
        }
    }
    private func stopCamera() {
        cameraGeneration = UUID(); ready = false; capturing = false
        camera.stop()
    }
    private func restartCamera() { Task { await startCamera() } }
    private func takePhoto() {
        guard ready, !capturing else { return }
        AppFeedback.medium()

        capturing = true
        let token = cameraGeneration
        camera.takePhoto(flash: flash) { data, error in
            guard token == cameraGeneration, page == nil else { return }
            capturing = false
            guard let data else { problem = error; return }
            preparing = true
            Task { await review(data); preparing = false }
        }
    }
    private func review(_ data: Data) async {
        let token = cameraGeneration
        let cg = await Task.detached(priority: .userInitiated) { ImageAnalysis.cgImage(data, maxPixel: 3000) }.value
        guard !Task.isCancelled, token == cameraGeneration else { return }
        guard let cg else { problem = "无法读取图片"; return }
        stopCamera(); regions = []; selection = nil; problem = nil
        page = UIImage(cgImage: cg)
    }
    private func retake() {
        questionFocused = false
        photo = nil; regions = []; selection = nil; problem = nil
        page = nil
    }
    private func submit() {
        guard !preparing, let cg = page?.cgImage else { return }
        preparing = true; problem = nil; questionFocused = false
        let crop = selection, text = question, token = cameraGeneration
        Task {
            let bytes = await Task.detached(priority: .userInitiated) {
                if let crop {
                    return ImageAnalysis.crop(cg, normalized: crop).flatMap { ImageAnalysis.jpeg($0) }
                }
                return ImageAnalysis.jpeg(cg)
            }.value
            defer { preparing = false }
            guard !Task.isCancelled, token == cameraGeneration, page != nil else { return }
            do {
                guard let bytes else { problem = "选区太小，请重新框选"; return }
                let attachment = try await PhotoPreparation.prepare(bytes)
                guard !Task.isCancelled, token == cameraGeneration, page != nil else { return }
                submitted(attachment, text); dismiss()
            } catch { problem = error.localizedDescription }
        }
    }
}

/// Single latest-frame buffer, never a video recording. The voice turn pulls
/// the freshest camera frame only when the user commits a question.
final class LiveCameraBuffer: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    struct SemanticCandidate: Sendable {
        let generation: UUID
        let data: Data
        let time: TimeInterval
        let signature: [UInt8]
        let question: String?
    }
    private struct Sample {
        var data: Data
        var time: TimeInterval
        var signature: [UInt8]
        var observation: String? = nil
        var observationReadyAt: TimeInterval? = nil
        var question: String? = nil
    }
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "italk.live.camera")
    private let analysisQueue = DispatchQueue(label: "italk.live.camera.vision", qos: .userInitiated)
    private let context = CIContext()
    private var frame: Sample?
    private var analyzed: Sample?
    private var semanticHistory: [Sample] = []
    private var stableSignature: [UInt8] = []
    private var stableSince: TimeInterval = -.infinity
    private var lastSemanticAttempt: TimeInterval = -.infinity
    private var semanticInFlight: SemanticCandidate?
    private var lastSample: TimeInterval = -.infinity
    private var lastAnalysisStarted: TimeInterval = -.infinity
    private var active = false
    private var requested = false
    private var generation = UUID()
    private var analyzeFrames = false
    private var transmittingVideo = false
    private var guideViewport = CGSize.zero
    func updateGuideViewport(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        lock.withLock {
            if guideViewport != size {
                guideViewport = size
                frame = nil; analyzed = nil; lastSample = -.infinity
            }
        }
    }
    private var analysisInFlight = false
    private var failure: String?
    let session = AVCaptureSession()

    func start(analyze: Bool = false, position: AVCaptureDevice.Position = .back, streaming: Bool = false) {
        let token = lock.withLock {
            generation = UUID()
            requested = true; active = false; analyzeFrames = analyze; failure = nil
            transmittingVideo = streaming
            frame = nil; analyzed = nil; lastSample = -.infinity; lastAnalysisStarted = -.infinity
            semanticHistory.removeAll(); stableSignature = []; stableSince = -.infinity; lastSemanticAttempt = -.infinity; semanticInFlight = nil
            return generation
        }
        queue.async { [self] in
            guard lock.withLock({ requested && generation == token }) else { return }
            guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
                lock.withLock { if generation == token { failure = "相机未授权" } }; return
            }
            if session.inputs.isEmpty || session.outputs.isEmpty || (session.inputs.first as? AVCaptureDeviceInput)?.device.position != position {
                // Stop delivery while replacing the input so queued old-camera
                // frames cannot be published into the new generation.
                if session.isRunning { session.stopRunning() }
                session.beginConfiguration()
                if session.canSetSessionPreset(.hd1920x1080) { session.sessionPreset = .hd1920x1080 }
                else if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
                defer { session.commitConfiguration() }
                guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
                      let input = try? AVCaptureDeviceInput(device: device) else {
                    lock.withLock { if generation == token { failure = "相机不可用" } }; return
                }
                let oldInputs = session.inputs
                oldInputs.forEach { session.removeInput($0) }
                guard session.canAddInput(input) else {
                    oldInputs.forEach { if session.canAddInput($0) { session.addInput($0) } }
                    lock.withLock { if generation == token { failure = "无法切换相机" } }; return
                }
                session.addInput(input)
                // Use a new output for the new lens. Late delegate callbacks
                // from the removed output can then be rejected by identity.
                for previous in session.outputs {
                    (previous as? AVCaptureVideoDataOutput)?.setSampleBufferDelegate(nil, queue: nil)
                    session.removeOutput(previous)
                }
                let output = AVCaptureVideoDataOutput()
                output.alwaysDiscardsLateVideoFrames = true
                output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                guard session.canAddOutput(output) else {
                    lock.withLock { if generation == token { failure = "相机输出不可用" } }; return
                }
                session.addOutput(output)
                output.setSampleBufferDelegate(self, queue: queue)
                if let connection = output.connection(with: .video), connection.isVideoRotationAngleSupported(90) {
                    connection.videoRotationAngle = 90
                }
                if let connection = output.connection(with: .video), connection.isVideoMirroringSupported {
                    connection.automaticallyAdjustsVideoMirroring = false
                    connection.isVideoMirrored = false
                }
            }
            guard lock.withLock({ () -> Bool in
                guard requested, generation == token else { return false }
                active = true; return true
            }) else { return }
            if !session.isRunning { session.startRunning() }
            if !session.isRunning { lock.withLock { if generation == token { active = false; failure = "相机启动失败" } } }
        }
    }
    func stop() {
        lock.withLock {
            generation = UUID(); requested = false; active = false
            frame = nil; analyzed = nil; failure = nil; lastSample = -.infinity; lastAnalysisStarted = -.infinity
            semanticHistory.removeAll(); stableSignature = []; stableSince = -.infinity; lastSemanticAttempt = -.infinity; semanticInFlight = nil
        }
        queue.async { [self] in
            if session.isRunning { session.stopRunning() }
        }
    }
    func latest() -> Data? {
        lock.withLock {
            guard active, let frame, ProcessInfo.processInfo.systemUptime - frame.time < 2 else { return nil }
            return frame.data
        }
    }


    var errorMessage: String? { lock.withLock { failure } }
    private func matches(_ sample: Sample, signature: [UInt8], captured: TimeInterval, now: TimeInterval, question: String?) -> Bool {
        // IT-1222: only a stable, earlier observation of this committed frame
        // may supply context. Never answer from a subsequent camera frame.
        guard LiveVisualReusePolicy.canUseSemantic(capturedAt: sample.time, latestAt: captured, now: now,
            signature: sample.signature, latestSignature: signature) else { return false }
        if let question, let answered = sample.question,
           LiveVisualReusePolicy.questionKey(question) == LiveVisualReusePolicy.questionKey(answered) {
            return true
        }
        return sample.question == nil && (question.map({ !LiveVisualReusePolicy.needsFreshDetail($0) }) ?? true)
    }
    private func matchingSample(signature: [UInt8], captured: TimeInterval, now: TimeInterval, question: String?) -> Sample? {
        let candidates = semanticHistory.reversed().filter { matches($0, signature: signature, captured: captured, now: now, question: question) }
        return candidates.first { $0.question != nil } ?? candidates.first
    }
    func semanticCandidate(question: String? = nil) -> SemanticCandidate? {
        lock.withLock {
            let now = ProcessInfo.processInfo.systemUptime
            guard active, let frame, now - frame.time <= 1.1,
                  semanticInFlight == nil, now - lastSemanticAttempt >= 0.3 else { return nil }
            // A complete partial question takes priority over the generic caption.
            if let question {
                let key = LiveVisualReusePolicy.questionKey(question)
                guard !semanticHistory.contains(where: { $0.question.map(LiveVisualReusePolicy.questionKey) == key &&
                    matches($0, signature: frame.signature, captured: frame.time, now: now, question: question) }) else { return nil }
            } else {
                guard now - stableSince >= 0.2,
                      matchingSample(signature: frame.signature, captured: frame.time, now: now, question: nil) == nil else { return nil }
            }
            let candidate = SemanticCandidate(generation: generation, data: frame.data, time: frame.time, signature: frame.signature, question: question)
            semanticInFlight = candidate
            return candidate
        }
    }
    func finishSemantic(_ candidate: SemanticCandidate) {
        lock.withLock {
            if semanticInFlight?.generation == candidate.generation, semanticInFlight?.time == candidate.time {
                semanticInFlight = nil; lastSemanticAttempt = ProcessInfo.processInfo.systemUptime
            }
        }
    }
    func publishSemantic(_ candidate: SemanticCandidate, text: String) -> String {
        lock.withLock {
            let now = ProcessInfo.processInfo.systemUptime
            guard active, generation == candidate.generation, let frame else { return "generation_changed" }
            guard now - candidate.time <= 10 else { return "expired" }
            let sample = Sample(data: candidate.data, time: candidate.time, signature: candidate.signature,
                                observation: String(text.prefix(400)), observationReadyAt: now, question: candidate.question)
            semanticHistory.removeAll { now - $0.time > 10 }
            semanticHistory.append(sample)
            if semanticHistory.count > 4 { semanticHistory.removeFirst(semanticHistory.count - 4) }
            // Keep a bounded, short-lived result even if the live frame has moved:
            // a committed frame or returning scene can still match it safely.
            return matches(sample, signature: frame.signature, captured: frame.time, now: now, question: candidate.question) ? "current_match" : "history_only"
        }
    }
    func resolveSemantic(_ committed: LiveVisualFrame, question: String) async -> LiveVisualFrame {
        let detail = LiveVisualReusePolicy.needsFreshDetail(question)
        let deadline = ProcessInfo.processInfo.systemUptime + (detail ? 1.6 : 0.35)
        while !Task.isCancelled {
            let result: (LiveVisualFrame?, Bool) = lock.withLock {
                guard active, generation == committed.cameraGeneration, let captured = committed.capturedAt else { return (nil, false) }
                let now = ProcessInfo.processInfo.systemUptime
                if let semantic = matchingSample(signature: committed.sceneSignature, captured: captured, now: now, question: question),
                   let observation = semantic.observation {
                    let prefix = semantic.question == nil ? "近期相近场景的识别（只用于普通场景问题，不能确认变化或细节）：\n" : "针对本轮问题的本地视觉识别结果：\n"
                    return (LiveVisualFrame(image: committed.image, observation: prefix + observation, observationReadyAt: semantic.observationReadyAt, semanticCached: true, cameraGeneration: generation, sceneSignature: committed.sceneSignature, capturedAt: captured, answeredQuestion: semantic.question), false)
                }
                let pending = semanticInFlight.map {
                    let candidate = Sample(data: $0.data, time: $0.time, signature: $0.signature, question: $0.question)
                    // A fresh generic caption is unlikely to complete within
                    // the 650ms resolver window. Don't wait and then restart
                    // it: go straight to the question-specific inference.
                    let usefulToWait = $0.question != nil || now - $0.time >= 1.45
                    return usefulToWait && $0.generation == generation && matches(candidate, signature: committed.sceneSignature, captured: captured, now: now, question: question)
                } ?? false
                return (nil, pending)
            }
            if let result = result.0 { return result }
            if !result.1 || ProcessInfo.processInfo.systemUptime >= deadline { break }
            try? await Task.sleep(for: .milliseconds(40))
        }
        return committed
    }
    func latestVisualFrame() -> LiveVisualFrame? {
        lock.withLock {
            let now = ProcessInfo.processInfo.systemUptime
            guard active, let frame, now - frame.time < 2 else { return nil }
            if let semantic = matchingSample(signature: frame.signature, captured: frame.time, now: now, question: nil),
               let text = semantic.observation {
                var observation = "近期相近场景的识别（只用于普通场景问题，不能确认变化或细节）：\n" + text
                if let analyzed, let hints = analyzed.observation,
                   LiveVisualReusePolicy.canReuse(cachedAt: analyzed.time, latestAt: frame.time, now: now,
                    cachedSignature: analyzed.signature, latestSignature: frame.signature) { observation += "\n" + hints }
                return LiveVisualFrame(image: ImageAttachment(data: frame.data), observation: observation,
                                       observationReadyAt: semantic.observationReadyAt, semanticCached: true, cameraGeneration: generation, sceneSignature: frame.signature, capturedAt: frame.time)
            }
            if let analyzed, LiveVisualReusePolicy.canReuse(cachedAt: analyzed.time, latestAt: frame.time, now: now,
                cachedSignature: analyzed.signature, latestSignature: frame.signature) {
                return LiveVisualFrame(image: ImageAttachment(data: frame.data), observation: "近期同一场景的快速识别（可能遗漏最新细节）：\n" + (analyzed.observation ?? ""),
                                       observationReadyAt: analyzed.observationReadyAt, cameraGeneration: generation, sceneSignature: frame.signature, capturedAt: frame.time)
            }
            return LiveVisualFrame(image: ImageAttachment(data: frame.data), observation: nil, cameraGeneration: generation, sceneSignature: frame.signature, capturedAt: frame.time)
        }
    }
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard session.outputs.contains(where: { $0 === output }) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard let token = lock.withLock({ () -> UUID? in
            let stable = now - stableSince > 2 && !stableSignature.isEmpty
            let interval = transmittingVideo ? (ProcessInfo.processInfo.isLowPowerModeEnabled ? 0.5 : 0.2)
                : (ProcessInfo.processInfo.isLowPowerModeEnabled ? 0.85 : (stable ? 0.65 : 0.5))
            guard active, now - lastSample >= interval else { return nil }
            lastSample = now; return generation
        }),
              let pixel = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let sensor = CIImage(cvPixelBuffer: pixel)
        let viewport = lock.withLock { guideViewport }
        let crop = CameraViewport.visibleRect(image: sensor.extent, viewport: viewport)
        let ci = sensor.cropped(to: crop).transformed(by: .init(translationX: -crop.minX, y: -crop.minY))
        // IT-1224-CALL-CONTEXT (ContextManager.swift). Keep the signature and the accepted JPEG on the same sample.
        var signature: [UInt8]?
        guard let bytes = LiveFrameEncoding.encode({ edge, compression in
            let scale = min(1, CGFloat(edge) / max(ci.extent.width, ci.extent.height))
            let scaled = ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            guard let image = context.createCGImage(scaled, from: scaled.extent.integral) else { return nil }
            guard let jpeg = ImageAnalysis.jpeg(image, quality: compression) else { return nil }
            if jpeg.count <= LiveFrameEncoding.byteLimit { signature = Self.signature(image) }
            return jpeg
        }), let signature else { return }
        let sample = Sample(data: bytes, time: now, signature: signature)
        let shouldAnalyze = lock.withLock {
            guard active, generation == token, guideViewport == viewport else { return false }
            frame = sample
            if !LiveVisualReusePolicy.sameStableScene(stableSignature, sample.signature) {
                stableSignature = sample.signature; stableSince = now; analyzed = nil
            }
            let thermal = ProcessInfo.processInfo.thermalState
            let stable = now - stableSince >= 2
            let analysisInterval = ProcessInfo.processInfo.isLowPowerModeEnabled ? 1.5 : (stable ? 1.0 : 0.5)
            guard analyzeFrames, !analysisInFlight, thermal != .critical, thermal != .serious,
                  now - lastAnalysisStarted >= analysisInterval else { return false }
            analysisInFlight = true; lastAnalysisStarted = now; return true
        }
        if shouldAnalyze {
            analysisQueue.async { [self] in
                let observation = ImageAnalysis.cgImage(bytes, maxPixel: 960).flatMap { ImageAnalysis.liveObservation($0) }
                lock.withLock {
                    analysisInFlight = false
                    guard active, generation == token, let current = frame,
                          LiveVisualReusePolicy.sameStableScene(sample.signature, current.signature),
                          current.time - sample.time <= 1.0 else { return }
                    if let observation {
                        var result = sample; result.observation = observation
                        result.observationReadyAt = ProcessInfo.processInfo.systemUptime; analyzed = result
                    }
                }
            }
        }
    }
    private static func signature(_ image: CGImage) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: 16 * 16 * 4)
        let valid = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: 16, height: 16, bitsPerComponent: 8,
                                      bytesPerRow: 16 * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.interpolationQuality = .low
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: 16, height: 16))
            return true
        }
        return valid ? pixels.enumerated().compactMap { $0.offset % 4 == 3 ? nil : $0.element } : []
    }
}

struct LiveCameraPreview: UIViewRepresentable {
    let buffer: LiveCameraBuffer
    var matchGuideViewport = false
    final class Surface: UIView {
        weak var guideBuffer: LiveCameraBuffer?
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        override func layoutSubviews() {
            super.layoutSubviews()
            guideBuffer?.updateGuideViewport(bounds.size)
            if let connection = preview.connection, connection.isVideoRotationAngleSupported(90),
               connection.videoRotationAngle != 90 { connection.videoRotationAngle = 90 }
        }
    }
    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.guideBuffer = matchGuideViewport ? buffer : nil
        view.preview.session = buffer.session
        view.preview.videoGravity = .resizeAspectFill
        return view
    }
    func updateUIView(_ uiView: Surface, context: Context) {
        uiView.setNeedsLayout()
    }
}

/// Native Omni session; audio is streamed in both directions without STT → chat → TTS.
/// It is deliberately a separate, explicitly consented cloud mode. No device actions
/// are advertised to this provider and no microphone/camera data is stored by iTalk.
@MainActor @Observable final class NativeOmniLiveSession {
    var status = "未连接"
    // IT-1225-PULSE (RareAIComponents.swift). Timed to the native transport events.
    private(set) var processing = false
    var transcript = ""
    var running = false
    var ready = false
    var cameraOn = false
    let camera = LiveCameraBuffer()
    @ObservationIgnored private var transport: URLSession?
    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    @ObservationIgnored private var receiveTask: Task<Void, Never>?
    @ObservationIgnored private var sendTask: Task<Void, Never>?
    @ObservationIgnored private var deadlineTask: Task<Void, Never>?
    @ObservationIgnored private var mic: MicCapture?
    // IT-1225-CONTINUITY (AssistantCore/CallStream.swift). Receive and render have independent clocks.
    @ObservationIgnored private var speaker: LiveSpeaker?
    @ObservationIgnored private var drainTask: Task<Void, Never>?
    @ObservationIgnored private var videoTask: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var responseID: String?
    @ObservationIgnored private var ignoredResponseIDs = Set<String>()
    @ObservationIgnored private var acceptingAudio = false
    // IT-1225-MIC (AssistantView.swift). Use the native sheet's status line
    // above the controls during analysis, leaving the preview unobstructed.
    private var responding = false
    var showCameraProgress: Bool { cameraOn && running && processing && !responding }
    @ObservationIgnored private var audioContinuation: AsyncStream<Data>.Continuation?
    @ObservationIgnored private var allowed: ((Bool) -> Bool)?
    @ObservationIgnored private var voiceID = ""

    func start(models: LocalModelCenter, video: Bool) async {
        guard !running else { return }
        let id = UUID(); generation = id
        running = true; ready = false; status = "正在连接"; transcript = ""
        do {
            guard let choice = CallCatalog.resolve(CallCatalog.currentLive, in:CallCatalog.live),
                  choice.model.id == OmniLiveProtocol.model, choice.model.issue(models) == nil else {
                throw AppFailure.message("请先在模型中心配置实时模型、音色和业务空间。")
            }
            let revision = models.audioRevision
            voiceID = choice.voice.id
            allowed = { [weak models] camera in
                let p = AgentPlatform.shared.settings
                return models?.audioRevision == revision && models?.speechConsent?(false) == true &&
                    CallCatalog.currentLive == choice.key && p.isOn(.audio) && p.isOn(.cloudPersonalData) &&
                    (!camera || (p.isOn(.camera) && p.isOn(.vision) && p.isOn(.cloudHealthData)))
            }
            guard allowed?(video) == true else { throw AppFailure.message("请检查音频、云端语音及所选通话的数据共享权限。") }
            if video {
                guard await AVCaptureDevice.requestAccess(for: .video) else { throw AppFailure.message("相机未授权") }
                guard generation == id, running, !Task.isCancelled, allowed?(true) == true else {
                    throw AppFailure.message("视频权限已变更。")
                }
            }
            guard await AVAudioApplication.requestRecordPermission() else { throw AppFailure.message("麦克风未授权") }
            guard generation == id, running, !Task.isCancelled else { return }
            guard allowed?(false) == true else { throw AppFailure.message("语音权限已变更。") }
            let credential = try await models.realtimeCredential()
            guard generation == id, running, !Task.isCancelled else { return }
            guard allowed?(false) == true else { throw AppFailure.message("语音权限已变更。") }
            guard let url = URL(string: "wss://\(credential.host)/api-ws/v1/realtime?model=\(OmniLiveProtocol.model)") else { throw AppFailure.message("实时服务地址无效") }
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 20
            let session = URLSession(configuration: config, delegate: AudioNoRedirect(), delegateQueue:nil)
            var request = URLRequest(url: url)
            request.setValue("Bearer \(credential.token)", forHTTPHeaderField: "Authorization")
            let ws = session.webSocketTask(with: request)
            transport = session; socket = ws; ws.resume()
            deadlineTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(20))
                guard !Task.isCancelled, let self, self.generation == id else { return }
                if !self.ready { self.stop(message: "实时服务握手超时") }
            }
            receiveTask = Task { [weak self] in
                guard let self else { return }
                do {
                    while !Task.isCancelled, self.generation == id {
                        let message = try await ws.receive()
                        let bytes: Data
                        switch message {
                        case .data(let data): bytes = data
                        case .string(let text): bytes = Data(text.utf8)
                        @unknown default: continue
                        }
                        guard let event = OmniLiveProtocol.parse(bytes) else { continue }
                        try await self.receive(event, id: id, video: video)
                    }
                } catch {
                    if self.generation == id { self.stop(message: "实时连接已断开，请检查网络、服务权限和额度。") }
                }
            }
        } catch {
            if generation == id { stop(message: error.localizedDescription) }
        }
    }

    private func receive(_ event: OmniLiveProtocol.Event, id: UUID, video: Bool) async throws {
        guard generation == id, running else { return }
        switch event.type {
        case "session.created":
            try await socket?.send(.string(OmniLiveProtocol.configuration(voice:voiceID)))
        case "session.updated":
            guard !ready else { return }
            try await startAudio(id: id)
            guard generation == id, running else { return }
            ready = true; status = "实时通话中"
            if video {
                await toggleCamera()
                guard generation == id, running else { return }
                guard cameraOn else { throw AppFailure.message("无法打开实时视频，请检查相机和云端数据权限。") }
            }
            deadlineTask?.cancel()
            deadlineTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(300))
                guard !Task.isCancelled, let self, self.generation == id else { return }
                self.stop(message: "本次实时会话已到临时授权时限。")
            }
        case "input_audio_buffer.speech_started":
            stopPlayback()
            if let responseID { ignoredResponseIDs.insert(responseID) }
            acceptingAudio = false
            if responding { try? await socket?.send(.string(OmniLiveProtocol.cancel())) }
            processing = false; responding = false; status = "正在听你说话"
        case "input_audio_buffer.speech_stopped":
            processing = true; status = "正在理解"
        case "response.created":
            drainTask?.cancel()
            responseID = event.response?.id ?? event.response_id
            processing = true; responding = true; acceptingAudio = true; status = "正在回答"
        case "response.audio_transcript.delta", "response.text.delta":
            guard acceptingAudio, event.response_id.map({ !ignoredResponseIDs.contains($0) }) ?? true else { return }
            if let delta = event.delta { transcript = String((transcript + delta).suffix(3000)) }
        case "response.audio.delta":
            guard acceptingAudio, event.response_id.map({ !ignoredResponseIDs.contains($0) }) ?? true, let data = event.pcm else { return }
            try play(data)
        case "response.done":
            if let ended = event.response?.id, let current = responseID, ended != current { return }
            processing = false; responding = false; acceptingAudio = false
            speaker?.queue.finishBurst()
            drainTask?.cancel()
            drainTask = Task { [weak self] in
                while let self, self.generation == id, !self.responding, !Task.isCancelled {
                    if (self.speaker?.queue.queued ?? 0) == 0 { self.status = "实时通话中"; return }
                    do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
                }
            }
        case "error":
            // An automatic VAD interruption can race a cancel. Only ignore that precise condition.
            if event.error?.code == "response_not_found" { return }
            stop(message: "实时模型返回错误：\(event.error?.code ?? "unknown")")
        default: break
        }
    }

    private func startAudio(id: UUID) async throws {
        let capture = MicCapture(activity: { _, _, _ in }, firstBuffer: { _ in })
        mic = capture
        let stream = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingOldest(40))
        audioContinuation = stream.continuation
        capture.attach { buffer in
            guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
            var pcm = Data(capacity: Int(buffer.frameLength) * 2)
            for i in 0..<Int(buffer.frameLength) {
                let x = samples[i]
                let clipped = x.isFinite ? max(-1, min(1, x)) : 0
                var sample = Int16(clamping: Int(clipped * 32767)).littleEndian
                withUnsafeBytes(of: &sample) { pcm.append(contentsOf: $0) }
            }
            if case .dropped = stream.continuation.yield(pcm) { stream.continuation.finish() }
        }
        let result = try await capture.start(duplex: true)
        guard generation == id, running else { capture.stop(); return }
        let output = try LiveSpeaker(seconds: 30)
        try output.start()
        speaker = output
        // Require effective echo cancellation or a non-speaker route before full duplex.
        let privateRoute = AVAudioSession.sharedInstance().currentRoute.outputs.contains {
            [.headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE].contains($0.portType)
        }
        guard result.echoCancelled || privateRoute else {
            throw AppFailure.message("当前音频路线无法提供回声消除，请连接耳机后使用实时通话。")
        }
        sendTask = Task { [weak self] in
            guard let self, let ws = self.socket else { return }
            do {
                for await chunk in stream.stream {
                    guard !Task.isCancelled, self.generation == id else { return }
                    guard self.allowed?(false) == true else { self.stop(message:"语音授权已变更。"); return }
                    try await ws.send(.string(OmniLiveProtocol.audio(chunk)))
                }
                if self.generation == id { self.stop(message: "网络无法持续发送实时音频，会话已停止。") }
            } catch {
                if self.generation == id { self.stop(message: "实时音频发送失败。") }
            }
        }
    }
    private func play(_ data: Data) throws {
        guard let speaker, !data.isEmpty, data.count.isMultiple(of: 2) else { return }
        guard speaker.queue.push(data) != nil else { throw AppFailure.message("实时音频积压过多") }
    }

    private nonisolated static func videoEvent(_ image: Data) async -> String? {
        guard let resized = ImageAnalysis.cgImage(image, maxPixel: 720),
              let data = UIImage(cgImage: resized).jpegData(compressionQuality: 0.60) else { return nil }
        return OmniLiveProtocol.image(data)
    }

    func toggleCamera() async {
        if cameraOn { videoTask?.cancel(); cameraOn = false; camera.stop(); return }
        let id = generation
        guard allowed?(true) == true else { status = "请检查相机、图像识别与云端数据权限。"; return }
        guard ready, await AVCaptureDevice.requestAccess(for: .video), ready, running, generation == id,
              allowed?(true) == true, !cameraOn else { return }
        cameraOn = true; camera.start()
        videoTask = Task { [weak self] in
            do {
                while let self, self.generation == id, self.cameraOn, !Task.isCancelled {
                    if let frame = self.camera.latest(), let event = await Self.videoEvent(frame),
                       self.generation == id, self.cameraOn, !Task.isCancelled {
                        guard self.allowed?(true) == true else { self.stop(message:"视频授权已变更。"); return }
                        try await self.socket?.send(.string(event))
                    }
                    try await Task.sleep(for: .seconds(1))
                }
            } catch {
                if !Task.isCancelled, self?.generation == id { self?.stop(message: "实时视频发送失败。") }
            }
        }
    }
    private func stopPlayback() {
        drainTask?.cancel(); drainTask = nil; speaker?.queue.discard()
    }
    func stop(message: String = "实时通话已结束") {
        generation = UUID(); ready = false; running = false; processing = false; acceptingAudio = false; responding = false
        deadlineTask?.cancel(); deadlineTask = nil; receiveTask?.cancel(); receiveTask = nil; sendTask?.cancel(); sendTask = nil
        audioContinuation?.finish(); audioContinuation = nil
        videoTask?.cancel(); videoTask = nil
        stopPlayback(); speaker?.stop(); speaker = nil; mic?.stop(deactivate: true); mic = nil
        socket?.cancel(with: .normalClosure, reason: nil); socket = nil; transport?.invalidateAndCancel(); transport = nil
        cameraOn = false; camera.stop(); allowed = nil; responseID = nil; ignoredResponseIDs = []; status = message
    }
}

struct NativeOmniLiveSheet: View {
    var videoEntry = false
    @Environment(LocalModelCenter.self) private var models
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(CallCatalog.liveKey) private var liveRoute = CallCatalog.defaultLive
    @State private var liveBusy = false
    @State private var session = NativeOmniLiveSession()
    @State private var consent = false

    private var callStatus: some View {
        ActivityText(text: session.status, active: session.running && (!session.ready || session.processing))
            .font(.title3.weight(.semibold))
            .multilineTextAlignment(.center)
            .accessibilityIdentifier(session.showCameraProgress ? "assistant.video.state" : "omni.state")
    }
    private var nativeCall: some View {
        VStack(spacing: 22) {
            if session.cameraOn {
                LiveCameraPreview(buffer: session.camera).frame(height: 320).clipShape(.rect(cornerRadius: 24))
            } else {
                Image(systemName: "waveform.circle").font(.system(size: 90, weight: .ultraLight))
                    .foregroundStyle(.tint)
            }
            if !session.cameraOn { callStatus }
            if !session.transcript.isEmpty { ScrollView { Text(session.transcript).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 200) }
            if session.cameraOn { callStatus }
            if session.running {
                HStack {
                    Button { Task { await session.toggleCamera() } } label: {
                        Label(session.cameraOn ? "关闭视频" : "开启视频", systemImage: session.cameraOn ? "video.fill" : "video")
                    }.buttonStyle(.glass).disabled(!session.ready)
                    Button("结束通话", role: .destructive) { session.stop() }.buttonStyle(.glassProminent)
                }
            } else {
                Text("实时音视频由阿里云百炼处理，使用你的个人账户计费。仅在当前页面主动开启麦克风及视频；不会执行设备工具。每次会话临时授权 5 分钟。")
                    .font(.footnote).foregroundStyle(.secondary)
                Button(videoEntry ? "开始实时视频" : "开始实时语音") { consent = true }.buttonStyle(.glassProminent)
            }
            Spacer()
        }.padding(24)
    }
    var body: some View {
        NavigationStack {
            VStack(spacing:0) {
                if !session.running && !liveBusy {
                    CallAudioMenus(selection:$liveRoute, live:true).padding(.horizontal,24)
                }
                nativeCall
            }.navigationTitle("云端实时音视频").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { session.stop(); dismiss() } } }
        }
        .alert("允许本次云端实时音视频？", isPresented: $consent) {
            Button("允许") { Task { await session.start(models: models, video: videoEntry) } }
            Button("取消", role: .cancel) {}
        } message: { Text(videoEntry ? "将向百炼实时发送麦克风音频和相机画面。关闭页面立即停止。" : "麦克风音频将持续传输给百炼；只有你主动开启视频后才传输相机画面。关闭页面立即停止。") }
        .onDisappear { session.stop() }
        .onChange(of: scenePhase) { _, phase in if phase == .background { session.stop() } }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in session.stop(message: "音频会话已被系统中断。") }
    }
}
