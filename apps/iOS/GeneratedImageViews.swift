import SwiftUI
import UIKit
import AssistantCore
import AgentRuntime

// MARK: - Environment Hook for Image Editing into Chat

struct ImageEditHandler {
    var submit: @MainActor (PendingImageEdit) -> Void
    var canSubmit: Bool = true
}

private struct ImageEditHandlerKey: EnvironmentKey {
    static let defaultValue: ImageEditHandler? = nil
}

private struct ImageCardRetryKey: EnvironmentKey {
    static let defaultValue: (@MainActor () -> Void)? = nil
}

extension EnvironmentValues {
    var imageEditHandler: ImageEditHandler? {
        get { self[ImageEditHandlerKey.self] }
        set { self[ImageEditHandlerKey.self] = newValue }
    }

    var imageCardRetry: (@MainActor () -> Void)? {
        get { self[ImageCardRetryKey.self] }
        set { self[ImageCardRetryKey.self] = newValue }
    }
}

// MARK: - Screen-level Image-Only Hero Viewer & Editor Presentation

struct ImageViewerItem: Identifiable {
    let id: String
    let image: UIImage
    var sourceFrame: CGRect = .zero
    var cornerRadius: CGFloat = 20
    var fileURL: URL? = nil
    var record: GeneratedImageRecord? = nil
    var onEdit: (@MainActor () -> Void)? = nil
}

// IT-1225-GALLERY (VideoGuidance.swift). Freeze the order when the viewer opens, including lazy offscreen rows.
// Never follow arbitrary IDs from Markdown to the global image or remote-task stores.
struct ChatPhotoPage: Identifiable {
    let id: String
    let load: @MainActor () async -> ImageViewerItem?

    struct Screenshot: Identifiable {
        let id: String
        let load: @MainActor () async -> Data?
    }

    @MainActor static func pages(_ turns: [ConversationTurn], devices: RemoteDeviceCenter?,
                                edit: ImageEditHandler) -> [Self] {
        pages(turns, edit: edit) { turnID in
            guard let devices else { return [] }
            return devices.chatTasks(for: turnID).compactMap { task in
                guard task.state == .completed, task.hasScreenshot == true else { return nil }
                let taskID = task.id
                return Screenshot(id: taskID) { [weak devices] in
                    guard let devices, let current = devices.chatTasks(for: turnID).first(where: {
                        $0.id == taskID && $0.state == .completed && $0.hasScreenshot == true
                    }) else { return nil }
                    return try? await devices.loadScreenshot(current)
                }
            }
        }
    }

    @MainActor static func pages(_ turns: [ConversationTurn], edit: ImageEditHandler,
                                screenshotsForTurn: (UUID) -> [Screenshot]) -> [Self] {
        let store = GeneratedImageStore.shared
        var pages: [Self] = [], seen = Set<String>()
        func add(_ page: Self) {
            if seen.insert(page.id).inserted { pages.append(page) }
        }
        func photo(id: String, record: GeneratedImageRecord?, attachment: ImageAttachment? = nil) -> Self {
            Self(id: id) {
                let loaded: UIImage?
                if let attachment {
                    loaded = await ChatAttachmentBitmap.load(attachment.id, data: attachment.data)
                } else { loaded = record.flatMap { store.uiImage(for: $0.id) } }
                guard let image = loaded else { return nil }
                var item = ImageViewerItem(id: id, image: image, cornerRadius: record == nil ? 18 : 20,
                                           fileURL: record.flatMap { store.imageURL(for: $0.id) }, record: record)
                if edit.canSubmit {
                    item.onEdit = {
                        ImageViewerPresenter.shared.editing = ImageEditorItem(image: image, sourceImageId: record?.id,
                            aspectRatio: record?.aspectRatio ?? "1:1", onSubmit: edit.submit)
                    }
                }
                return item
            }
        }
        for turn in turns {
            for image in turn.images {
                add(photo(id: "attachment.\(image.id.uuidString)", record: nil, attachment: image))
            }
            let generated = store.records(forTurn: turn.id)
            let screenshots = screenshotsForTurn(turn.id)
            let layout = ReplyLayout(turn.answer)
            for image in generated where !layout.placed.contains(.init(kind: .image, id: image.id)) {
                add(photo(id: image.id, record: image))
            }
            func screenshot(_ taskID: String) {
                let id = "remote.screenshot.reply-\(turn.id).\(taskID)"
                guard let screenshot = screenshots.first(where: { $0.id == taskID }) else { return }
                add(Self(id: id) {
                    guard let data = await screenshot.load(), let image = UIImage(data: data) else { return nil }
                    return ImageViewerItem(id: id, image: image, cornerRadius: 18)
                })
            }
            for part in layout.parts {
                guard case .attachment(let attachment, _) = part else { continue }
                if attachment.kind == .image, let record = generated.first(where: { $0.id == attachment.id }) {
                    add(photo(id: record.id, record: record))
                } else if attachment.kind == .screenshot {
                    screenshot(attachment.id)
                }
            }
            for task in screenshots { screenshot(task.id) }
        }
        return pages
    }
}

struct ImageEditorItem: Identifiable {
    let id = UUID()
    let image: UIImage
    var sourceImageId: String? = nil
    var aspectRatio: String = "1:1"
    let onSubmit: @MainActor (PendingImageEdit) -> Void
}

@MainActor @Observable private final class ImageHeroSourceVisibility {
    var hidden = false
    @ObservationIgnored weak var source: UIView?
}

