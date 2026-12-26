import SwiftUI
import PhotosUI
import ImageIO
import AssistantCore
import AgentRuntime

struct ConversationHeader: View {
    @Environment(LocalModelCenter.self) private var models
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsModelPicker = false
    var openHistory: () -> Void
    var openSettings: () -> Void
    var newConversation: () -> Void
    var toggleVoice: () -> Void
    /// Scroll state; the title only fades, and the header never changes height (a changing safe-area inset makes the scroll view jump).
    var scroll: ChatScrollState? = nil
    var previewCharacter: (() -> Void)? = nil
    var flipCamera: (() -> Void)? = nil
    var canFlipCamera = true
    var cameraFacingFront = false
    var body: some View {
        HStack {
            Button(action: flipCamera ?? openHistory) {
                Image(systemName: flipCamera == nil ? "sidebar.left" : "camera.rotate")
                    .font(.system(size: 20)).frame(width: 44, height: 44)
            }
                .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .circle)
                .disabled(flipCamera != nil && !canFlipCamera)
                .accessibilityLabel(flipCamera == nil ? "展开对话侧边栏" : "切换前后摄像头")
                .accessibilityValue(flipCamera == nil ? "" : (cameraFacingFront ? "前置" : "后置"))
                .accessibilityIdentifier(flipCamera == nil ? "history.open" : "assistant.video.flip")
            Spacer(minLength: 12)
            Button(action: toggleVoice) {
                let collapsed = scroll?.collapsed ?? false
                VStack(spacing: 3) {
                    // The measured anchor is static; only the glass circle (and, with the same offset and timing, the orb drawn over it by
                    // AssistantView) drops. Measuring the moved view would make the orb follow the drop a second time.
                    ZStack {
                        Color.clear.frame(width: 36, height: 36)
                            .anchorPreference(key: OrbDestinationPreference.self, value: .bounds) { [.compact: $0] }
                        Color.clear.frame(width: 36, height: 36).padding(4).glassEffect(.regular.interactive(), in: .circle)
                            .modifier(HeaderDrop(scroll: scroll))
                    }
                    // Opacity only, one short transition per threshold crossing: no layout, scale or offset change while scrolling.
                    modelTitle.opacity(collapsed ? 0 : 1)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: collapsed)
                }.contentShape(Rectangle()).foregroundStyle(.primary)
            }
            .buttonStyle(.plain)
            .highPriorityGesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in
                showsModelPicker = true
            })
            .accessibilityLabel(currentModelName)
            .accessibilityHint("轻点切换语音与聊天，按住切换模型")
            .accessibilityAction(.default, toggleVoice)
            .accessibilityAction(named: Text("切换模型")) { showsModelPicker = true }
            .accessibilityIdentifier("assistant.mode")
            .sheet(isPresented: $showsModelPicker) {
                ConversationModelPickerView()
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                    .presentationBackground(.regularMaterial)
            }
            .onAppear {
            }
            Spacer(minLength: 12)
            let more = Image(systemName: "ellipsis").font(.system(size: 18, weight: .semibold)).frame(width: 44, height: 44)
            if flipCamera != nil {
                // IT-1225-MONO (RareAIComponents.swift). Keep audio options off the live image.
                Menu {
                    VideoCallOptions()
                    Divider()
                    Button("设置", systemImage: "gearshape", action: openSettings)
                } label: { more }
                .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("视频通话选项").accessibilityIdentifier("assistant.video.more")
            } else {
                Button(action: openSettings) { more }
                    .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel("设置").accessibilityIdentifier("settings.open")
            }
        }.tint(.primary).padding(.horizontal, 18).padding(.top, 6).padding(.bottom, 10)
    }

    private var currentModelName: String {
        if models.usesVideoModel { return models.selectedVideoModel.displayName }
        if models.usesImageModel { return models.selectedImageModel.displayName }
        guard models.usesCloud else { return models.selected.displayName }
        if let id = models.selectedCloudId {
            if let model = models.cloudModels.first(where: { $0.id == id }) { return model.name }
            return knownCloudModelName(id) ?? id
        }
        if models.cloudModels.count == 1 { return models.cloudModels[0].name }
        return "选择云端模型"
    }

    @ViewBuilder private var modelTitle: some View {
        let title = currentModelName
        if title.count <= 14 {
            Text(title).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .glassEffect(.regular, in: .capsule)
        } else {
            Text(title).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.72)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func knownCloudModelName(_ id: String) -> String? {
        switch id.lowercased() {
        case "deepseek-flash", "deepseek-v4-flash", "deepseek-v4-flash-vision-exp": DeepSeekOfficialCatalog.flashVersion
        case "deepseek-v4-pro": "DeepSeek V4 Pro-0813"
        default: nil
        }
    }
}

/// A disclosure animates the viewport height, not the positions of an inserted/removed
/// stack. Keep the rows at their natural size and clip them to the shrinking viewport.
private struct ModelPickerDisclosureLayout: Layout {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let natural = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: natural.width, height: natural.height * min(1, max(0, progress)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let content = subviews.first else { return }
        let natural = content.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        content.place(at: bounds.origin, anchor: .topLeading,
                      proposal: ProposedViewSize(width: bounds.width, height: natural.height))
    }
}

private struct ConversationModelPickerView: View {
    @Environment(LocalModelCenter.self) private var models
    @Environment(ModelCenter.self) private var modelCenter
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expandedBrands: Set<String> = []
    @State private var didInitBrands = false

    private struct LocalBrandGroup: Identifiable {
        let id: String
        let title: String
        let models: [ModelArtifact]
    }

    private struct CloudBrandGroup: Identifiable {
        let id: String
        let title: String
        let models: [GatewayCloudModel]
    }

