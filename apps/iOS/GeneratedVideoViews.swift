import AVFoundation
import AVKit
import SwiftUI
import UIKit

// MARK: - Markdown Fence Entrypoint (```italk-video)

struct GeneratedVideoFenceView: View {
    let source: String
    var closed: Bool = true
    @State private var store = GeneratedVideoStore.shared

    private struct FencePayload: Decodable {
        let id: String?
        let url: String?
        let path: String?
        let file: String?
        let title: String?
        let prompt: String?
        let model: String?
        let modelId: String?
        let aspectRatio: String?
        let resolution: String?
        let duration: Int?
        let width: Int?
        let height: Int?
    }

    var body: some View {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if let data = trimmed.data(using: .utf8),
           let payload = try? JSONDecoder().decode(FencePayload.self, from: data) {
            if let resolved = Self.resolveVideoURL(url: payload.url, path: payload.path ?? payload.file) {
                NativeVideoFileCardView(
                    url: resolved,
                    title: payload.title ?? payload.prompt,
                    aspectRatio: payload.aspectRatio.map(GeneratedImageRecord.parseAspectRatio),
                    durationHint: payload.duration
                )
            } else if let id = payload.id, !id.isEmpty {
                if let record = store.record(for: id) {
                    GeneratedVideoCardView(record: record)
                } else {
                    let fallback = GeneratedVideoRecord(
                        id: id,
                        prompt: payload.prompt ?? "",
                        modelId: payload.modelId ?? "",
                        modelName: payload.model ?? "",
                        aspectRatio: payload.aspectRatio ?? "16:9",
                        resolution: payload.resolution ?? "480p",
                        durationSeconds: payload.duration ?? 5,
                        width: payload.width ?? 854,
                        height: payload.height ?? 480,
                        createdAt: .distantPast,
                        fileExtension: "mp4"
                    )
                    GeneratedVideoCardView(record: fallback)
                }
            }
        } else if let direct = Self.resolveVideoURL(url: trimmed, path: nil) {
            NativeVideoFileCardView(url: direct, title: nil, aspectRatio: nil, durationHint: nil)
        } else if !closed {
            GeneratedVideoLoadingCard(
                aspectRatio: 16.0 / 9.0,
                statusText: "正在生成视频",
                startedAt: .now
            )
        }
    }

    static func resolveVideoURL(url rawURL: String?, path rawPath: String?) -> URL? {
        if let s = rawURL?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
            // Model-authored URLs must not initiate unvalidated AVPlayer redirects.
            // Generated videos in the local store retain their existing playback path.
            if let u = URL(string: s), u.isFileURL, FileManager.default.fileExists(atPath: u.path) { return u }
        }
        if let p = rawPath?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty {
            let expanded = (p as NSString).expandingTildeInPath
            if FileManager.default.fileExists(atPath: expanded) {
                return URL(fileURLWithPath: expanded)
            }
        }
        return nil
    }
}

/// Clean native MP4/MOV video card for any local or HTTPS video (e.g. Remotion-rendered MP4):
/// renders real first-frame thumbnail + Apple Liquid Glass play button and opens Apple's official `AVPlayerViewController`.
struct NativeVideoFileCardView: View {
    let url: URL
    var title: String? = nil
    var aspectRatio: CGFloat? = nil
    var durationHint: Int? = nil

    @Environment(\.colorScheme) private var colorScheme
    @State private var poster: UIImage?
    @State private var measuredAspect: CGFloat?
    @State private var measuredDuration: Int?
    @State private var loadError: String?
    @State private var saveState: SaveState = .idle
    @State private var playError: String?

    private enum SaveState: Equatable { case idle, saving, saved, failed(String) }

    private var effectiveAspect: CGFloat {
        let raw = measuredAspect ?? aspectRatio ?? (16.0 / 9.0)
        return min(1.85, max(0.56, raw))
    }

    private var effectiveDuration: Int? {
        measuredDuration ?? durationHint
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
            }