// IT1225-MOTION. Ask UIKit for the current window rect only at the two endpoints.
// Recording every thumbnail's global geometry on each scroll frame is unnecessary.
private struct ImageHeroAnchor: UIViewRepresentable {
    let visibility: ImageHeroSourceVisibility
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.accessibilityElementsHidden = true
        visibility.source = view
        return view
    }
    func updateUIView(_ uiView: UIView, context: Context) { visibility.source = uiView }
}

@MainActor @Observable final class ImageViewerPresenter {
    static let shared = ImageViewerPresenter()
    var viewing: ImageViewerItem?
    var editing: ImageEditorItem?
    /// Hides the in-chat thumbnail while its hero image is open or animating back.
    @ObservationIgnored private var hiddenSourceId: String?
    fileprivate func visibleSource(_ id: String) -> CGRect? {
        guard let source = sourceVisibility[id]?.source, let window = source.window else { return nil }
        let rect = source.convert(source.bounds, to: window)
        guard rect.width > 1, rect.height > 1, rect.intersects(window.bounds) else { return nil }
        return rect
    }
    @ObservationIgnored private var sourceVisibility: [String: ImageHeroSourceVisibility] = [:]

    fileprivate func registerSource(_ id: String, visibility: ImageHeroSourceVisibility) {
        sourceVisibility[id] = visibility
        visibility.hidden = hiddenSourceId == id
    }

    fileprivate func unregisterSource(_ id: String, visibility: ImageHeroSourceVisibility) {
        guard sourceVisibility[id] === visibility else { return }
        sourceVisibility[id] = nil
    }

    func open(_ item: ImageViewerItem) {
        guard viewing == nil else { return }
        var resolved = item
        if let latest = visibleSource(item.id) {
            resolved.sourceFrame = latest
        }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            hiddenSourceId = item.id
            sourceVisibility[item.id]?.hidden = true
            viewing = resolved
        }
    }

    func select(_ item: ImageViewerItem) {
        guard viewing != nil else { return }
        if let hiddenSourceId { sourceVisibility[hiddenSourceId]?.hidden = false }
        hiddenSourceId = item.id
        sourceVisibility[item.id]?.hidden = true
        viewing = item
    }

    func finishDismiss(thenOpenEditor editor: ImageEditorItem? = nil) {
        // Swap identical endpoint pixels in one transaction, without a second
        // layout animation or invalidating every thumbnail in the conversation.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if let hiddenSourceId { sourceVisibility[hiddenSourceId]?.hidden = false }
            hiddenSourceId = nil
            viewing = nil
        }
        if let editor {
            editing = editor
        }
    }
}

private struct ImageHeroSourceModifier: ViewModifier {
    let id: String
    @State private var visibility = ImageHeroSourceVisibility()

    func body(content: Content) -> some View {
        content
            .opacity(visibility.hidden ? 0 : 1)
            .onAppear { ImageViewerPresenter.shared.registerSource(id, visibility: visibility) }
            .onDisappear { ImageViewerPresenter.shared.unregisterSource(id, visibility: visibility) }
            .background { ImageHeroAnchor(visibility: visibility).allowsHitTesting(false).accessibilityHidden(true) }
    }
}

/// Attach once on the chat screen (outside animation-suppressed rows).
struct ImageViewerHost: ViewModifier {
    var gallery: @MainActor () -> [ChatPhotoPage] = { [] }
    @State private var presenter = ImageViewerPresenter.shared

    func body(content: Content) -> some View {
        content
            .overlay {
                if let item = presenter.viewing {
                    GeneratedImageLightboxView(
                        item: item, gallery: gallery,
                        onFinishDismiss: { editor in
                            presenter.finishDismiss(thenOpenEditor: editor)
                        }
                    )
                    .zIndex(999)
                }
            }
            .fullScreenCover(item: $presenter.editing) { item in
                GeneratedImageEditorView(image: item.image, sourceImageId: item.sourceImageId, defaultAspectRatio: item.aspectRatio) { edit in
                    presenter.editing = nil
                    item.onSubmit(edit)
                }
            }
    }
}

extension View {
    /// Tracks this thumbnail's global frame and hides it cleanly while its hero overlay is open/flying.
    func imageHeroSource(id: String) -> some View {
        modifier(ImageHeroSourceModifier(id: id))
    }
}

// MARK: - Markdown Fence Entrypoint (```italk-image)

struct GeneratedImageFenceView: View {
    let source: String
    var closed: Bool = true
    @State private var store = GeneratedImageStore.shared

    private struct FencePayload: Decodable {
        let id: String
        let prompt: String?
        let model: String?
        let modelId: String?
        let aspectRatio: String?
        let width: Int?
        let height: Int?
    }

    static func imageId(from source: String) -> String? {
        guard let data = source.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              let p = try? JSONDecoder().decode(FencePayload.self, from: data),
              !p.id.isEmpty else { return nil }
        return p.id
    }

    var body: some View {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if let data = trimmed.data(using: .utf8),
           let payload = try? JSONDecoder().decode(FencePayload.self, from: data) {
            if let record = store.record(for: payload.id) {
                GeneratedImageCardView(record: record)
            } else {
                let fallback = GeneratedImageRecord(
                    id: payload.id,
                    prompt: payload.prompt ?? "",
                    modelId: payload.modelId ?? "",
                    modelName: payload.model ?? "图像模型",
                    aspectRatio: payload.aspectRatio ?? "1:1",
                    width: payload.width ?? 1024,
                    height: payload.height ?? 1024,
                    createdAt: .distantPast,
                    sourceImageId: nil,
                    fileExtension: "png"
                )
                GeneratedImageCardView(record: fallback)
            }
        } else if !closed {
            GeneratedImageLoadingCard(
                aspectRatio: 1.0,
                partialImageData: nil,
                revealProgress: 0.25
            )
        }
    }
}