    private func localBrandTitle(for artifact: ModelArtifact) -> String {
        if let dev = modelCards.first(where: { $0.id == artifact.id })?.developer, !dev.isEmpty {
            if dev.localizedCaseInsensitiveContains("Qwen") || dev.contains("通义千问") { return "通义千问" }
            if dev.localizedCaseInsensitiveContains("DeepSeek") { return "DeepSeek" }
            if dev.localizedCaseInsensitiveContains("Llama") || dev.localizedCaseInsensitiveContains("Meta") { return "Meta Llama" }
            if dev.localizedCaseInsensitiveContains("Gemma") || dev.localizedCaseInsensitiveContains("Google") { return "Google Gemma" }
            return dev
        }
        let lower = artifact.displayName.lowercased()
        if lower.hasPrefix("qwen") { return "通义千问" }
        if lower.hasPrefix("deepseek") { return "DeepSeek" }
        if lower.hasPrefix("llama") { return "Meta Llama" }
        if lower.hasPrefix("gemma") { return "Google Gemma" }
        return "设备端模型"
    }

    private var localBrandGroups: [LocalBrandGroup] {
        var buckets: [String: (title: String, models: [ModelArtifact])] = [:]
        var order: [String] = []
        for artifact in sortedLocalOptions {
            let title = localBrandTitle(for: artifact)
            let key = "local:" + title
            if buckets[key] == nil {
                buckets[key] = (title, [])
                order.append(key)
            }
            buckets[key]?.models.append(artifact)
        }
        return order.compactMap { key in
            guard let entry = buckets[key] else { return nil }
            return LocalBrandGroup(id: key, title: entry.title, models: entry.models)
        }
    }

    private var cloudBrandGroups: [CloudBrandGroup] {
        var buckets: [String: (title: String, models: [GatewayCloudModel])] = [:]
        var order: [String] = []
        for cloud in cloudModels {
            let parts = cloud.id.split(separator: ":", maxSplits: 1).map(String.init)
            let key: String
            let title: String
            if parts.count == 2, let provider = DomesticProvider(rawValue: parts[0]) {
                key = provider.rawValue
                title = provider.name
            } else if let prefix = cloud.name.components(separatedBy: " · ").first, cloud.name.contains(" · ") {
                key = prefix
                title = prefix
            } else {
                key = "other"
                title = "其他"
            }
            if buckets[key] == nil {
                buckets[key] = (title, [])
                order.append(key)
            }
            buckets[key]?.models.append(cloud)
        }
        let providerOrder = DomesticProvider.allCases.map(\.rawValue)
        order.sort { a, b in
            let ia = providerOrder.firstIndex(of: a) ?? Int.max
            let ib = providerOrder.firstIndex(of: b) ?? Int.max
            return ia < ib
        }
        return order.compactMap { key in
            guard let entry = buckets[key] else { return nil }
            return CloudBrandGroup(id: key, title: entry.title, models: entry.models)
        }
    }

    private func shortCloudName(_ cloud: GatewayCloudModel, brandTitle: String) -> String {
        let prefix = brandTitle + " · "
        if cloud.name.hasPrefix(prefix) {
            return String(cloud.name.dropFirst(prefix.count))
        }
        return cloud.name
    }

    private let modelCards = ModelCenterCatalog.cards()
    private var cloudModels: [GatewayCloudModel] { models.cloudModels }

    private var switchingLocked: Bool {
        if models.localSwitchBlocked { return true }
        switch models.state {
        case .downloading, .verifying: return true
        default: return false
        }
    }

    private func isLocalInstalled(_ artifact: ModelArtifact) -> Bool {
        if modelCenter.installedIds.contains(artifact.id) { return true }
        if models.selected.id == artifact.id {
            switch models.state {
            case .ready, .loading: return true
            default: break
            }
        }
        return false
    }