            Button {
                playError = NativeVideoPlayerPresenter.shared.present(url: url)
            } label: {
                ZStack {
                    if let poster {
                        Image(uiImage: poster)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Color(uiColor: .secondarySystemBackground)
                            .overlay {
                                Image(systemName: "film")
                                    .font(.title2)
                                    .foregroundStyle(.tertiary)
                            }
                    }

                    Color.black.opacity(0.16)
                    Image(systemName: "play.fill")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(.white)
                        .offset(x: 2)
                        .frame(width: 56, height: 56)
                        .glassEffect(.regular, in: .circle)
                }
                .overlay(alignment: .bottomTrailing) {
                    if let sec = effectiveDuration, sec > 0 {
                        Text(String(format: "%d:%02d", sec / 60, sec % 60))
                            .font(.caption2.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.55), in: Capsule())
                            .padding(10)
                    }
                }
                .aspectRatio(effectiveAspect, contentMode: .fit)
                .frame(maxWidth: 320)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08), lineWidth: 0.75)
                )
                .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("播放视频")
            .accessibilityIdentifier("video.native.card")

            HStack(spacing: 8) {
                Button {
                    playError = NativeVideoPlayerPresenter.shared.present(url: url)
                } label: {
                    Label("播放", systemImage: "play.fill")
                        .font(.footnote.weight(.medium))
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(MarkdownStyle.surface, in: Capsule())
                }
                .buttonStyle(.plain)

                if url.isFileURL {
                    Button { saveLocalVideo() } label: {
                        Label(saveState == .saved ? "已保存" : (saveState == .saving ? "保存中" : "保存"),
                              systemImage: saveState == .saved ? "checkmark" : "arrow.down.to.line")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(saveState == .saved ? Color.green : Color.primary)
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(MarkdownStyle.surface, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(saveState == .saving)
                }

                ShareLink(item: url) {
                    Label("分享", systemImage: "square.and.arrow.up")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(MarkdownStyle.surface, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            if let loadError {
                TurnNotice(symbol: "exclamationmark.circle.fill", text: loadError, tint: .orange)
            }
            if let playError {
                TurnNotice(symbol: "exclamationmark.circle.fill", text: playError, tint: .orange)
            }
            if case .failed(let why) = saveState {
                TurnNotice(symbol: "exclamationmark.circle.fill", text: why, tint: .orange)
            }
        }
        .task(id: url) {
            await loadMetadata()
        }
    }

    private func loadMetadata() async {
        loadError = nil
        let asset = AVURLAsset(url: url)
        do {
            let playable = try await asset.load(.isPlayable)
            if !playable {
                loadError = "视频不可播放（链接受限或格式不支持）。"
                return
            }
        } catch {
            loadError = "视频加载失败（\(error.localizedDescription)）。"
            return
        }
        if let duration = try? await asset.load(.duration), duration.isNumeric, duration.seconds.isFinite, duration.seconds > 0 {
            measuredDuration = max(1, Int(duration.seconds.rounded()))
        }
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let natural = try? await track.load(.naturalSize),
           let transform = try? await track.load(.preferredTransform) {
            let transformed = natural.applying(transform)
            let w = abs(transformed.width), h = abs(transformed.height)
            if w > 0, h > 0 { measuredAspect = w / h }
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 720, height: 720)
        if let cg = try? await generator.image(at: .zero).image {
            poster = UIImage(cgImage: cg)
        }
    }

    private func saveLocalVideo() {
        saveState = .saving
        Task {
            do {
                try await GeneratedVideoStore.shared.saveToPhotoLibrary(videoURL: url)
                AppFeedback.medium()
                withAnimation(.snappy(duration: 0.2)) { saveState = .saved }
                try? await Task.sleep(for: .seconds(2.2))
                if saveState == .saved { withAnimation { saveState = .idle } }
            } catch {
                saveState = .failed(error.localizedDescription)
            }
        }
    }
}

// MARK: - Active Video Job Card

struct ActiveVideoJobView: View {
    let job: ActiveVideoJob

    var body: some View {
        GeneratedVideoLoadingCard(
            aspectRatio: GeneratedImageRecord.parseAspectRatio(job.aspectRatio),
            statusText: job.statusText,
            startedAt: job.startedAt
        )
    }
}

struct GeneratedVideoLoadingCard: View {
    let aspectRatio: CGFloat
    let statusText: String
    let startedAt: Date

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let clamped = min(1.85, max(0.56, aspectRatio))
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            let elapsed = max(0, Int(timeline.date.timeIntervalSince(startedAt)))
            RareGridRevealView(
                image: nil,
                isFinal: false,
                aspectRatio: clamped,
                estimatedDuration: 42.0,
                caption: "\(statusText) · \(Self.formatElapsed(elapsed))",
                animateReveal: true
            )
        }
        .frame(maxWidth: 300)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08), lineWidth: 0.75)
        )
    }

    private static func formatElapsed(_ sec: Int) -> String {
        String(format: "%d:%02d", sec / 60, sec % 60)
    }
}