struct ActiveImageJobView: View {
    let job: ActiveImageJob

    private var partialData: Data? {
        if case .partial(let data, _, _) = job.phase { return data }
        return nil
    }

    private var progress: Double {
        switch job.phase {
        case .preparing: 0.14
        case .generating: 0.30
        case .partial(_, let idx, let total):
            0.34 + (Double(idx + 1) / Double(max(1, total))) * 0.52
        case .saving: 0.90
        case .failed: 0.0
        }
    }

    var body: some View {
        if case .failed(let message) = job.phase {
            TurnNotice(symbol: "exclamationmark.triangle.fill", text: message, tint: .orange)
        } else {
            GeneratedImageLoadingCard(
                aspectRatio: GeneratedImageRecord.parseAspectRatio(job.aspectRatio),
                partialImageData: partialData,
                revealProgress: progress
            )
        }
    }
}

/// Rare UI `GridReveal` image loader: works seamlessly for both streaming partial images (SSE)
/// and non-streaming models without displaying any model name clutter.
struct GeneratedImageLoadingCard: View {
    let aspectRatio: CGFloat
    let partialImageData: Data?
    let revealProgress: Double

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let clampedRatio = min(1.85, max(0.55, aspectRatio))
        let partialImage = partialImageData.flatMap(UIImage.init(data:))
        RareGridRevealView(
            image: partialImage,
            isFinal: false,
            aspectRatio: clampedRatio,
            estimatedDuration: 8.5,
            progress: partialImage != nil ? min(0.86, max(0.32, revealProgress)) : nil,
            caption: nil,
            animateReveal: true
        )
        .frame(maxWidth: 300)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08), lineWidth: 0.75)
        )
        .accessibilityLabel("正在生成图片")
    }
}

// MARK: - Completed Generated Image Card (Streaming Reveal + Responsive Action Bar)