    private var sortedLocalOptions: [ModelArtifact] {
        models.options.sorted { a, b in
            let ia = isLocalInstalled(a), ib = isLocalInstalled(b)
            if ia != ib { return ia }
            return a.totalBytes > b.totalBytes
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("切换模型").font(.title3.weight(.semibold))
                Text("选择此对话使用的模型").font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("本地模型")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 12)
                        VStack(spacing: 6) {
                            ForEach(localBrandGroups) { group in
                                let isExpanded = expandedBrands.contains(group.id)
                                let hasSelected = !models.usesCloud && !models.usesImageModel && !models.usesVideoModel
                                    && group.models.contains(where: { $0.id == models.selected.id && isLocalInstalled($0) })
                                VStack(spacing: 0) {
                                    brandHeader(id: group.id, title: group.title, count: group.models.count, isExpanded: isExpanded, hasSelected: hasSelected)
                                    disclosureRows(isExpanded: isExpanded) {
                                        ForEach(group.models) { artifact in
                                            localModelRow(artifact)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("云端模型")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 12)
                        if cloudBrandGroups.isEmpty {
                            Text("在我的 iTalk → API Key 与服务商中添加模型。")
                                .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12)
                        } else {
                            VStack(spacing: 6) {
                                ForEach(cloudBrandGroups) { group in
                                    let isExpanded = expandedBrands.contains(group.id)
                                    let hasSelected = models.usesCloud && !models.usesImageModel && !models.usesVideoModel
                                        && group.models.contains(where: { $0.id == models.selectedCloudId })
                                    VStack(spacing: 0) {
                                        brandHeader(id: group.id, title: group.title, count: group.models.count, isExpanded: isExpanded, hasSelected: hasSelected)
                                        disclosureRows(isExpanded: isExpanded) {
                                            ForEach(group.models) { cloud in
                                                cloudModelRow(cloud, displayName: shortCloudName(cloud, brandTitle: group.title))
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if models.imageModelAvailable { VStack(alignment: .leading, spacing: 4) {
                        Text("图像模型")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 12)
                        VStack(spacing: 2) {
                            ForEach(models.availableImageModels) { imageModel in
                                imageModelRow(imageModel)
                            }
                        }
                    } }
                    if models.videoModelAvailable { VStack(alignment: .leading, spacing: 4) {
                        Text("视频模型")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 12)
                        VStack(spacing: 2) {
                            ForEach(models.availableVideoModels) { videoModel in
                                videoModelRow(videoModel)
                            }
                        }
                    } }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
        }
        .padding(.horizontal, 20)
        .padding(.top, 28)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            guard !didInitBrands else { return }
            didInitBrands = true
            if models.usesCloud, let selectedId = models.selectedCloudId,
               let activeGroup = cloudBrandGroups.first(where: { g in g.models.contains(where: { $0.id == selectedId }) }) {
                expandedBrands.insert(activeGroup.id)
            } else if !models.usesCloud && !models.usesImageModel && !models.usesVideoModel,
                      let activeLocal = localBrandGroups.first(where: { g in g.models.contains(where: { $0.id == models.selected.id }) }) {
                expandedBrands.insert(activeLocal.id)
            } else {
                if let firstLocal = localBrandGroups.first { expandedBrands.insert(firstLocal.id) }
                if let firstCloud = cloudBrandGroups.first { expandedBrands.insert(firstCloud.id) }
            }
        }
        .task { await modelCenter.refresh() }
    }

    private func disclosureRows<Content: View>(isExpanded: Bool, @ViewBuilder content: () -> Content) -> some View {
        ModelPickerDisclosureLayout(progress: isExpanded ? 1 : 0) {
            VStack(spacing: 2) { content() }
                .padding(.leading, 12)
                .padding(.top, 4)
                .padding(.bottom, 4)
        }
        .clipped()
        .allowsHitTesting(isExpanded)
        .accessibilityHidden(!isExpanded)
    }

    private func brandHeader(id: String, title: String, count: Int, isExpanded: Bool, hasSelected: Bool) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                if expandedBrands.contains(id) { expandedBrands.remove(id) } else { expandedBrands.insert(id) }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 14)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                if hasSelected {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 6, height: 6)
                        .opacity(isExpanded ? 0 : 1)
                }
                Spacer(minLength: 4)
                Text("\(count) 个")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("modelPicker.brand.\(id)")
    }

    private func localModelRow(_ artifact: ModelArtifact) -> some View {
        let installed = isLocalInstalled(artifact)
        let selected = !models.usesCloud && !models.usesImageModel && !models.usesVideoModel && models.selected.id == artifact.id && installed
        let card = modelCards.first { $0.id == artifact.id }
        let capabilities = ["文本", "工具"] + ((card?.advertised.contains(.vision) == true) ? ["图片"] : [])
        let canPick = installed && (selected || !switchingLocked)
        return Button {
            guard canPick else { return }
            if models.usesVideoModel { models.setUsesVideoModel(false) }
            if models.usesImageModel { models.setUsesImageModel(false) }
            if models.usesCloud { models.setUsesCloud(false) }
            models.select(artifact)
            dismiss()
        } label: {
            modelCapsule(
                name: artifact.displayName,
                capabilities: capabilities,
                price: installed ? "本地运行" : "未下载",
                selected: selected,
                enabled: installed
            )
        }
        .buttonStyle(.plain)
        .disabled(!canPick)
        .accessibilityIdentifier("modelPicker.local.\(artifact.id)")
        .accessibilityLabel("\(artifact.displayName)，\(capabilities.joined(separator: "、"))，\(installed ? "本地运行" : "未下载")\(selected ? "，当前模型" : "")")
    }

    private func cloudModelRow(_ cloud: GatewayCloudModel, displayName: String? = nil) -> some View {
        let available = cloud.available && models.cloudAvailable
        let selected = models.usesCloud && !models.usesImageModel && !models.usesVideoModel && models.selectedCloudId == cloud.id
        let capabilities = ["文本", "工具"] + (cloud.supportsImages ? ["图片"] : [])
        let price = available ? "使用个人 API Key" : "暂不可用"
        return Button {
            guard available, !switchingLocked else { return }
            models.selectCloud(cloud)
            if models.usesCloud && models.selectedCloudId == cloud.id { dismiss() }
        } label: {
            modelCapsule(
                name: displayName ?? cloud.name,
                capabilities: capabilities,
                price: price,
                selected: selected,
                enabled: available
            )
        }
        .buttonStyle(.plain)
        .disabled(!selected && (!available || switchingLocked))
        .accessibilityIdentifier("modelPicker.cloud.\(cloud.id)")
        .accessibilityLabel("\(cloud.name)，\(capabilities.joined(separator: "、"))，\(price)\(selected ? "，当前模型" : "")")
    }

    private func imageModelRow(_ imageModel: ImageModelDescriptor) -> some View {
        let available = models.imageModelAvailable
        let selected = models.usesImageModel && models.selectedImageModelId == imageModel.id
        let capabilities = imageModel.supportsEditing ? ["文生图", "图生图"] : ["文生图"]
        let price = available ? imageModel.providerLabel : "服务暂未开放"
        return Button {
            guard available, !switchingLocked else { return }
            models.selectImageModel(imageModel, activateForChat: true)
            dismiss()
        } label: {
            modelCapsule(
                name: imageModel.displayName,
                capabilities: capabilities,
                price: price,
                selected: selected,
                enabled: available
            )
        }
        .buttonStyle(.plain)
        .disabled(!selected && (!available || switchingLocked))
        .accessibilityIdentifier("modelPicker.image.\(imageModel.id)")
    }

    private func videoModelRow(_ videoModel: VideoModelDescriptor) -> some View {
        let available = models.videoModelAvailable
        let selected = models.usesVideoModel && models.selectedVideoModelId == videoModel.id
        let capabilities = ["文生视频"]
            + (videoModel.supportsImageToVideo ? ["图生视频"] : [])
            + (videoModel.supportsAudio ? ["音效"] : [])
        let price = available ? "\(videoModel.providerLabel) · \(videoModel.priceLabel)" : "未配置 Key"
        return Button {
            guard available, !switchingLocked else { return }
            models.selectVideoModel(videoModel, activateForChat: true)
            dismiss()
        } label: {
            modelCapsule(
                name: videoModel.displayName,
                capabilities: capabilities,
                price: price,
                selected: selected,
                enabled: available
            )
        }
        .buttonStyle(.plain)
        .disabled(!selected && (!available || switchingLocked))
        .accessibilityIdentifier("modelPicker.video.\(videoModel.id)")
    }

    private func modelCapsule(name: String, capabilities: [String], price: String, selected: Bool, enabled: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(name).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .opacity(selected ? 1 : 0)
                    .accessibilityHidden(true)
            }
            HStack(spacing: 6) {
                ForEach(capabilities, id: \.self) { capability in
                    Label(capability, systemImage: capabilitySymbol(capability))
                        .font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.05), in: .capsule)
                }
                Spacer(minLength: 4)
                Text(price).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.75)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(enabled ? 1 : 0.42)
        .background(selectedRowTint.opacity(selected ? 1 : 0), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func capabilitySymbol(_ capability: String) -> String {
        switch capability {
        case "文本": "text.alignleft"
        case "工具": "wrench.and.screwdriver"
        case "图片": "photo"
        case "文生图": "sparkles"
        case "图生图": "photo.on.rectangle.angled"
        case "文生视频": "film"
        case "图生视频": "video.badge.plus"
        case "音效": "speaker.wave.2"
        default: "checkmark"
        }
    }

    private var selectedRowTint: Color {
        Color.accentColor.opacity(colorScheme == .dark ? 0.13 : 0.07)
    }
}

struct ConversationRow: View, Equatable {
    let turn: ConversationTurn
    var canRead = true
    var edit: (String, [ImageAttachment]) -> Void = { _, _ in }
    var read: (String) -> Void = { _ in }
    var selectionChanged: (String, Bool) -> Void = { _, _ in }
    /// Claude hook: reasoning + execution trace of this turn from AgentPlatform.traces (nil for plain chat).
    var trace: AgentTrace?
    var activeImageJob: ActiveImageJob? = nil
    /// Generated images bound to this turn (ensures display even if a small text model omits the markdown fence).
    var generatedImages: [GeneratedImageRecord] = []
    /// Live video generation job for this turn.
    var activeVideoJob: ActiveVideoJob? = nil
    /// Generated videos bound to this turn.
    var generatedVideos: [GeneratedVideoRecord] = []
    /// Re-asks the same question (failed, stopped or finished turns). nil hides the control.
    var retry: (() -> Void)?
    @Environment(\.imageEditHandler) private var imageEditHandler
    @Environment(MemoryCenter.self) private var memoryCenter
    @State private var showsMemoryDetails = false