// MARK: - Completed Video Card (Rare GridReveal Poster + Native Full-Screen AVPlayer + Responsive Save / Share)

struct GeneratedVideoCardView: View {
    let record: GeneratedVideoRecord
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.imageCardRetry) private var retryHandler
    @State private var store = GeneratedVideoStore.shared
    @State private var saveState: SaveState = .idle
    @State private var playError: String?
    @State private var posterRevealed = false

    private enum SaveState: Equatable { case idle, saving, saved, failed(String) }

    private var shouldAnimateReveal: Bool {
        abs(Date.now.timeIntervalSince(record.createdAt)) < 15 && !store.hasRevealed(record.id) && !reduceMotion
    }

    var body: some View {
        let videoURL = store.videoURL(for: record.id)
        let poster = store.posterImage(for: record.id)
        let showControls = poster == nil || posterRevealed || !shouldAnimateReveal

        VStack(alignment: .leading, spacing: 10) {
            Button {
                if let videoURL { playVideo(videoURL) }
            } label: {
                ZStack {
                    if let poster {
                        RareGridRevealView(
                            image: poster,
                            isFinal: true,
                            aspectRatio: record.numericAspectRatio,
                            estimatedDuration: 1.3,
                            caption: nil,
                            animateReveal: shouldAnimateReveal,
                            onRevealComplete: {
                                store.markRevealed(record.id)
                                withAnimation(.easeOut(duration: 0.28)) { posterRevealed = true }
                            }
                        )
                    } else {
                        Color(uiColor: .secondarySystemBackground)
                    }

                    if videoURL != nil {
                        Color.black.opacity(showControls ? 0.14 : 0.0)
                        Image(systemName: "play.fill")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(.white)
                            .offset(x: 2)
                            .frame(width: 56, height: 56)
                            .glassEffect(.regular, in: .circle)
                            .opacity(showControls ? 1.0 : 0.0)
                            .scaleEffect(showControls ? 1.0 : 0.85)
                    } else {
                        VStack(spacing: 6) {
                            Image(systemName: "film")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                            Text("视频文件不存在")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if videoURL != nil && showControls {
                        Text(String(format: "%d:%02d", record.durationSeconds / 60, record.durationSeconds % 60))
                            .font(.caption2.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.55), in: Capsule())
                            .padding(10)
                            .transition(.opacity)
                    }
                }
                .aspectRatio(record.numericAspectRatio, contentMode: .fit)
                .frame(maxWidth: 300)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08), lineWidth: 0.75)
                )
                .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(videoURL == nil)
            .accessibilityLabel("播放视频")

            if let videoURL {
                responsiveActionBar(videoURL: videoURL)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let playError {
                    TurnNotice(symbol: "exclamationmark.circle.fill", text: playError, tint: .orange)
                }

                if case .failed(let why) = saveState {
                    TurnNotice(symbol: "exclamationmark.circle.fill", text: why, tint: .orange)
                }
            }
        }
    }

    @ViewBuilder
    private func responsiveActionBar(videoURL: URL) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                actionPill(title: "播放", systemImage: "play.fill", tint: .primary) {
                    playVideo(videoURL)
                }
                actionPill(
                    title: saveState == .saved ? "已保存" : (saveState == .saving ? "保存中" : "保存"),
                    systemImage: saveState == .saved ? "checkmark" : "arrow.down.to.line",
                    tint: saveState == .saved ? .green : .primary
                ) {
                    saveVideo(videoURL)
                }
                .disabled(saveState == .saving)

                ShareLink(item: videoURL) {
                    HStack(spacing: 5) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.caption.weight(.medium))
                        Text("分享")
                            .font(.footnote.weight(.medium))
                            .lineLimit(1)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(MarkdownStyle.surface, in: Capsule())
                }
                .buttonStyle(.plain)

                if let retryHandler {
                    Button(action: retryHandler) {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 32, height: 32)
                            .background(MarkdownStyle.surface, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("重新生成")
                }
            }

            HStack(spacing: 10) {
                iconCircle(systemImage: "play.fill", label: "播放", tint: .primary) {
                    playVideo(videoURL)
                }
                iconCircle(
                    systemImage: saveState == .saved ? "checkmark" : "arrow.down.to.line",
                    label: saveState == .saved ? "已保存" : "保存",
                    tint: saveState == .saved ? .green : .primary
                ) { saveVideo(videoURL) }
                .disabled(saveState == .saving)

                ShareLink(item: videoURL) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .frame(width: 36, height: 36)
                        .background(MarkdownStyle.surface, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("分享")

                if let retryHandler {
                    iconCircle(systemImage: "arrow.clockwise", label: "重新生成", tint: .secondary, action: retryHandler)
                }
            }
        }
    }

    private func actionPill(title: String, systemImage: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage).font(.caption.weight(.medium))
                Text(title).font(.footnote.weight(.medium)).lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(tint)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(MarkdownStyle.surface, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func iconCircle(systemImage: String, label: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(tint)
                .frame(width: 36, height: 36)
                .background(MarkdownStyle.surface, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func playVideo(_ url: URL) {
        playError = nil
        if let err = NativeVideoPlayerPresenter.shared.present(url: url) {
            playError = err
        }
    }

    private func saveVideo(_ url: URL) {
        playError = nil
        saveState = .saving
        Task {
            do {
                try await GeneratedVideoStore.shared.saveToPhotoLibrary(videoURL: url)
                AppFeedback.medium()
                withAnimation(.snappy(duration: 0.2)) { saveState = .saved }
                try? await Task.sleep(for: .seconds(2.2))
                if saveState == .saved { withAnimation { saveState = .idle } }
            } catch {
                saveState = .failed(error.localizedDescription)
            }
        }
    }
}

// MARK: - Direct Native UIKit AVPlayerViewController Presenter

@MainActor final class NativeVideoPlayerPresenter: NSObject, @MainActor AVPlayerViewControllerDelegate {
    static let shared = NativeVideoPlayerPresenter()

    private weak var activeController: ManagedAVPlayerViewController?
    private var isPictureInPictureActive = false

    @discardableResult
    func present(url: URL) -> String? {
        if url.isFileURL {
            guard FileManager.default.fileExists(atPath: url.path) else {
                RuntimeLogStore.shared.log(.error, category: "video", "视频播放失败：本地文件不存在", detail: url.lastPathComponent)
                return "本地视频文件不存在，无法播放。"
            }
        } else if url.scheme?.lowercased() != "https" {
            return "仅支持本地视频文件或 HTTPS 视频链接。"
        }

        guard let window = activeKeyWindow(), let host = topPresenter(from: window.rootViewController) else {
            RuntimeLogStore.shared.log(.error, category: "video", "视频播放失败：未找到活动窗口", detail: url.lastPathComponent)
            return "当前界面暂时无法打开播放器，请重试。"
        }

        // Resign keyboard cleanly before modal presentation so focus state never fights AVPlayerViewController.
        window.endEditing(true)
        activatePlaybackAudioSession()

        // If a native player is already being presented or visible, reuse it cleanly.
        if let existing = activeController, !existing.isBeingDismissed {
            if existing.isBeingPresented {
                return nil
            }
            if existing.presentingViewController != nil {
                let player = AVPlayer(url: url)
                existing.player?.pause()
                existing.player = player
                player.play()
                RuntimeLogStore.shared.log(.info, category: "video", "复用原生播放器播放视频", detail: url.lastPathComponent)
                return nil
            }
        }

        let player = AVPlayer(url: url)
        let controller = ManagedAVPlayerViewController()
        controller.player = player
        controller.delegate = self
        controller.showsPlaybackControls = true
        controller.allowsPictureInPicturePlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = false
        controller.entersFullScreenWhenPlaybackBegins = false
        controller.exitsFullScreenWhenPlaybackEnds = false
        controller.modalPresentationStyle = .fullScreen
        controller.view.backgroundColor = .black
        controller.onDismissed = { [weak self, weak controller] in
            guard let self else { return }
            if !self.isPictureInPictureActive {
                controller?.player?.pause()
                controller?.player = nil
                self.deactivatePlaybackAudioSession()
            }
            if self.activeController === controller {
                self.activeController = nil
            }
        }
        activeController = controller

        let presentNow: @MainActor () -> Void = { [weak self, weak window, weak controller] in
            guard let self, let window, let controller,
                  controller.presentingViewController == nil,
                  let currentHost = self.topPresenter(from: window.rootViewController) else { return }
            currentHost.present(controller, animated: true) {
                if controller.player?.timeControlStatus != .playing {
                    controller.player?.play()
                }
            }
        }

        if let dismissing = host.presentedViewController, dismissing.isBeingDismissed {
            if let coordinator = dismissing.transitionCoordinator {
                coordinator.animate(alongsideTransition: nil) { _ in
                    Task { @MainActor in presentNow() }
                }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { presentNow() }
            }
        } else if host.isBeingPresented {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { presentNow() }
        } else {
            presentNow()
        }

        RuntimeLogStore.shared.log(.info, category: "video", "打开系统原生播放器", detail: url.lastPathComponent)
        return nil
    }

    private func activatePlaybackAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [])
        try? session.setActive(true)
    }

    private func deactivatePlaybackAudioSession() {
        let session = AVAudioSession.sharedInstance()
        if session.category == .playback {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func activeKeyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .sorted { lhs, rhs in
                (lhs.activationState == .foregroundActive ? 0 : 1) < (rhs.activationState == .foregroundActive ? 0 : 1)
            }
        for scene in scenes {
            if let key = scene.windows.first(where: { $0.isKeyWindow && !$0.isHidden }) {
                return key
            }
            if let visible = scene.windows.first(where: { !$0.isHidden && $0.rootViewController != nil }) {
                return visible
            }
        }
        return nil
    }

    private func topPresenter(from root: UIViewController?) -> UIViewController? {
        guard var current = root else { return nil }
        while let next = current.presentedViewController, !next.isBeingDismissed {
            current = next
        }
        return current
    }

    // MARK: - AVPlayerViewControllerDelegate (Picture-in-Picture)

    func playerViewControllerWillStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
        isPictureInPictureActive = true
    }

    func playerViewControllerDidStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
        isPictureInPictureActive = false
        if playerViewController.presentingViewController == nil {
            playerViewController.player?.pause()
            playerViewController.player = nil
            deactivatePlaybackAudioSession()
        }
    }

    func playerViewController(
        _ playerViewController: AVPlayerViewController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        guard playerViewController.presentingViewController == nil,
              let window = activeKeyWindow(),
              let host = topPresenter(from: window.rootViewController) else {
            completionHandler(true)
            return
        }
        host.present(playerViewController, animated: true) {
            completionHandler(true)
        }
    }
}

private final class ManagedAVPlayerViewController: AVPlayerViewController {
    var onDismissed: (() -> Void)?
    private var hasAutoStarted = false

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !hasAutoStarted {
            hasAutoStarted = true
            player?.play()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil {
            onDismissed?()
        }
    }
}