struct GeneratedImageCardView: View {
    let record: GeneratedImageRecord
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.imageEditHandler) private var editHandler
    @Environment(\.imageCardRetry) private var retryHandler
    @State private var store = GeneratedImageStore.shared
    @State private var saveState: SaveState = .idle

    private enum SaveState: Equatable { case idle, saving, saved, failed(String) }

    private var shouldAnimateReveal: Bool {
        abs(Date.now.timeIntervalSince(record.createdAt)) < 15 && !store.hasRevealed(record.id) && !reduceMotion
    }

    private func editorItem(_ image: UIImage) -> ImageEditorItem? {
        guard let handler = editHandler, handler.canSubmit else { return nil }
        return ImageEditorItem(image: image, sourceImageId: record.id, aspectRatio: record.aspectRatio) { handler.submit($0) }
    }

    private func openViewer(_ image: UIImage) {
        let onEdit: (@MainActor () -> Void)?
        if let editor = editorItem(image) {
            onEdit = { ImageViewerPresenter.shared.editing = editor }
        } else {
            onEdit = nil
        }
        ImageViewerPresenter.shared.open(
            ImageViewerItem(
                id: record.id,
                image: image,
                cornerRadius: 20,
                fileURL: store.imageURL(for: record.id),
                record: record,
                onEdit: onEdit
            )
        )
    }

    private func openEditor(_ image: UIImage) {
        if let item = editorItem(image) { ImageViewerPresenter.shared.editing = item }
    }

    var body: some View {
        let image = store.uiImage(for: record.id)
        let fileURL = store.imageURL(for: record.id)
        // IT-1224-ORDER (ReplyLayout.swift). Fit the actual illustration,
        // including the edges of diagrams, and bound height for tall images.
        let ratio = image.map { max(1, $0.size.width) / max(1, $0.size.height) } ?? record.numericAspectRatio
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                if let image {
                    RareGridRevealView(
                        image: image,
                        isFinal: true,
                        aspectRatio: ratio,
                        useMeasuredAspect: true,
                        estimatedDuration: 1.3,
                        caption: nil,
                        animateReveal: shouldAnimateReveal,
                        onRevealComplete: { store.markRevealed(record.id) }
                    )
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "photo")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                        Text("图片文件不存在")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(MarkdownStyle.surface)
                }
            }
            .aspectRatio(ratio, contentMode: .fit)
            .frame(maxWidth: min(ratio > 1.85 ? 420 : 300, 540 * ratio))
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08), lineWidth: 0.75)
            )
            .imageHeroSource(id: record.id)
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .onTapGesture {
                if let image { openViewer(image) }
            }
            .contextMenu {
                if let image {
                    Button("全屏查看", systemImage: "arrow.up.left.and.arrow.down.right") { openViewer(image) }
                    if editHandler?.canSubmit == true {
                        Button("涂抹 / 对话编辑", systemImage: "wand.and.stars") { openEditor(image) }
                    }
                    Button("保存到相册", systemImage: "square.and.arrow.down") { saveImage(image) }
                    Button("复制图片", systemImage: "doc.on.doc") { UIPasteboard.general.image = image }
                    if !record.prompt.isEmpty {
                        Button("复制提示词", systemImage: "text.quote") { UIPasteboard.general.string = record.prompt }
                    }
                }
            }

            if let image {
                responsiveActionBar(image: image, fileURL: fileURL)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if case .failed(let why) = saveState {
                    TurnNotice(symbol: "exclamationmark.circle.fill", text: why, tint: .orange)
                }
            }
        }
    }

    /// Single-row responsive action toolbar: never wraps Chinese labels vertically and adapts gracefully
    /// to compact widths or large Accessibility Dynamic Type via `ViewThatFits`.
    @ViewBuilder
    private func responsiveActionBar(image: UIImage, fileURL: URL?) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                if editHandler?.canSubmit == true {
                    actionPill(title: "编辑", systemImage: "wand.and.stars", tint: .primary) {
                        openEditor(image)
                    }
                }
                actionPill(
                    title: saveState == .saved ? "已保存" : (saveState == .saving ? "保存中" : "保存"),
                    systemImage: saveState == .saved ? "checkmark" : "arrow.down.to.line",
                    tint: saveState == .saved ? .green : .primary
                ) {
                    saveImage(image)
                }
                .disabled(saveState == .saving)

                if let fileURL {
                    ShareLink(item: fileURL) {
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
                }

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

            // Accessibility XXL / ultra-narrow fallback: crisp single-row icon circles.
            HStack(spacing: 10) {
                if editHandler?.canSubmit == true {
                    iconCircle(systemImage: "wand.and.stars", label: "编辑", tint: .primary) { openEditor(image) }
                }
                iconCircle(
                    systemImage: saveState == .saved ? "checkmark" : "arrow.down.to.line",
                    label: saveState == .saved ? "已保存" : "保存",
                    tint: saveState == .saved ? .green : .primary
                ) {
                    saveImage(image)
                }
                .disabled(saveState == .saving)

                if let fileURL {
                    ShareLink(item: fileURL) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .frame(width: 36, height: 36)
                            .background(MarkdownStyle.surface, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("分享")
                }

                if let retryHandler {
                    iconCircle(systemImage: "arrow.clockwise", label: "重新生成", tint: .secondary, action: retryHandler)
                }
            }
        }
    }

    private func actionPill(title: String, systemImage: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.caption.weight(.medium))
                Text(title)
                    .font(.footnote.weight(.medium))
                    .lineLimit(1)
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

    private func saveImage(_ image: UIImage) {
        saveState = .saving
        Task {
            do {
                try await GeneratedImageStore.shared.saveToPhotoLibrary(image)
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

// MARK: - Full-Screen Image-Only Hero Lightbox (Pinch, Pan, Double-Tap, Swipe-Down Hero Return)

struct GeneratedImageLightboxView: View {
    let item: ImageViewerItem
    let gallery: @MainActor () -> [ChatPhotoPage]
    @State private var pages: [ChatPhotoPage] = []
    @State private var index = 0
    @State private var horizontal: CGFloat?
    @State private var paging: Task<Void, Never>?
    @State private var direction = 1
    @State private var outgoing: UIImage?
    @State private var slide: CGFloat = 0
    var onFinishDismiss: (@MainActor (ImageEditorItem?) -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isExpanded = false
    @State private var isClosing = false
    @State private var didFinishDismiss = false
    @State private var returnSource: CGRect?
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var dragOffset: CGSize = .zero
    @State private var isDraggingToDismiss = false
    @State private var showPrompt = false
    @State private var controlsVisible = true
    @State private var saveToast: String?
    @State private var saving = false

    private var image: UIImage { item.image }
    private var fileURL: URL? { item.fileURL }
    private var record: GeneratedImageRecord? { item.record }

    private var dragProgress: CGFloat {
        min(1.0, hypot(dragOffset.width, dragOffset.height) / 260.0)
    }

    private var dragScale: CGFloat {
        1.0 - dragProgress * 0.34
    }

    private var backdropOpacity: Double {
        guard isExpanded else { return 0.0 }
        return max(0.0, 1.0 - Double(dragProgress) * 0.90)
    }

    private var chromeOpacity: Double {
        guard isExpanded && !isClosing && !isDraggingToDismiss else { return 0.0 }
        return 1.0
    }

    private func fittedRect(imageSize: CGSize, in bounds: CGSize) -> CGRect {
        let imgAspect = max(0.01, imageSize.width / max(1, imageSize.height))
        let boxAspect = max(0.01, bounds.width / max(1, bounds.height))
        let w: CGFloat
        let h: CGFloat
        if imgAspect > boxAspect {
            w = bounds.width
            h = w / imgAspect
        } else {
            h = bounds.height
            w = h * imgAspect
        }
        return CGRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
    }

    private func move(_ delta: Int, width: CGFloat) {
        guard isExpanded, !isClosing, paging == nil, outgoing == nil, !saving, scale <= 1.05,
              pages.indices.contains(index + delta) else {
            withAnimation(.easeOut(duration: 0.18)) { horizontal = nil }
            return
        }
        let old = item.id
        paging = Task { @MainActor in
            defer { paging = nil }
            var target = index + delta
            while pages.indices.contains(target) {
                let page = await pages[target].load()
                guard !Task.isCancelled, !isClosing, ImageViewerPresenter.shared.viewing?.id == old else { return }
                guard let page else { target += delta; continue }
                let prior = image
                let distance = max(1, width)
                direction = delta
                slide = CGFloat(delta) * distance + (horizontal ?? 0)
                horizontal = nil
                showPrompt = false
                saveToast = nil
                index = target
                offset = .zero; lastOffset = .zero; scale = 1; lastScale = 1
                if !reduceMotion { outgoing = prior }
                ImageViewerPresenter.shared.select(page)
                if reduceMotion { slide = 0 }
                else {
                    withAnimation(.easeOut(duration: 0.23), completionCriteria: .logicallyComplete) {
                        slide = 0
                    } completion: { outgoing = nil }
                }
                return
            }
            withAnimation(.easeOut(duration: 0.18)) { horizontal = nil }
            flashToast("图片暂时无法读取")
        }
    }

    private func pageOrDismiss(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                guard !isClosing, paging == nil, outgoing == nil else { return }
                let t = value.translation
                if scale > 1.05 {
                    offset = CGSize(width: lastOffset.width + t.width, height: lastOffset.height + t.height)
                } else if !isDraggingToDismiss && (horizontal != nil || abs(t.width) > abs(t.height)) {
                    let canMove = pages.indices.contains(index + (t.width < 0 ? 1 : -1))
                    horizontal = t.width * (canMove ? 0.92 : 0.14)
                } else {
                    if !isDraggingToDismiss {
                        withAnimation(.easeOut(duration: 0.14)) { isDraggingToDismiss = true }
                    }
                    dragOffset = t
                }
            }
            .onEnded { value in
                if scale > 1.05 { lastOffset = offset; horizontal = nil }
                else if isDraggingToDismiss {
                    if value.translation.height > 85 || value.predictedEndTranslation.height > 240 || value.translation.height < -110 {
                        close()
                    } else {
                        withAnimation(.spring(duration: 0.30, bounce: 0.08)) {
                            dragOffset = .zero; isDraggingToDismiss = false
                        }
                    }
                } else if horizontal != nil {
                    if abs(value.translation.width) > min(72, width * 0.2) || abs(value.predictedEndTranslation.width) > 160 {
                        move(value.translation.width < 0 ? 1 : -1, width: width)
                    } else { withAnimation(.easeOut(duration: 0.18)) { horizontal = nil } }
                }
            }
    }

    private func close(thenEdit: Bool = false) {
        guard !isClosing else { return }
        paging?.cancel()
        horizontal = nil
        // Freeze the destination before the first return frame. Scroll
        // geometry changes cannot retarget a running hero animation.
        returnSource = ImageViewerPresenter.shared.visibleSource(item.id) ?? .zero
        isClosing = true
        let pendingEditAction = thenEdit ? item.onEdit : nil
        if reduceMotion {
            isExpanded = false
            finishClose(pendingEditAction)
            return
        }
        // The actual animation completion, not a guessed 310ms timer,
        // owns the swap from the hero to the original thumbnail.
        withAnimation(.easeInOut(duration: 0.30), completionCriteria: .logicallyComplete) {
            isExpanded = false
            scale = 1.0
            lastScale = 1.0
            offset = .zero
            lastOffset = .zero
            dragOffset = .zero
            isDraggingToDismiss = false
            showPrompt = false
        } completion: {
            finishClose(pendingEditAction)
        }
        // The watchdog is only a lifecycle safeguard if SwiftUI cancels the
        // animation/completion (e.g. a system interruption).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.70) {
            finishClose(pendingEditAction)
        }
    }

    private func finishClose(_ edit: (@MainActor () -> Void)?) {
        guard !didFinishDismiss else { return }
        didFinishDismiss = true
        onFinishDismiss?(nil)
        edit?()
    }

    var body: some View {
        ZStack {
            // Only the media canvas extends under system bars. Its global origin
            // still drives the existing thumbnail-to-photo hero animation.
            GeometryReader { geo in
            let globalOrigin = geo.frame(in: .global).origin
            let rawSource = returnSource ?? item.sourceFrame
            let hasValidSource = rawSource.width > 1 && rawSource.height > 1
            let localSource = hasValidSource
                ? rawSource.offsetBy(dx: -globalOrigin.x, dy: -globalOrigin.y)
                : CGRect(x: geo.size.width / 2 - 40, y: geo.size.height / 2 - 40, width: 80, height: 80)
            let targetRect = fittedRect(imageSize: image.size, in: geo.size)
            let activeRect = isExpanded ? targetRect : localSource
            let activeCorner = isExpanded ? 0 : item.cornerRadius

            ZStack {
                // Independent full-screen black backdrop (fades only, never shrinks with the photo).
                Color.black
                    .opacity(backdropOpacity)
                    .ignoresSafeArea()
                    .onTapGesture { toggleControls() }

                if let outgoing {
                    Image(uiImage: outgoing).resizable().scaledToFit()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .offset(x: slide - CGFloat(direction) * geo.size.width)
                        .accessibilityHidden(true).allowsHitTesting(false)
                }
                // Hero image ONLY: morphs smoothly between thumbnail rect and centered full-screen rect.
                // Keep the decoded image at one layout size. Animate its
                // transform, then clip the thumbnail shape; do not resize
                // the image's rendering surface on each animation frame.
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: max(1, targetRect.width), height: max(1, targetRect.height))
                    .scaleEffect(max(activeRect.width / max(1, targetRect.width),
                                     activeRect.height / max(1, targetRect.height)))
                    .frame(width: max(1, activeRect.width), height: max(1, activeRect.height))
                    .clipShape(RoundedRectangle(cornerRadius: activeCorner, style: .continuous))
                    .scaleEffect(scale * (isDraggingToDismiss ? dragScale : 1.0))
                    .position(
                        x: activeRect.midX + offset.width + dragOffset.width + (horizontal ?? 0) + slide,
                        y: activeRect.midY + offset.height + dragOffset.height
                    )
                    .opacity(hasValidSource || isExpanded ? 1 : 0)
                    .gesture(
                        MagnificationGesture()
                            .onChanged { val in
                                let next = lastScale * val
                                scale = min(5.0, max(1.0, next))
                            }
                            .onEnded { _ in
                                if scale < 1.05 {
                                    withAnimation(.spring(duration: 0.28)) { scale = 1.0; offset = .zero; lastOffset = .zero }
                                }
                                lastScale = scale
                            }
                    )
                    .simultaneousGesture(
                        TapGesture(count: 2).exclusively(before: TapGesture())
                            .onEnded { result in
                                switch result {
                                case .first:
                                    withAnimation(.spring(duration: 0.3)) {
                                        if scale > 1.1 {
                                            scale = 1.0; lastScale = 1.0; offset = .zero; lastOffset = .zero
                                        } else {
                                            scale = 2.5; lastScale = 2.5
                                        }
                                    }
                                case .second:
                                    toggleControls()
                                }
                            }
                    )
                    .accessibilityLabel("全屏图片")
                    .accessibilityIdentifier("imageViewer.photo")
                    .accessibilityAction(named: Text("显示或隐藏工具栏")) { toggleControls() }
                    .accessibilityAdjustableAction { change in
                        move(change == .increment ? 1 : -1, width: geo.size.width)
                    }
                    .accessibilityValue(pages.count > 1 ? "\(index + 1) / \(pages.count)" : "")
                if paging != nil { ProgressView().tint(.white).allowsHitTesting(false) }
                }
                .contentShape(Rectangle())
                .simultaneousGesture(pageOrDismiss(width: geo.size.width))
            }
            .ignoresSafeArea(.container)

            // Independent Liquid Glass Chrome. Removing hidden controls also
            // removes their accessibility targets instead of leaving invisible buttons.
            if controlsVisible {
                VStack {
                    HStack(spacing: 12) {
                        Button { close() } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .circle)
                        .accessibilityLabel("关闭图片")
                        .accessibilityIdentifier("imageViewer.close")

                        Spacer()

                        if pages.count > 1 {
                            Text("\(index + 1) / \(pages.count)")
                                .font(.subheadline.monospacedDigit()).foregroundStyle(.white)
                                .accessibilityIdentifier("imageViewer.position")
                        } else if let record {
                            Text("\(record.width)×\(record.height)")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.white.opacity(0.9))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .glassEffect(.regular, in: .capsule)
                        }

                        Spacer()

                        if let fileURL {
                            ShareLink(item: fileURL) {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 44, height: 44)
                            }
                            .buttonStyle(.plain)
                            .glassEffect(.regular.interactive(), in: .circle)
                            .accessibilityLabel("分享图片")
                            .accessibilityIdentifier("imageViewer.share")
                        } else {
                            Button {
                                UIPasteboard.general.image = image
                                flashToast("已复制图片")
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 44, height: 44)
                            }
                            .buttonStyle(.plain)
                            .glassEffect(.regular.interactive(), in: .circle)
                            .accessibilityLabel("复制图片")
                            .accessibilityIdentifier("imageViewer.copy")
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 8)

                    Spacer()

                    if let saveToast {
                        Text(saveToast)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .glassEffect(.regular, in: .capsule)
                            .transition(.opacity.combined(with: .scale(scale: 0.94)))
                            .padding(.bottom, 8)
                    }

                    if showPrompt, let prompt = record?.prompt, !prompt.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("画面提示词").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.75))
                                Spacer()
                                Button("复制") {
                                    UIPasteboard.general.string = prompt
                                    flashToast("已复制提示词")
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color(red: 0.45, green: 0.78, blue: 1.0))
                            }
                            Text(prompt)
                                .font(.footnote)
                                .foregroundStyle(.white.opacity(0.94))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(14)
                        .glassEffect(.regular, in: .rect(cornerRadius: 18))
                        .padding(.horizontal, 18)
                        .padding(.bottom, 8)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    HStack(spacing: 0) {
                        HStack(spacing: 0) {
                            if item.onEdit != nil {
                                Button { close(thenEdit: true) } label: {
                                    Label("编辑", systemImage: "wand.and.stars")
                                        .font(.footnote.weight(.semibold))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 18)
                                        .frame(minHeight: 44)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("编辑图片")
                                .accessibilityIdentifier("imageViewer.edit")
                                Divider().frame(height: 20).overlay(.white.opacity(0.12))
                            }

                            Button {
                                guard !saving else { return }
                                saving = true
                                Task {
                                    defer { saving = false }
                                    do {
                                        try await GeneratedImageStore.shared.saveToPhotoLibrary(image)
                                        AppFeedback.medium()
                                        flashToast("已保存到相册")
                                    } catch {
                                        flashToast(error.localizedDescription)
                                    }
                                }
                            } label: {
                                Label(saving ? "保存中" : "保存", systemImage: "arrow.down.to.line")
                                    .font(.footnote.weight(.semibold))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 18)
                                    .frame(minHeight: 44)
                            }
                            .buttonStyle(.plain)
                            .disabled(saving)
                            .accessibilityLabel("存相册")
                            .accessibilityIdentifier("imageViewer.save")
                        }
                        .glassEffect(.regular, in: .capsule)

                            if let prompt = record?.prompt, !prompt.isEmpty {
                                Button {
                                    withAnimation(.spring(duration: 0.26)) { showPrompt.toggle() }
                                } label: {
                                    Image(systemName: showPrompt ? "text.quote" : "info.circle")
                                        .font(.system(size: 17, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .frame(width: 44, height: 44)
                                }
                                .buttonStyle(.plain)
                                .glassEffect(.regular.interactive(), in: .circle)
                                .accessibilityLabel("提示词")
                                .padding(.leading, 10)
                            }
                    }
                    .padding(.bottom, 8)
                }
                .opacity(chromeOpacity)
                .allowsHitTesting(chromeOpacity > 0.5)
                .accessibilityHidden(chromeOpacity < 0.5)
                .animation(.easeOut(duration: 0.18), value: chromeOpacity)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Strictly downward-scoped dark styling for the lightbox chrome; NEVER use `.preferredColorScheme(.dark)`
        // on an overlay or SwiftUI propagates it upward and flips the underlying chat window into dark mode.
        .environment(\.colorScheme, .dark)
        .onDisappear { paging?.cancel() }
        .onAppear {
            let snapshot = gallery()
            if let current = snapshot.firstIndex(where: { $0.id == item.id }) {
                pages = snapshot; index = current
            }
            if reduceMotion {
                isExpanded = true
            } else {
                DispatchQueue.main.async {
                    guard !isClosing else { return }
                    withAnimation(.spring(duration: 0.34, bounce: 0.04)) {
                        isExpanded = true
                    }
                }
            }
        }
    }

    private func toggleControls() {
        guard isExpanded, !isClosing, !isDraggingToDismiss else { return }
        withAnimation(.easeInOut(duration: 0.18)) {
            controlsVisible.toggle()
            if !controlsVisible { showPrompt = false }
        }
    }

    private func flashToast(_ text: String) {
        withAnimation(.snappy(duration: 0.2)) { saveToast = text }
        Task {
            try? await Task.sleep(for: .seconds(2.0))
            await MainActor.run {
                if saveToast == text { withAnimation { saveToast = nil } }
            }
        }
    }
}