    private var memoryReceipt: String? {
        if let step = trace?.steps.last(where: { $0.state == .succeeded && $0.facts.contains { $0.label == "__card" && $0.value == "memory_receipt" } }) { return step.facts.first(where: { $0.label == "label" })?.value ?? "已更新记忆" }
        return memoryCenter.chatReceipts[turn.id]
    }

    private func attachmentZoomId(_ image: ImageAttachment) -> String {
        "attachment.\(image.id.uuidString)"
    }

    private func openAttachmentViewer(_ item: ImageAttachment) {
        guard let uiImage = ChatAttachmentBitmap.cached(item.id) ?? UIImage(data: item.data) else { return }
        let editAction: (@MainActor () -> Void)?
        if let handler = imageEditHandler, handler.canSubmit {
            let editor = ImageEditorItem(image: uiImage) { handler.submit($0) }
            editAction = { ImageViewerPresenter.shared.editing = editor }
        } else {
            editAction = nil
        }
        ImageViewerPresenter.shared.open(
            ImageViewerItem(
                id: attachmentZoomId(item),
                image: uiImage,
                cornerRadius: 18,
                onEdit: editAction
            )
        )
    }

    private func openAttachmentEditor(_ item: ImageAttachment) {
        guard let uiImage = UIImage(data: item.data), let handler = imageEditHandler, handler.canSubmit else { return }
        ImageViewerPresenter.shared.editing = ImageEditorItem(image: uiImage) { handler.submit($0) }
    }

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.turn.id == b.turn.id && a.turn.question == b.turn.question && a.turn.answer == b.turn.answer && a.trace == b.trace
            && a.turn.state == b.turn.state && a.turn.failure == b.turn.failure
            && a.turn.images.map(\.id) == b.turn.images.map(\.id) && a.canRead == b.canRead
            && a.activeImageJob == b.activeImageJob && a.generatedImages == b.generatedImages
            && a.activeVideoJob == b.activeVideoJob && a.generatedVideos == b.generatedVideos
    }

    // IT-1224-ORDER (ReplyLayout.swift). Only accepted blocks can resolve
    // media. Keep placement syntax out of transient previews.
    private var provisionalAnswer: String? {
        guard turn.state == .pending, turn.answer.isEmpty, let preview = trace?.chatPreview else { return nil }
        return ReplyLayout.interfaceDraft(preview)
    }
    // IT-1224-TEXT (AssistantCore/Conversation.swift). Copy and read actions
    // use the same presentation as the visible reply, without editing the turn.
    private var archivedStop: (trace: AgentTrace, answer: String)? {
        turn.state == .complete ? trace?.legacyConnectionDisplay(for: turn.answer) : nil
    }
    private var writingAnswer: Bool {
        trace?.presentsAnswer(hasReply: !turn.answer.isEmpty, completed: turn.state == .complete) == true
    }

    private func retryForMediaOnly(_ prose: String) -> (@MainActor () -> Void)? {
        guard turn.state != .pending, let action = retry, prose.isEmpty,
              !generatedImages.isEmpty || !generatedVideos.isEmpty
              || turn.answer.contains("italk-image") || turn.answer.contains("italk-video") else { return nil }
        return { action() }
    }