struct GeneratedImageEditorView: View {
    let image: UIImage
    var sourceImageId: String? = nil
    var defaultAspectRatio: String = "1:1"
    var onSubmit: (PendingImageEdit) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var strokes: [BrushStroke] = []
    @State private var currentStroke: BrushStroke?
    @State private var brushWidth: CGFloat = 28
    @State private var prompt = ""
    @State private var selectedModelId = ImageModelCatalog.defaultEditId
    @FocusState private var promptFocused: Bool

    private struct BrushStroke: Identifiable {
        let id = UUID()
        var points: [CGPoint]
        var normalizedWidth: CGFloat
    }

    private var hasStrokes: Bool { !strokes.isEmpty }
    private var selectedModel: ImageModelDescriptor { ImageModelCatalog.model(for: selectedModelId) ?? ImageModelCatalog.defaultModel }
    private var canSubmit: Bool { !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var imageAspect: CGFloat {
        let w = max(1, image.size.width), h = max(1, image.size.height)
        return w / h
    }

    var body: some View {
        ZStack {
            Color(red: 0.06, green: 0.06, blue: 0.08).ignoresSafeArea()

            VStack(spacing: 12) {
                // Top Bar
                HStack(spacing: 10) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)

                    Menu {
                        ForEach(ImageModelCatalog.editCapable) { model in
                            Button {
                                selectedModelId = model.id
                            } label: {
                                if model.id == selectedModelId {
                                    Label("\(model.displayName)（\(model.providerLabel)）", systemImage: "checkmark")
                                } else {
                                    Text("\(model.displayName)（\(model.providerLabel)）")
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "wand.and.stars")
                                .font(.caption.weight(.semibold))
                            Text(selectedModel.shortName)
                                .font(.subheadline.weight(.semibold))
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .capsule)

                    Spacer()

                    Button {
                        if !strokes.isEmpty { _ = strokes.popLast() }
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(hasStrokes ? .white : .white.opacity(0.35))
                            .frame(width: 40, height: 40)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .disabled(!hasStrokes)

                    Button {
                        strokes.removeAll()
                        currentStroke = nil
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(hasStrokes ? .white : .white.opacity(0.35))
                            .frame(width: 40, height: 40)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .disabled(!hasStrokes)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                // Hint Pill
                Text(hasStrokes ? "已涂抹 \(strokes.count) 处局部区域 · 将重点修改涂抹处" : "手指涂抹局部可精准重绘，也可直接输入指令整图修改")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.75))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.08), in: Capsule())

                // Interactive Brush Markup Canvas
                GeometryReader { outer in
                    let fitSize = fittedSize(container: outer.size, aspect: imageAspect)
                    ZStack {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: fitSize.width, height: fitSize.height)

                        Canvas { ctx, size in
                            let all = strokes + (currentStroke.map { [$0] } ?? [])
                            for stroke in all where !stroke.points.isEmpty {
                                var path = Path()
                                let scaled = stroke.points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
                                if scaled.count == 1 {
                                    let r = (stroke.normalizedWidth * min(size.width, size.height)) / 2
                                    path.addEllipse(in: CGRect(x: scaled[0].x - r, y: scaled[0].y - r, width: r * 2, height: r * 2))
                                    ctx.fill(path, with: .color(Color(red: 1.0, green: 0.30, blue: 0.36).opacity(0.50)))
                                } else {
                                    path.move(to: scaled[0])
                                    for pt in scaled.dropFirst() { path.addLine(to: pt) }
                                    ctx.stroke(
                                        path,
                                        with: .color(Color(red: 1.0, green: 0.30, blue: 0.36).opacity(0.50)),
                                        style: StrokeStyle(
                                            lineWidth: stroke.normalizedWidth * min(size.width, size.height),
                                            lineCap: .round,
                                            lineJoin: .round
                                        )
                                    )
                                }
                            }
                        }
                        .frame(width: fitSize.width, height: fitSize.height)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { val in
                                    promptFocused = false
                                    let nx = min(1, max(0, val.location.x / max(1, fitSize.width)))
                                    let ny = min(1, max(0, val.location.y / max(1, fitSize.height)))
                                    let normW = brushWidth / max(1, min(fitSize.width, fitSize.height))
                                    if var s = currentStroke {
                                        s.points.append(CGPoint(x: nx, y: ny))
                                        currentStroke = s
                                    } else {
                                        currentStroke = BrushStroke(points: [CGPoint(x: nx, y: ny)], normalizedWidth: normW)
                                    }
                                }
                                .onEnded { _ in
                                    if let finished = currentStroke {
                                        strokes.append(finished)
                                        currentStroke = nil
                                    }
                                }
                        )
                    }
                    .frame(width: fitSize.width, height: fitSize.height)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
                    )
                    .position(x: outer.size.width / 2, y: outer.size.height / 2)
                }
                .padding(.horizontal, 16)

                // Brush Size Control
                HStack(spacing: 12) {
                    Image(systemName: "paintbrush.pointed.fill")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.7))
                    Slider(value: $brushWidth, in: 12...58)
                        .tint(Color(red: 1.0, green: 0.35, blue: 0.42))
                    Circle()
                        .fill(Color(red: 1.0, green: 0.35, blue: 0.42).opacity(0.75))
                        .frame(width: min(26, max(10, brushWidth * 0.45)), height: min(26, max(10, brushWidth * 0.45)))
                        .frame(width: 28, height: 28)
                }
                .padding(.horizontal, 20)

                // Bottom Prompt Bar
                HStack(spacing: 10) {
                    TextField("描述修改内容，例如：把涂抹处换成蓝色陶瓷花瓶", text: $prompt, axis: .vertical)
                        .lineLimit(1...3)
                        .focused($promptFocused)
                        .foregroundStyle(.white)
                        .tint(Color(red: 0.35, green: 0.72, blue: 1.0))
                        .padding(.leading, 14)
                        .padding(.vertical, 11)

                    Button {
                        submitEdit()
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(canSubmit ? .white : .white.opacity(0.4))
                            .frame(width: 34, height: 34)
                            .background(canSubmit ? Color.accentColor : Color.white.opacity(0.14), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSubmit)
                    .padding(.trailing, 8)
                }
                .glassEffect(.regular, in: .rect(cornerRadius: 24))
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
        }
        .preferredColorScheme(.dark)
    }

    private func fittedSize(container: CGSize, aspect: CGFloat) -> CGSize {
        guard container.width > 1, container.height > 1 else { return CGSize(width: 240, height: 240) }
        let cAspect = container.width / container.height
        if aspect > cAspect {
            return CGSize(width: container.width, height: container.width / max(0.1, aspect))
        } else {
            return CGSize(width: container.height * aspect, height: container.height)
        }
    }

    private func submitEdit() {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let originalData = image.jpegData(compressionQuality: 0.90) ?? image.pngData() else { return }
        let markupComposite: Data? = hasStrokes ? renderAnnotatedComposite() : nil
        let edit = PendingImageEdit(
            sourceImageId: sourceImageId,
            sourceImageData: originalData,
            markupCompositeData: markupComposite,
            hasMarkupStrokes: hasStrokes,
            prompt: trimmed,
            modelId: selectedModelId,
            aspectRatio: defaultAspectRatio
        )
        AppFeedback.medium()
        onSubmit(edit)
    }

    /// Renders a clean guidance composite matching OpenAI's official "Guide an edit with markup" convention:
    /// original pixels + translucent red markup region so OpenRouter's multi-reference image editors pinpoint the exact area.
    private func renderAnnotatedComposite() -> Data? {
        let maxSide: CGFloat = 1536
        let scale = min(1.0, maxSide / max(image.size.width, image.size.height, 1))
        let target = CGSize(width: floor(image.size.width * scale), height: floor(image.size.height * scale))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let rendered = UIGraphicsImageRenderer(size: target, format: format).image { ctx in
            image.draw(in: CGRect(origin: .zero, size: target))
            let cg = ctx.cgContext
            cg.setStrokeColor(UIColor(red: 1.0, green: 0.16, blue: 0.24, alpha: 0.62).cgColor)
            cg.setFillColor(UIColor(red: 1.0, green: 0.16, blue: 0.24, alpha: 0.62).cgColor)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            let minSide = min(target.width, target.height)
            for stroke in strokes where !stroke.points.isEmpty {
                let lw = max(8, stroke.normalizedWidth * minSide)
                cg.setLineWidth(lw)
                let pts = stroke.points.map { CGPoint(x: $0.x * target.width, y: $0.y * target.height) }
                if pts.count == 1 {
                    cg.fillEllipse(in: CGRect(x: pts[0].x - lw / 2, y: pts[0].y - lw / 2, width: lw, height: lw))
                } else {
                    cg.beginPath()
                    cg.move(to: pts[0])
                    for p in pts.dropFirst() { cg.addLine(to: p) }
                    cg.strokePath()
                }
            }
        }
        return rendered.jpegData(compressionQuality: 0.88)
    }
}