    @ViewBuilder private func embedded(_ item: ReplyAttachment, source: String) -> some View {
        switch item.kind {
        case .screenshot:
            RemoteReplyResults(turnId: turn.id, inlineID: item.id)
        case .card:
            if let step = trace?.steps.first(where: { $0.id == item.id }),
               !step.belongsInHistoryOnly(hasReply: true),
               !step.facts.contains(where: { $0.label == "__card" && $0.value == "music" }) || step.id == trace?.latestMusicCardStepID {
                NativeToolResultCard(title: step.displayTitle, symbol: step.symbol, summary: step.summary, facts: step.facts)
            }
        case .image:
            if let record = generatedImages.first(where: { $0.id == item.id }) {
                GeneratedImageCardView(record: record)
            } else {
                GeneratedImageFenceView(source: source)
            }
        case .video:
            if let record = generatedVideos.first(where: { $0.id == item.id }) {
                GeneratedVideoCardView(record: record)
            } else {
                GeneratedVideoFenceView(source: source)
            }
        }
    }

    @ViewBuilder private func orderedAnswer(_ layout: ReplyLayout, imageRetryAction: (@MainActor () -> Void)?) -> some View {
        VStack(alignment: .leading, spacing: MarkdownStyle.blockSpacing) {
            ForEach(Array(layout.parts.enumerated()), id: \.offset) { index, part in
                switch part {
                case .markdown(let content):
                    MarkdownAnswerView(text: content, streaming: turn.state == .pending && index == layout.parts.count - 1,
                                       showsStreamingCaret: false)
                        .equatable()
                case .attachment(let item, let source):
                    embedded(item, source: source).id(item)
                }
            }
        }
        .environment(\.imageCardRetry, imageRetryAction)
        // IT-1225-GALLERY (VideoGuidance.swift). Keep the answer identifier on the group, not its interactive children.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("message.answer.\(turn.id)")
    }

    var body: some View {
        // IT1225-TRACE (RareAIComponents.swift). Resolve a historical fallback
        // once per row. Parse copy/read prose only when actions become available.
        let archive = archivedStop
        // IT-1225-PULSE. Trim provider separators while retaining indentation and interior breaks.
        let committedAnswer = (archive?.answer ?? turn.answer).trimmingCharacters(in: .newlines)
        let layout = ReplyLayout(committedAnswer)
        let proseAnswer = turn.state == .pending ? "" : MarkdownBlock.stripImageFences(committedAnswer)
        let imageRetryAction = retryForMediaOnly(proseAnswer)
        let preview = provisionalAnswer
        let visibleAnswer = preview ?? committedAnswer
        let unembeddedGeneratedImages = generatedImages.filter { !layout.placed.contains(.init(kind: .image, id: $0.id)) }
        let unembeddedGeneratedVideos = generatedVideos.filter { !layout.placed.contains(.init(kind: .video, id: $0.id)) }
        let hasActivity = trace?.hasActivityHistory == true
        VStack(alignment: .leading, spacing: hasActivity ? 6 : 14) {
            HStack {
                Spacer(minLength: 48)
                VStack(alignment: .trailing, spacing: 8) {
                    ForEach(turn.images) { image in
                        AttachmentImage(attachment: image).frame(maxWidth: 230).clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .imageHeroSource(id: attachmentZoomId(image))
                            .accessibilityIdentifier("message.image.\(image.id)")
                            .onTapGesture { openAttachmentViewer(image) }
                            .contextMenu {
                                Button("全屏查看", systemImage: "arrow.up.left.and.arrow.down.right") { openAttachmentViewer(image) }
                                if imageEditHandler?.canSubmit == true {
                                    Button("AI 涂抹 / 编辑图片", systemImage: "wand.and.stars") { openAttachmentEditor(image) }
                                }
                                Button("复制图片", systemImage: "doc.on.doc") { UIPasteboard.general.image = UIImage(data: image.data) }
                                Button("编辑并重发", systemImage: "pencil") { edit(turn.question, turn.images) }
                            }
                    }
                    if !turn.question.isEmpty {
                        SelectableMessageText(text: turn.question, user: true, canRead: canRead,
                            identifier: "message.question.\(turn.id)", read: read,
                            edit: { edit($0, turn.images) }, selectionChanged: { selectionChanged("question.\(turn.id)", $0) })
                            .padding(.horizontal, 15).padding(.vertical, 10)
                            .background(UserBubbleStyle.fill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    }
                }
            }
            .padding(.bottom, hasActivity ? 4 : 0)
            if let trace, hasActivity {
                AgentTraceView(trace: archive?.trace ?? trace, turnId: turn.id, isWritingAnswer: writingAnswer,
                               hasReply: !turn.answer.isEmpty, placed: layout.placed).equatable()
            } else if turn.state == .pending && activeImageJob == nil && activeVideoJob == nil && !visibleAnswer.isEmpty {
                RareAIStatusView(kind: .writing, label: "正在回复", startedAt: turn.createdAt)
                    .accessibilityIdentifier("agent.writing")
            }
            if trace?.isEmpty != false { RemoteChatTasksView(turnId: turn.id) }
            if let activeImageJob {
                ActiveImageJobView(job: activeImageJob)
            }
            if let activeVideoJob {
                ActiveVideoJobView(job: activeVideoJob)
            }
            if !unembeddedGeneratedImages.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(unembeddedGeneratedImages) { record in
                        GeneratedImageCardView(record: record)
                    }
                }
                .environment(\.imageCardRetry, imageRetryAction)
            }
            if !unembeddedGeneratedVideos.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(unembeddedGeneratedVideos) { record in
                        GeneratedVideoCardView(record: record)
                    }
                }
                .environment(\.imageCardRetry, imageRetryAction)
            }
            if let receipt = memoryReceipt {
                Button { showsMemoryDetails = true } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "bookmark.fill").font(.caption)
                        Text(receipt).font(.footnote)
                        Image(systemName: "chevron.right").font(.caption2)
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("memory.saved.\(turn.id)")
                .popover(isPresented: $showsMemoryDetails) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("本轮记忆更新").font(.headline)
                        if let refs = memoryCenter.receiptReferences[turn.id], !refs.isEmpty {
                            ForEach(refs) { ref in
                                VStack(alignment: .leading, spacing: 5) {
                                    if let item = memoryCenter.items.first(where: { $0.id == ref.id }) {
                                        Text(ref.label + " · " + item.kind.title + (item.revision != ref.revision ? " · 后来已更新" : ""))
                                            .font(.caption).foregroundStyle(.secondary)
                                        Text(item.text).font(.body).textSelection(.enabled)
                                    } else {
                                        Text("该记忆已删除或过期").font(.subheadline).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        } else {
                            Text("旧版本未记录本轮更新的记忆 ID，可在设置的记忆列表查看当前保存内容。").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .padding(20).frame(minWidth: 230, idealWidth: 300, maxWidth: 340, alignment: .leading)
                    .presentationCompactAdaptation(.popover)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                if !layout.placed.isEmpty {
                    orderedAnswer(layout, imageRetryAction: imageRetryAction)
                } else if !visibleAnswer.isEmpty {
                    if turn.state == .pending || MarkdownBlock.needsBlocks(committedAnswer) {
                        MarkdownAnswerView(text: visibleAnswer, streaming: turn.state == .pending,
                                           provisional: preview != nil, showsStreamingCaret: false)
                            .equatable()
                            .accessibilityIdentifier("message.answer.\(turn.id)")
                            .environment(\.imageCardRetry, imageRetryAction)
                    } else {
                        SelectableMessageText(text: committedAnswer, user: false, canRead: canRead && turn.state != .pending,
                            identifier: "message.answer.\(turn.id)", read: read, edit: nil,
                            selectionChanged: { selectionChanged("answer.\(turn.id)", $0) })
                    }
                }
                RemoteReplyResults(turnId: turn.id, placed: layout.placed)
                if let failure = turn.failure {
                    TurnNotice(symbol: "exclamationmark.circle.fill", text: failure, tint: .orange, action: turn.answer.isEmpty ? retry : nil)
                        .accessibilityIdentifier("assistant.message")
                }
                if turn.state == .cancelled {
                    TurnNotice(symbol: "stop.circle.fill", text: "已停止", tint: .secondary, action: turn.answer.isEmpty ? retry : nil)
                }
                if !proseAnswer.isEmpty {
                    let answerSources = sources
                    HStack(spacing: 8) {
                        AnswerActions(text: proseAnswer, canRead: canRead, read: read, retry: retry)
                        Spacer(minLength: 0)
                        if !answerSources.isEmpty { SourcesPill(sources: answerSources) }
                    }
                }
            }
            if visibleAnswer.isEmpty, turn.failure == nil, turn.state == .pending, activeImageJob == nil, activeVideoJob == nil, unembeddedGeneratedImages.isEmpty, unembeddedGeneratedVideos.isEmpty {
                // AgentTraceView already owns the turn-level live status header (思考中 / 正在回复 / 正在调用工具)
                // whenever `trace` is non-empty. Only show the standalone ThinkingIndicator before any trace arrives,
                // or a quiet permission reminder when a step awaits user permission.
                let waitingForYou = trace?.steps.contains { $0.state == .needsPermission } ?? false
                if waitingForYou {
                    TurnNotice(symbol: "lock", text: "等待你处理上面的权限", tint: .secondary)
                } else if trace?.isEmpty ?? true {
                    ThinkingIndicator(startedAt: turn.createdAt)
                }
            }
        }
    }

    /// Every source the turn's tools actually returned, de-duplicated by URL.
    private var sources: [AgentStep.Source] {
        guard let trace else { return [] }
        var seen = Set<String>()
        return trace.steps.flatMap(\.sources).filter { seen.insert($0.url).inserted }.sorted { $0.n < $1.n }
    }
}

enum UserBubbleStyle {
    static let fill = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.12) : UIColor(white: 0, alpha: 0.055) })
}

struct TurnNotice: View {
    let symbol: String
    let text: String
    let tint: Color
    var action: (() -> Void)?

    private var isWarningOrError: Bool { tint != .secondary }

    /// Strips outer circle/triangle wrappers when rendering inside our 28pt circular ring badge.
    private var badgeSymbol: String {
        switch symbol {
        case "stop.circle.fill", "stop.circle": return "stop.fill"
        case "exclamationmark.circle.fill", "exclamationmark.circle", "exclamationmark.triangle.fill": return "exclamationmark"
        case "lock": return "lock.fill"
        default: return symbol
        }
    }

    var body: some View {
        let accent = isWarningOrError ? RareUIStyle.errorRed : RareUIStyle.slateInk
        HStack(alignment: .center, spacing: 10) {
            ZStack {
                Circle()
                    .fill(Color(uiColor: .systemBackground).opacity(0.85))
                Circle()
                    .stroke(isWarningOrError ? accent.opacity(0.35) : RareUIStyle.cardStroke, lineWidth: 1)
                Image(systemName: badgeSymbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accent)
            }
            .frame(width: 28, height: 28)

            Text(text)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(isWarningOrError ? .primary : RareUIStyle.slateInk)
                .fixedSize(horizontal: false, vertical: true)

            if let action {
                Button(action: action) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                        Text("重试")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 11)
                    .frame(height: 28)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityIdentifier("turn.retry")
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, action == nil ? 14 : 6)
        .padding(.vertical, 6)
        .frame(minHeight: 40)
        .background(RareUIStyle.pillFill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(isWarningOrError ? accent.opacity(0.28) : RareUIStyle.cardStroke, lineWidth: 0.5)
        }
    }
}

private struct ThinkingIndicator: View {
    var startedAt: Date = .now
    var body: some View {
        RareAIStatusView(kind: .thinking, label: "正在思考", startedAt: startedAt)
            .accessibilityIdentifier("agent.thinking")
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct SelectableMessageText: UIViewRepresentable {
    var text: String
    var user: Bool
    var canRead: Bool
    var identifier: String
    var read: (String) -> Void
    var edit: ((String) -> Void)?
    var selectionChanged: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false; view.isSelectable = true; view.isScrollEnabled = false
        view.backgroundColor = .clear; view.textContainerInset = .zero; view.textContainer.lineFragmentPadding = 0
        view.adjustsFontForContentSizeCategory = true; view.delegate = context.coordinator
        context.coordinator.textView = view
        let menu = UIEditMenuInteraction(delegate: context.coordinator)
        context.coordinator.menu = menu; view.addInteraction(menu)
        let press = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.selectWord(_:)))
        press.minimumPressDuration = 0.45; press.cancelsTouchesInView = false; press.delegate = context.coordinator
        view.addGestureRecognizer(press)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.required, for: .vertical)
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.updating = true
        defer { context.coordinator.updating = false }
        view.accessibilityIdentifier = identifier
        view.tintColor = .systemBlue
        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: view.traitCollection)
        if view.text != text || view.font?.pointSize != font.pointSize {
            let previous = view.selectedRange
            let paragraph = NSMutableParagraphStyle(); paragraph.lineSpacing = MarkdownStyle.lineSpacing
            view.attributedText = NSAttributedString(string: text, attributes: [
                .font: font, .foregroundColor: UIColor.label, .paragraphStyle: paragraph
            ])
            let length = (text as NSString).length, start = min(previous.location, length)
            view.selectedRange = NSRange(location: start, length: min(previous.length, length - start))
            view.invalidateIntrinsicContentSize()
        }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView view: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        let content = view.attributedText ?? NSAttributedString(string: "")
        let rect = content.boundingRect(with: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        // Assistant wrapping uses one stable column throughout a stream.
        let fittingWidth = user ? min(width, max(1, ceil(rect.width) + 2)) : width
        let size = view.sizeThatFits(CGSize(width: fittingWidth, height: CGFloat.greatestFiniteMagnitude))
        return CGSize(width: fittingWidth, height: ceil(size.height) + 1)
    }
    @MainActor final class Coordinator: NSObject, UITextViewDelegate, @MainActor UIEditMenuInteractionDelegate, UIGestureRecognizerDelegate {
        var parent: SelectableMessageText
        var updating = false
        weak var textView: UITextView?
        var menu: UIEditMenuInteraction?
        init(_ parent: SelectableMessageText) { self.parent = parent }
        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !updating else { return }
            let selected = textView.selectedRange.length > 0
            parent.selectionChanged(selected)
        }
        @objc func selectWord(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began, let view = textView else { return }
            view.becomeFirstResponder()
            let point = gesture.location(in: view)
            if let position = view.closestPosition(to: point),
               let range = view.tokenizer.rangeEnclosingPosition(position, with: .word,
                    inDirection: UITextDirection(rawValue: UITextStorageDirection.forward.rawValue)) {
                view.selectedTextRange = range
            } else { view.selectAll(nil) }
            parent.selectionChanged(true)
            menu?.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point))
        }
        func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                                 suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard let view = textView else { return nil }
            return textView(view, editMenuForTextIn: view.selectedRange, suggestedActions: suggestedActions)
        }
        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            let full = parent.text as NSString
            let valid = range.location != NSNotFound && range.location <= full.length && range.length <= full.length - range.location
            let selected = valid && range.length > 0 ? full.substring(with: range) : parent.text
            var extra: [UIMenuElement] = [
                UIAction(title: "复制全部", image: UIImage(systemName: "doc.on.doc")) { _ in UIPasteboard.general.string = self.parent.text },
                UIAction(title: "朗读全文", image: UIImage(systemName: "speaker.wave.2"),
                         attributes: parent.canRead ? [] : [.disabled]) { _ in self.parent.read(self.parent.text) }
            ]
            if valid && range.length > 0 {
                extra.append(UIAction(title: "朗读所选文字", image: UIImage(systemName: "speaker.wave.1"),
                    attributes: parent.canRead ? [] : [.disabled]) { _ in self.parent.read(selected) })
            }
            if let edit = parent.edit {
                extra.append(UIAction(title: "编辑并重发", image: UIImage(systemName: "pencil")) { _ in edit(self.parent.text) })
                if valid && range.length > 0 {
                    extra.append(UIAction(title: "剪切到输入框", image: UIImage(systemName: "scissors")) { _ in
                        UIPasteboard.general.string = selected
                        edit(full.replacingCharacters(in: range, with: ""))
                    })
                }
            }
            return UIMenu(children: [UIMenu(options: .displayInline, children: extra)] + suggestedActions)
        }
    }
}
// IT1225-MOTION (AssistantView.swift). The row, hero and pager share a bounded,
// decoded bitmap. Original attachment data stays available for sharing and editing.
@MainActor enum ChatAttachmentBitmap {
    private static let images: NSCache<NSUUID, UIImage> = {
        let cache = NSCache<NSUUID, UIImage>()
        cache.totalCostLimit = 32 * 1024 * 1024
        cache.countLimit = 24
        return cache
    }()
    static func cached(_ id: UUID) -> UIImage? { images.object(forKey: id as NSUUID) }
    static func load(_ id: UUID, data: Data) async -> UIImage? {
        if let existing = cached(id) { return existing }
        guard !Task.isCancelled, let source = UIImage(data: data) else { return nil }
        let image = await source.byPreparingForDisplay() ?? source
        guard !Task.isCancelled else { return nil }
        if let cg = image.cgImage {
            images.setObject(image, forKey: id as NSUUID, cost: cg.bytesPerRow * cg.height)
        }
        return image
    }
}

struct AttachmentImage: View {
    let attachment: ImageAttachment
    @State private var image: UIImage?
    private var aspect: CGFloat {
        if let image = image ?? ChatAttachmentBitmap.cached(attachment.id), image.size.height > 0 {
            return image.size.width / image.size.height
        }
        guard let source = CGImageSourceCreateWithData(attachment.data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber, height.doubleValue > 0 else { return 1 }
        return width.doubleValue / height.doubleValue
    }
    var body: some View {
        Group { if let image { Image(uiImage: image).resizable() } else { Rectangle().fill(.quaternary) } }
            .aspectRatio(aspect, contentMode: .fit)
            .task(id: attachment.id) {
                if let decoded = await ChatAttachmentBitmap.load(attachment.id, data: attachment.data), !Task.isCancelled {
                    image = decoded
                }
            }.accessibilityLabel("所选图片")
    }
}
enum PhotoPreparation {
    // IT1225-PHOTOS. Preserve small print in tall screenshots when it fits the
    // transport budget. Prepare away from the scrolling and camera surfaces.
    nonisolated static func prepare(_ data: Data) async throws -> ImageAttachment {
        try Task.checkCancellation()
        guard data.count <= 30_000_000, let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw AppFailure.message("图片太大或格式不支持，请选择另一张图片。")
        }
        for (edge, quality) in [(2048, 0.84), (1600, 0.78), (1280, 0.72), (1024, 0.65)] {
            try Task.checkCancellation()
            let jpeg = autoreleasepool { () -> Data? in
                guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: edge,
                    kCGImageSourceCreateThumbnailWithTransform: true
                ] as CFDictionary) else { return nil }
                return UIImage(cgImage: thumbnail).jpegData(compressionQuality: CGFloat(quality))
            }
            if let jpeg, jpeg.count <= 900_000 { return ImageAttachment(data: jpeg) }
        }
        throw AppFailure.message("图片太大或格式不支持，请选择另一张图片。")
    }
}
enum HoldDestination: String { case send, edit, cancel
    static func at(vertical translation: CGFloat) -> Self {
        translation <= -180 ? .cancel : translation <= -75 ? .edit : .send
    }
}

struct HoldToTalkButton: View {
    var phase: VoicePhase
    var level: Double
    var showsControl = true
    var editZone = CGRect.zero
    var cancelZone = CGRect.zero
    var onStart: () -> Void
    var onRelease: (HoldDestination) -> Void
    var onCancel: () -> Void
    var onInteraction: (Bool, HoldDestination) -> Void = { _, _ in }
    @State private var active = false
    @State private var destination = HoldDestination.send
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        HStack(spacing: 9) {
            if active {
                Image(systemName: destination == .cancel ? "xmark" : "mic.fill").font(.system(size: 18))
                Text("松开发送").font(.subheadline.weight(.medium)).lineLimit(2)
            } else { Label("按住说话", systemImage: "mic.fill").font(.body.weight(.medium)) }
        }.frame(maxWidth: .infinity, minHeight: 48).contentShape(Capsule())
            .glassEffect(active || !showsControl ? .identity : .regular.interactive(), in: .capsule)
            .opacity(showsControl ? 1 : 0)
            .scaleEffect(active ? 1.02 : 1)
            .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: active)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: level)
            .onChange(of: active) { _, value in if value { AppFeedback.medium() } }
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    if !active { active = true; destination = .send; onInteraction(true, .send); HoldTalkTrace.touchDown(); HoldTalkTrace.recordingVisible(); DispatchQueue.main.async { onStart() } }
                    let next = HoldZones.destination(at: value.location, cancel: cancelZone, edit: editZone, translation: value.translation)
                    if next != destination { destination = next; AppFeedback.medium() }
                    onInteraction(true, destination)
                }
                .onEnded { _ in finish(destination) })
            .onChange(of: scenePhase) { _, phase in if phase != .active, active { finish(.cancel) } }
            .onDisappear { if active { finish(.cancel) } }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(active ? "结束并发送" : "按住说话，松开发送，上滑编辑，再上滑取消").accessibilityAddTraits(.isButton)
            .accessibilityAction {
                if active { finish(.send) }
                else { active = true; destination = .send; onInteraction(true, .send); onStart() }
            }
            .accessibilityAction(named: "结束并编辑") { if active { finish(.edit) } }
            .accessibilityAction(named: "取消录音") { if active { finish(.cancel) } }
            .accessibilityIdentifier("assistant.holdToTalk")
    }
    private func finish(_ result: HoldDestination) {
        guard active else { return }
        active = false; onInteraction(false, result)
        if result == .cancel { onCancel() } else { onRelease(result) }
    }
}

struct HoldRecordingOverlay: View {
    let destination: HoldDestination
    let transcript: String
    /// True once the session reports `.listening`; before that the microphone is not capturing yet and the text says so.
    var ready = true
    var frameChanged: (HoldDestination, CGRect) -> Void = { _, _ in }
    // Reserve three semantic text lines so live recognition cannot move either target.
    @ScaledMetric(relativeTo: .body) private var transcriptHeight = 72.0

    var body: some View {
        VStack(spacing: 14) {
            zone("取消", icon: "xmark", target: .cancel)
            Text(transcript.isEmpty ? (ready ? "正在听…" : "正在准备麦克风…") : transcript)
                .font(.title3.weight(.medium))
                .foregroundStyle(transcript.isEmpty ? .secondary : .primary)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .frame(height: transcriptHeight)
                .frame(maxWidth: 320)
                .accessibilityIdentifier("composer.recording.transcript")
            zone("编辑", icon: "pencil", target: .edit)
            Text(destination == .cancel ? "松开取消" : destination == .edit ? "松开编辑" : "松开发送")
                .font(.caption.weight(.medium))
                .foregroundStyle(destination == .cancel ? Color.red : .secondary)
                .frame(height: 48)
                .accessibilityIdentifier("composer.recording.status")
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }
    private func zone(_ title: String, icon: String, target: HoldDestination) -> some View {
        Label(title, systemImage: icon).font(.subheadline.weight(.medium))
            .padding(.horizontal, 22).frame(minWidth: 104, minHeight: 44)
            .foregroundStyle(target == .cancel ? Color.red : Color.primary)
            .glassEffect(.regular.tint(target == .cancel ? .red.opacity(destination == target ? 0.16 : 0.06) : destination == target ? .accentColor.opacity(0.12) : .clear), in: .capsule)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frameChanged(target, $0) }
            .scaleEffect(destination == target ? 1.03 : 1)
            .animation(.easeOut(duration: 0.16), value: destination)
            .accessibilityElement(children: .ignore).accessibilityLabel(title)
            .accessibilityIdentifier("composer.recording.\(target.rawValue)")
    }
}
