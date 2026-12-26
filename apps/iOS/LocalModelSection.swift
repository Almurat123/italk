import SwiftUI
import AssistantCore
import Charts
import AgentRuntime
import UniformTypeIdentifiers

struct ModelCenterView: View {
    @AppStorage(CallCatalog.speechKey) private var readout = ""
    @AppStorage(CallCatalog.liveKey) private var live = CallCatalog.defaultLive
    @AppStorage(NeuralVoiceCenter.voiceKey) private var voiceId = "melo-zh-en"
    @Environment(LocalModelCenter.self) private var center
    @State private var importingModel=false
    @State private var importMessage:String?
    private let cards = ModelCenterCatalog.cards().filter { $0.id != "italk-cloud" }

    private func routeRow(_ title: String, _ symbol: String, detail: String) -> some View {
        HStack(spacing: 12) {
            SettingsGlyph(symbol: symbol)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body).foregroundStyle(.primary)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.padding(.vertical, 3)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(title).accessibilityValue(detail)
    }

    private func summary(_ key: String, in catalog: [CloudAudioModel]) -> String {
        guard let choice = CallCatalog.resolve(key, in: catalog) else { return "需要重新选择" }
        return choice.model.issue(center) == nil ? choice.title : choice.title + " · 待配置"
    }

    var body: some View {
        List {
            Section {
                NavigationLink { DomesticProvidersView() } label: {
                    SettingsRow("API Key 与服务商", "key", detail: "管理连接")
                }.accessibilityIdentifier("models.providers")
                NavigationLink {
                    ModelListPage(title: "本地对话模型", cards: cards, empty: "没有可用的本地模型。")
                } label: { SettingsRow("本地对话", "iphone", detail: "下载与管理模型") }
                    .accessibilityIdentifier("models.local")
                NavigationLink { VisionModelSettingsView() } label: {
                    SettingsRow("图片理解", "eye", value: center.visionUsesMac ? "电脑本地" : center.visionUsesCloud ? "云端" : "本地")
                }.accessibilityIdentifier("models.vision")
            }
            Section("语音与视频") {
                NavigationLink { VoiceSettingsView() } label: {
                    routeRow("语音与音色", "waveform", detail: readout.isEmpty ?
                        "设备朗读 · " + NeuralVoiceCenter.displayName(for: voiceId) : summary(readout, in: CallCatalog.readout))
                }.accessibilityIdentifier("models.voice")
                NavigationLink { LiveModelSettingsView() } label: {
                    routeRow("实时语音与视频 · Live", "waveform.circle", detail: summary(live, in: CallCatalog.live))
                }.accessibilityIdentifier("models.live")
                NavigationLink { VideoFrameSettingsView() } label: {
                    routeRow("视频理解", "video", detail: center.videoSummary)
                }.accessibilityIdentifier("models.videoFrames")
            }
            Section {
                Button {importingModel=true} label:{
                    SettingsRow("导入本地模型", "folder.badge.plus", detail: "选择文件夹")
                }.disabled(center.externalImportBlocked)
                if center.externalImportBusy{ProgressView("正在校验并导入模型…")}
            } footer:{Text("仅导入当前设备支持且校验匹配的模型。原始文件不会删除。")}
        }
        .listStyle(.insetGrouped)
        .navigationTitle("模型中心").navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented:$importingModel,allowedContentTypes:[.folder]){result in
            Task {
                do{importMessage=try await center.importExternalModel(result.get())}
                catch{importMessage="导入未完成：\(error.localizedDescription)"}
            }
        }
        .alert("模型导入",isPresented:Binding(get:{importMessage != nil},set:{if !$0{importMessage=nil}})){
            Button("好",role:.cancel){importMessage=nil}
        } message:{Text(importMessage ?? "")}
    }
}

/// Shared one-line model-list geometry and fixed icon column.
private struct CatalogModelLabel: View {
    let symbol: String
    let name: String
    let detail: String
    var body: some View {
        SettingsRow(name,symbol,detail:detail)

    }
}

/// Compact documentation disclosure shared by the local, vision and voice
/// model catalogs. Opening it never selects, downloads or invokes a model.
struct ModelInfoPanel: View {
    let summary: String
    var officialURL: URL? = nil
    var artifactURL: URL? = nil
    var documentTitle: String = "官方模型介绍"
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(summary).font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let officialURL {
                Link(destination: officialURL) {
                    Text(documentTitle)
                        .font(.footnote.weight(.medium)).foregroundStyle(Color(uiColor: .systemBlue))
                }.buttonStyle(.plain)
            }
            if let artifactURL, artifactURL != officialURL {
                Link(destination: artifactURL) {
                    Text("当前下载版本说明")
                        .font(.footnote.weight(.medium)).foregroundStyle(Color(uiColor: .systemBlue))
                }.buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 44)
        .padding(.vertical, 4)
        .tint(Color(uiColor: .systemBlue))
    }
}

enum ModelDocumentation {
    static func official(_ id: String) -> URL? {
        let repo: String
        switch id {
        case "qwen3.5-2b-4bit": repo = "Qwen/Qwen3.5-2B"
        case "qwen3.5-0.8b-4bit": repo = "Qwen/Qwen3.5-0.8B"
        case "visionpsy2-850m-4bit": repo = "qvac/VisionPsy2-850M"
        case "lfm2.5-vl-450m-4bit": repo = "LiquidAI/LFM2.5-VL-450M-MLX-4bit"
        case "qwen3-vl-2b-4bit": repo = "Qwen/Qwen3-VL-2B-Instruct"
        default: return nil
        }
        return URL(string: "https://huggingface.co/" + repo)
    }
    static func artifact(_ artifact: ModelArtifact?) -> URL? {
        for source in artifact?.sources ?? [] {
            if case .huggingFace(let host, let repo, _) = source.layout, host == "huggingface.co" {
                return URL(string: "https://huggingface.co/" + repo)
            }
        }
        return nil
    }
    static func summary(_ id: String, vision: Bool = false) -> String {
        switch id {
        case "qwen3.5-2b-4bit":
            return vision ? "通用多模态模型，可用于照片和截图理解。与本地对话共享已下载权重，视觉用途需要单独选择。" : "20 亿参数通用模型，适合日常对话、中文问答、简单推理和工具调用。相比 0.8B 更适合复杂请求，但占用更多内存。"
        case "qwen3.5-0.8b-4bit":
            return vision ? "轻量通用多模态模型，适合资源较紧张的设备。与本地对话共享权重，复杂图像任务的准确性需实际验证。" : "8 亿参数轻量模型，适合简单问答和低内存设备。复杂推理及工具调用的可靠性有限。"
        case "visionpsy2-850m-4bit": return "视觉专项模型，面向文档、图表及场景理解。当前为社区 MLX 转换版本，真机效果仍需验证。"
        case "lfm2.5-vl-450m-4bit": return "轻量视觉语言模型，适合低资源设备上的图片内容理解。当前使用 MLX 4-bit 版本，实际识别能力需真机验证。"
        case "qwen3-vl-2b-4bit": return "通义千问视觉语言模型，面向截图、图表、文字识别及视觉问答。当前使用社区 4-bit 转换版，真机效果仍需验证。"
        case "vits-melo-tts-zh-en": return "中英双语语音合成引擎。在设备 CPU 上离线运行，支持流式朗读；适合日常语音对话。"
        case ModelCatalog.customVoice17ID: return "Qwen3-TTS 1.7B CustomVoice，RumiLabs 4 位量化版。手机本地生成中文语音，支持三种声线和自然语言语气控制。只改变朗读，不切换对话模型。"
        case "vits-zh-ll": return "中文多音色语音合成引擎，提供五种中文声线。下载后在设备 CPU 上离线使用。"
        default: return "模型能力与实际表现取决于当前版本和设备。"
        }
    }
    static func provider(_ id: String) -> URL? {
        switch id.split(separator: ":", maxSplits: 1).first.map(String.init) {
        case "deepseek": return URL(string: "https://api-docs.deepseek.com/zh-cn/")
        case "dashscope": return URL(string: "https://help.aliyun.com/zh/model-studio/")
        case "zhipu": return URL(string: "https://docs.bigmodel.cn/cn/guide/start/model-overview")
        case "volcengine": return URL(string: "https://docs.volcengine.com/docs/ark/model-list?lang=zh")
        case "minimax": return URL(string: "https://platform.minimax.cn/docs/guides/models-intro")
        default: return nil
        }
    }
}

// Keep the measured content in the hierarchy at every animation frame. The
// header does not resize or transition; only the clipped space below it grows.
private struct ModelInfoHeightLayout: Layout {
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let size = view.sizeThatFits(.init(width: proposal.width, height: nil))
        return .init(width: size.width, height: size.height * min(1, max(0, progress)))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let view = subviews.first else { return }
        let size = view.sizeThatFits(.init(width: bounds.width, height: nil))
        view.place(at: bounds.origin, anchor: .topLeading, proposal: .init(width: bounds.width, height: size.height))
    }
}

struct ModelInfoDisclosure<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let expanded: Bool
    @ViewBuilder let content: () -> Content
    var body: some View {
        ModelInfoHeightLayout(progress: expanded ? 1 : 0) {
            VStack(alignment: .leading, spacing: 8) {
                content()
            }.padding(.top, 6).padding(.bottom, 8)
        }
        .clipped()
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: expanded)
        .allowsHitTesting(expanded)
        .accessibilityHidden(!expanded)
    }
}

// Small fixed catalogs don't need List cell recycling or automatic row-height
// scroll compensation. A regular stack keeps the same scroll offset and top
// edge while the content below the selected row expands.
struct ModelCatalogScroll<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) { content() }
                .frame(maxWidth: 640)
                .padding(.horizontal, 20)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity, alignment: .top)
        }
        .defaultScrollAnchor(.top, for: .sizeChanges)
        .background(Color(uiColor: .systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
    }
}

struct ModelCatalogGroup<Content: View>: View {
    var title: String? = nil
    var footer: String? = nil
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let title { Text(title).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 16) }
            VStack(alignment: .leading, spacing: 0) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
            if let footer { Text(footer).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 16) }
        }
    }
}

struct ModelCatalogSeparator: View {
    var body: some View { Divider().padding(.leading, 60).padding(.trailing, 16) }
}

struct ModelInfoChevron: View {
    let expanded: Bool
    var body: some View {
        Image(systemName: "chevron.down")
            .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            .rotationEffect(.degrees(expanded ? 180 : 0))
            .frame(width: 16)
            .accessibilityHidden(true)
    }
}

/// Independent picture-understanding selection, not image generation or the
/// conversation model picker. All downloads share the verified model store.
struct VisionModelSettingsView: View {
    @Environment(LocalModelCenter.self) private var center
    @Environment(RemoteDeviceCenter.self) private var devices
    @State private var pendingMac: RemoteVisionChoice?
    @State private var confirmMac=false
    @State private var pendingCloud: GatewayCloudModel?
    @State private var confirmCloud = false
    @State private var pendingVisionRemoval: ModelArtifact?
    @State private var confirmVisionRemoval = false
    @State private var expandedModels: Set<String> = []
    var body: some View {
        ModelCatalogScroll {
            ModelCatalogGroup(title: "本地模型", footer: "下载后离线使用。通用模型与对话共享权重；视觉模型独立选择。") {
                ForEach(center.visionArtifacts) { artifact in
                    if artifact.id != center.visionArtifacts.first?.id { ModelCatalogSeparator() }
                    localRow(artifact).padding(.horizontal, 16).padding(.vertical, 12)
                }
            }
            ModelCatalogGroup(title: "电脑本地模型", footer: "直接使用已配对 Mac 上安装的视觉权重，不需在手机下载。图片经配对加密连接传给所选 Mac，本地推理，不回退云端。") {
                ForEach(devices.visionChoices) { model in
                    if model.id != devices.visionChoices.first?.id { ModelCatalogSeparator() }
                    HStack(spacing: 8) {
                        CatalogModelLabel(symbol: "desktopcomputer", name: model.name, detail: model.deviceName + (model.online ? " · 已安装" : " · 离线"))
                        Spacer()
                        Button {pendingMac=model;confirmMac=true} label: {
                            Image(systemName:center.pairedVisionID==model.id ? "checkmark.circle.fill":"circle")
                                .font(.system(size:21)).foregroundStyle(center.pairedVisionID==model.id ? Color(uiColor:.systemBlue):Color.secondary)
                                .frame(width:64,height:44)
                        }.buttonStyle(.plain).disabled(!model.online || center.visionSelectionBlocked || center.pairedVisionID==model.id)
                        .accessibilityIdentifier("vision.mac.\(model.id)")
                    }.padding(.horizontal,16).padding(.vertical,12)
                }
                if devices.visionChoices.isEmpty {
                    Text("暂无可用电脑视觉模型。请确认 Mac 已配对、在线且已安装模型。").font(.footnote).foregroundStyle(.secondary).padding(16)
                }
                Button {Task {await devices.refresh()}} label:{Label("刷新电脑模型",systemImage:"arrow.clockwise").font(.subheadline)}.padding(16)
            }
            ModelCatalogGroup(title: "云端模型", footer: "仅在需要理解图片或视频帧时发送给所选服务商，可能产生费用。") {
                ForEach(center.visionCloudModels) { cloud in
                    if cloud.id != center.visionCloudModels.first?.id { ModelCatalogSeparator() }
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 8) {
                            Button {
                                toggleInfo(cloud.id)
                            } label: {
                                HStack(spacing: 6) {
                                    CatalogModelLabel(symbol: "cloud", name: cloud.name, detail: "云端图片理解")
                                    ModelInfoChevron(expanded: expandedModels.contains(cloud.id))
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                                .accessibilityIdentifier("model.info.\(cloud.id)")
                                .accessibilityHint("展开模型介绍")
                            Button {
                                pendingCloud = cloud; confirmCloud = true
                            } label: {
                                Image(systemName: center.isSelectedCloudVision(cloud) ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 21))
                                    .foregroundStyle(center.isSelectedCloudVision(cloud) ? Color(uiColor: .systemBlue) : Color.secondary.opacity(0.65))
                                    .frame(width: 64, height: 44)
                            }.buttonStyle(.plain)
                                .disabled(center.visionSelectionBlocked || center.isSelectedCloudVision(cloud))
                                .accessibilityLabel(center.isSelectedCloudVision(cloud) ? "当前使用" : "使用 \(cloud.name)")
                        }
                        ModelInfoDisclosure(expanded: expandedModels.contains(cloud.id)) {
                            ModelInfoPanel(summary: cloud.note.isEmpty ? "服务商声明支持图片输入。所选模型需要联网，具体能力和费用以服务商为准。" : cloud.note + "。使用时需联网，具体能力和费用以服务商为准。",
                                           officialURL: ModelDocumentation.provider(cloud.id), documentTitle: "服务商模型文档")
                                .accessibilityIdentifier("model.info.panel.\(cloud.id)")
                        }
                    }.padding(.horizontal, 16).padding(.vertical, 12)
                }
                if center.visionCloudModels.isEmpty {
                    Text("暂无可用云端视觉模型").font(.subheadline).foregroundStyle(.secondary).padding(16)
                }
                if let issue = center.visionCloudReadinessIssue {
                    Text(issue).font(.footnote).foregroundStyle(.secondary).padding(16)
                }
            }
        }
        .navigationTitle("图片理解").navigationBarTitleDisplayMode(.inline)
        .task { center.reloadDomesticModels(); async let local: Void = center.refreshVisionLibrary(); await devices.refresh(); await local }
        .confirmationDialog("使用 Mac 图片理解？",isPresented:$confirmMac,titleVisibility:.visible) {
            Button("允许发送图片到所选 Mac") { if let pendingMac {center.choosePairedVision(pendingMac)};pendingMac=nil }
            Button("取消",role:.cancel){pendingMac=nil}
        } message:{Text("只向你选择的已配对电脑发送需要理解的图片，由电脑本地模型推理。不会自动发送到云端。")}
        .confirmationDialog("删除视觉模型下载？", isPresented: $confirmVisionRemoval, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let pendingVisionRemoval { center.removeVision(pendingVisionRemoval) }
                pendingVisionRemoval = nil
            }
            Button("取消", role: .cancel) { pendingVisionRemoval = nil }
        } message: { Text("只删除本地视觉权重，不删除聊天记录，也不会切换对话模型。再次使用需要重新下载。") }
        .confirmationDialog("使用云端图片理解？", isPresented: $confirmCloud, titleVisibility: .visible) {
            Button("允许向所选服务商发送图片") {
                if let pendingCloud { center.chooseCloudVision(pendingCloud) }
                pendingCloud = nil
            }
            Button("取消", role: .cancel) { pendingCloud = nil }
        } message: { Text("所选模型将接收需要理解的对话图片或视频帧。若聊天和图片理解都选择 DeepSeek Flash，电脑操作时还会将授权窗口的截图发送给 DeepSeek，可能包含私人内容并产生 API 费用。不会自动切换到其他云端服务。") }
    }
    private func localRow(_ artifact: ModelArtifact) -> some View {
        let installed = center.visionInstalledIDs.contains(artifact.id)
        let selected = installed && !center.visionUsesMac && !center.visionUsesCloud && center.visionArtifact.id == artifact.id
        let active = center.visionDownloadID == artifact.id && downloading
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    toggleInfo(artifact.id)
                } label: {
                    HStack(spacing: 6) {
                        CatalogModelLabel(symbol: "eye", name: artifact.displayName,
                                          detail: (artifact.role == .visionModel ? "专用视觉" : "通用多模态") + " · " + ByteCountFormatter.string(fromByteCount: artifact.totalBytes, countStyle: .file))
                        ModelInfoChevron(expanded: expandedModels.contains(artifact.id))
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityIdentifier("model.info.\(artifact.id)")
                    .accessibilityHint("展开模型介绍")
                Group {
                    if selected {
                        Image(systemName: "checkmark.circle.fill").font(.system(size: 21))
                            .foregroundStyle(Color(uiColor: .systemBlue))
                            .accessibilityLabel("当前使用")
                    } else if installed {
                        Button("使用") { center.chooseLocalVision(artifact) }
                            .disabled(center.visionSelectionBlocked)
                    } else if active {
                        Button("暂停") { center.cancelVisionDownload() }
                    } else {
                        Button("下载") { center.downloadVision(artifact) }
                            .disabled(center.visionDownloadBusy)
                            .accessibilityLabel("下载 \(artifact.displayName)")
                    }
                }
                .font(.subheadline.weight(.medium))
                .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
                .tint(Color(uiColor: .systemBlue))
                .frame(width: 64)
            }
            ModelInfoDisclosure(expanded: expandedModels.contains(artifact.id)) {
                ModelInfoPanel(summary: ModelDocumentation.summary(artifact.id, vision: true),
                               officialURL: ModelDocumentation.official(artifact.id),
                               artifactURL: ModelDocumentation.artifact(artifact))
                    .accessibilityIdentifier("model.info.panel.\(artifact.id)")
                if installed && artifact.role == .visionModel {
                    Button("删除下载", role: .destructive) {
                        pendingVisionRemoval = artifact; confirmVisionRemoval = true
                    }.buttonStyle(.plain).font(.footnote).foregroundStyle(.red)
                        .padding(.leading, 44)
                        .disabled(center.visionSelectionBlocked || center.visionDownloadBusy)
                }
            }
            if center.visionDownloadID == artifact.id {
                switch center.visionDownloadState {
                case .downloading(let fraction, let source):
                    ProgressView(value: fraction)
                    Text("\(Int(fraction * 100))% · \(source.isEmpty ? "正在连接" : source)").font(.caption).foregroundStyle(.secondary)
                case .verifying: ProgressView("正在校验").font(.caption)
                case .failed(let why): Text(why).font(.caption).foregroundStyle(.secondary)
                default: EmptyView()
                }
            }
        }
            .contextMenu {
                if let note = artifact.visionNote { Text(note) }
                if installed && artifact.role == .visionModel {
                    Button("删除下载", systemImage: "trash", role: .destructive) {
                        pendingVisionRemoval = artifact; confirmVisionRemoval = true
                    }.disabled(center.visionSelectionBlocked || center.visionDownloadBusy)
                }
            }
    }
    private func toggleInfo(_ id: String) {
        if expandedModels.contains(id) { expandedModels.remove(id) } else { expandedModels.insert(id) }
    }
    private var downloading: Bool {
        switch center.visionDownloadState { case .downloading, .verifying: true; default: false }
    }
}

struct DomesticProvidersView: View {
    @Environment(LocalModelCenter.self) private var center
    var body: some View {
        List {
            Section {
                SettingsPageIntro(symbol: "key", title: "连接模型服务",
                                  detail: "使用自己的 API Key，手机直连服务商，无需登录 iTalk 或连接电脑。密钥保存在本机钥匙串，费用由相应服务商收取。")
            }
            let configured = DomesticProvider.allCases.filter { center.configuredProviders.contains($0) }
            let other = DomesticProvider.allCases.filter { !center.configuredProviders.contains($0) }
            if !configured.isEmpty {
                Section("已配置") { ForEach(configured) { provider in providerRow(provider) } }
            }
            if !other.isEmpty {
                Section("添加服务商") { ForEach(other) { provider in providerRow(provider) } }
            }
        }.listStyle(.insetGrouped).navigationTitle("API Key 与服务商").navigationBarTitleDisplayMode(.inline)
    }
    private func providerRow(_ provider: DomesticProvider) -> some View {
        NavigationLink { DomesticProviderEditView(provider: provider) } label: {
            SettingsRow(provider.name, "server.rack",
                        value: center.hasProviderKey(provider) ? "已配置" : nil,
                        detail: provider == .dashscope ? "对话 · 图像 · 视频 · 朗读 · Live" :
                            provider == .minimax ? "对话 · 朗读" : provider == .zhipu ? "对话 · 图像 · 视频" : "对话模型")
        }
    }
}

private struct DomesticProviderEditView: View {
    @Environment(LocalModelCenter.self) private var center
    let provider: DomesticProvider
    @State private var key = ""
    @State private var savedIDs: [String] = []
    @State private var workspace = ""
    @State private var discovered: [String] = []
    @State private var selected: Set<String> = []
    @State private var modelQuery = ""
    @State private var busy = false
    @State private var confirmRemoval = false
    @State private var message: String?
    @State private var balances: [(currency: String, amount: String)] = []
    @State private var balanceError: String?
    @State private var balanceLoading = false
    private var visibleModels: [String] {
        (discovered.isEmpty ? savedIDs : discovered).filter {
            modelQuery.isEmpty || $0.localizedCaseInsensitiveContains(modelQuery)
        }
    }
    private var canConfigure: Bool {
        !busy && (center.hasProviderKey(provider) || !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        Form {
            Section {
                SettingsPageIntro(symbol: "server.rack", title: provider.name,
                                  detail: center.hasProviderKey(provider) ? "密钥已保存 · 接口权限以实际调用为准" : "添加个人 API Key 以连接模型")
                if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }
            if center.hasProviderKey(provider) {
                Section {
                    if provider == .deepseek {
                        HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("服务商余额").font(.subheadline).foregroundStyle(.secondary)
                            if balanceLoading { ProgressView() }
                            else if !balances.isEmpty {
                                ForEach(balances, id: \.currency) { balance in
                                    Text("\(balance.amount) \(balance.currency)").font(.title2.weight(.semibold)).monospacedDigit()
                                }
                            } else { Text("未获取").font(.headline) }
                        }
                        Spacer()
                        Button("刷新") { Task { await refreshBalance() } }.disabled(balanceLoading)
                        }
                        if let balanceError { Text(balanceError).font(.footnote).foregroundStyle(.secondary) }
                    }
                    NavigationLink { PersonalUsageView(provider: provider) } label: {
                        SettingsRow("Token 用量分析", "chart.bar.xaxis")
                    }
                } header: { Text("用量") } footer: {
                    Text(provider == .deepseek ? "余额由 DeepSeek 返回，页面打开时每分钟刷新。" : "Token 用量为本机记录；账单请以服务商为准。")
                }
            }
            Section {
                SecureField(center.hasProviderKey(provider) ? "已保存，输入新 Key 可替换" : "粘贴 API Key", text: $key)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
            } header: { Text("API Key") } footer: {
                Text("仅保存在本机钥匙串，不会显示完整密钥。")
            }
            if provider == .dashscope {
                Section {
                    TextField("业务空间 ID，例如 ws-...", text: $workspace)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                } footer: { Text("百炼北京地域的模型目录、语音合成及 Live 均使用此业务空间。") }
            }
            if provider == .dashscope || provider == .minimax {
                Section {
                    Button(provider == .dashscope ? "保存语音与 Live API" : "保存语音 API") {
                        do {
                            let space = workspace.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
                            if provider == .dashscope && OmniLiveProtocol.host(workspace:space) == nil {
                                message = "请填写北京地域的业务空间 ID。"; return
                            }
                            try center.saveProvider(provider, key:key, modelIDs:savedIDs)
                            if provider == .dashscope { try center.saveProviderWorkspace(provider, workspace:space) }
                            key = ""; message = "已保存。可在模型中心选择模型与音色。"
                        } catch { message = error.localizedDescription }
                    }.disabled(!canConfigure)
                } footer: { Text("无需获取对话模型列表。该服务商的所有模型共用此密钥，替换密钥会同时更新其他用途。") }
            }
            Section {
                Button(busy ? "处理中…" : "获取模型列表") { Task { await discover() } }.disabled(!canConfigure)
                if !discovered.isEmpty || !savedIDs.isEmpty {
                    if !discovered.isEmpty {
                        LabeledContent("已选择", value: "\(selected.count) / \(discovered.count)")
                    } else {
                        LabeledContent("已保存", value: "\(savedIDs.count) 个")
                    }
                    TextField("搜索模型 ID", text: $modelQuery)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    if visibleModels.isEmpty { Text("没有匹配的模型").foregroundStyle(.secondary) }
                    ForEach(visibleModels, id: \.self) { id in
                        if discovered.isEmpty {
                            Text(id).font(.subheadline)
                        } else {
                            Button {
                                if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
                            } label: {
                                HStack(spacing: 12) {
                                    Text(id).font(.subheadline).foregroundStyle(.primary)
                                    Spacer(minLength: 8)
                                    Image(systemName: selected.contains(id) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(selected.contains(id) ? Color.accentColor : Color.secondary)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(busy)
                            .accessibilityAddTraits(selected.contains(id) ? .isSelected : [])
                        }
                    }
                }
            } header: { Text("模型目录") } footer: {
                Text(provider == .zhipu || provider == .minimax ? "显示服务商官方模型清单，Key 是否有效及模型权限以实际调用结果为准。" : "模型来自服务商目录，实际权限以调用结果为准。")
            }
            if provider == .dashscope {
                Section {
                    Text("图像和视频使用同一个百炼 API Key。保存后可在聊天页切换通义图像和万相视频模型。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if center.hasProviderKey(provider) {
                Section {
                    Button("移除 API Key", role: .destructive) { confirmRemoval = true }.disabled(busy)
                } header: { Text("移除连接") }
            }
        }
        .navigationTitle(provider.name).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(busy ? "处理中" : "保存") { Task { await save() } }.disabled(!canConfigure)
            }
        }
        .onAppear {
            savedIDs = center.providerModelIDs(provider)
            workspace = center.providerWorkspace(provider)
        }
        .task {
            guard provider == .deepseek else { return }
            while !Task.isCancelled {
                if center.hasProviderKey(provider) { await refreshBalance() }
                do { try await Task.sleep(for: .seconds(60)) } catch { break }
            }
        }
        .confirmationDialog("移除 \(provider.name) 的 API Key？", isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button("移除", role: .destructive) {
                do { try center.removeProvider(provider); key = ""; savedIDs = []; selected = []; discovered = []; balances = []; message = "API Key 已移除。" }
                catch { message = error.localizedDescription }
            }
        } message: { Text("此设备上的密钥和该服务商的模型选择会被移除。") }
    }
    private func refreshBalance() async {
        guard !balanceLoading else { return }
        balanceLoading = true; balanceError = nil
        defer { balanceLoading = false }
        do { balances = try await center.deepSeekBalance() }
        catch { balances = []; balanceError = error.localizedDescription }
    }
    private func discover() async {
        busy = true; defer { busy = false }
        do {
            let results = try await center.discoverProviderModels(provider, key: key, workspace: workspace)
            selected = savedIDs.isEmpty && selected.isEmpty ? Set(results) : Set(savedIDs).union(selected).intersection(results)
            discovered = results; message = nil
        }
        catch { message = error.localizedDescription }
    }
    private func save() async {
        busy = true; defer { busy = false }
        do {
            if discovered.isEmpty && !(provider == .dashscope && workspace.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                let results = try await center.discoverProviderModels(provider, key: key, workspace: workspace)
                discovered = results
                selected = savedIDs.isEmpty ? Set(results) : Set(savedIDs).intersection(results)
            }
            if provider == .dashscope { try center.saveProviderWorkspace(provider, workspace: workspace) }
            try center.saveProvider(provider, key: key, modelIDs: discovered.isEmpty ? savedIDs : savedIDs.filter { !discovered.contains($0) } + Array(selected))
            let saved = center.providerModelIDs(provider)
            savedIDs = saved
            selected = Set(saved).intersection(discovered)
            key = ""; message = "已保存。模型访问权限以实际调用结果为准。"
            if provider == .deepseek { Task { await refreshBalance() } }
        } catch { message = error.localizedDescription }
    }
}

private struct PersonalUsageView: View {
    @Environment(LocalModelCenter.self) private var center
    let provider: DomesticProvider
    @State private var period = 7

    private var records: [PersonalUsageEntry] {
        let start = Calendar.current.date(byAdding: .day, value: -(period - 1), to: Calendar.current.startOfDay(for: .now)) ?? .now
        return center.personalUsage(provider).filter { $0.date >= start }
    }
    private var days: [(date: Date, input: Int, output: Int)] {
        let calendar = Calendar.current
        return (0..<period).reversed().compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: calendar.startOfDay(for: .now)) else { return nil }
            let matching = records.filter { calendar.isDate($0.date, inSameDayAs: date) }
            return (date, matching.reduce(0) { $0 + $1.input }, matching.reduce(0) { $0 + $1.output })
        }
    }
    var body: some View {
        List {
            Section {
                Picker("时间范围", selection: $period) {
                    Text("7 天").tag(7); Text("30 天").tag(30)
                }.pickerStyle(.segmented)
                if records.isEmpty {
                    Text("这段时间没有可显示的本机用量记录。")
                        .font(.subheadline).foregroundStyle(.secondary)
                } else {
                    HStack {
                        VStack(alignment: .leading) { Text("输入").foregroundStyle(.secondary); Text(records.reduce(0) { $0 + $1.input }.formatted()).font(.title3.weight(.semibold)) }
                        Spacer()
                        VStack(alignment: .trailing) { Text("输出").foregroundStyle(.secondary); Text(records.reduce(0) { $0 + $1.output }.formatted()).font(.title3.weight(.semibold)) }
                    }.font(.subheadline).monospacedDigit()
                    Chart(days, id: \.date) { day in
                        BarMark(x: .value("日期", day.date, unit: .day), y: .value("Token", day.input + day.output))
                            .foregroundStyle(Color.accentColor.gradient)
                    }.frame(height: 150)
                    ForEach(Array(Set(records.map(\.model))).sorted(), id: \.self) { model in
                        let entries = records.filter { $0.model == model }
                        HStack { Text(model); Spacer(); Text(entries.reduce(0) { $0 + $1.input + $1.output }.formatted()).foregroundStyle(.secondary).monospacedDigit() }
                    }
                }
            } footer: {
                Text("仅统计此设备上 iTalk 收到的文本模型 Token 数据；不含其他设备、其他应用、图片和视频用量，也不等同于服务商账单。")
            }
        }.navigationTitle("Token 用量").navigationBarTitleDisplayMode(.inline)
    }
}

/// Compact capability glyphs. Solid = verified in iTalk, dim = advertised or implemented but not verified. Details live on the model page.
struct ModelCapabilityStrip: View {
    let card: ModelCard
    static func symbol(_ value: ModelCard.Capability) -> String {
        switch value { case .text: "text.bubble"; case .vision: "photo"; case .tools: "wrench.and.screwdriver"; case .reasoning: "ellipsis.circle"; case .longContext: "text.alignleft"; case .multilingual: "character.bubble" }
    }
    private func verified(_ c: ModelCard.Capability) -> Bool { if case .verified = card.inITalk[c] { true } else { false } }
    var body: some View {
        HStack(spacing: 8) {
            ForEach(ModelCard.Capability.allCases.filter { card.advertised.contains($0) }, id: \.rawValue) { c in
                Image(systemName: Self.symbol(c)).font(.caption)
                    .foregroundStyle(verified(c) ? Color.primary : Color.secondary.opacity(0.5))
            }
        }.accessibilityHidden(true)
    }
}

private struct ModelListPage: View {
    @Environment(LocalModelCenter.self) private var center
    @Environment(ModelCenter.self) private var modelCenter
    @State private var detailCard: ModelCard?
    @State private var expandedModels: Set<String> = []
    @State private var showingDetails = false
    let title: String, cards: [ModelCard], empty: String
    var body: some View {
        ModelCatalogScroll {
            if cards.isEmpty { ContentUnavailableView(empty, systemImage: "cube.transparent") }
            else {
            ModelCatalogGroup {
            ForEach(cards) { card in
                if card.id != cards.first?.id { ModelCatalogSeparator() }
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        Button {
                            if expandedModels.contains(card.id) { expandedModels.remove(card.id) }
                            else { expandedModels.insert(card.id) }
                        } label: {
                            HStack(spacing: 6) {
                                CatalogModelLabel(symbol: "cpu", name: card.name,
                                                  detail: "\(card.parameters) · \(card.quantization) · \(ByteCountFormatter.string(fromByteCount: card.downloadBytes, countStyle: .file))")
                                ModelInfoChevron(expanded: expandedModels.contains(card.id))
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .accessibilityIdentifier("model.info.\(card.id)")
                            .accessibilityHint("展开模型介绍")
                        if let entry = modelCenter.entry(card.id) {
                            ModelInlineActionButton(entry: entry)
                                .frame(width: 64)
                        }
                    }
                    ModelInfoDisclosure(expanded: expandedModels.contains(card.id)) {
                        ModelInfoPanel(summary: ModelDocumentation.summary(card.id) + (card.notes.first.map { " " + $0 + "。" } ?? ""),
                                       officialURL: ModelDocumentation.official(card.id),
                                       artifactURL: ModelDocumentation.artifact(center.options.first { $0.id == card.id }))
                        Button {
                            detailCard = card; showingDetails = true
                        } label: {
                            Text("详细参数与管理").font(.footnote.weight(.medium))
                                .foregroundStyle(Color(uiColor: .systemBlue))
                                .padding(.leading, 44)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        .accessibilityIdentifier("model.details.\(card.id)")
                    }
                    if let entry = modelCenter.entry(card.id) {
                        ModelInlineProgressBar(entry: entry)
                            .padding(.leading, 44)
                    }
                }.padding(.horizontal, 16).padding(.vertical, 12)
            }
            }
            }
        }
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showingDetails) {
            if let detailCard { ModelDetailsView(card: detailCard) }
        }
        .task { await modelCenter.refresh() }
    }
}

private struct ModelDetailsView: View {
    @Environment(LocalModelCenter.self) private var center
    @Environment(AppModel.self) private var model
    let card: ModelCard
    private var isCloud: Bool { card.id == "italk-cloud" }
    private var isSelected: Bool { isCloud ? center.usesCloud : !center.usesCloud && center.selected.id == card.id }
    private var localSelectionBlocked: Bool {
        guard !isCloud && center.selected.id != card.id else { return false }
        if center.localSwitchBlocked { return true }
        switch center.state { case .downloading, .verifying: return true; default: return false }
    }
    var body: some View {
        List {
            Section {
                Text(card.developer).foregroundStyle(.secondary)
                LabeledContent("运行位置", value: card.runsOn)
                if isCloud {
                    LabeledContent("实际模型", value: model.account?.model ?? "尚未获取")
                    if let configured = model.account?.modelConfigured {
                        LabeledContent("服务状态", value: configured ? "已配置" : "未配置或账户不可用")
                    }
                    if let maximum = model.account?.maxOutputTokens {
                        LabeledContent("单次输出上限", value: "\(maximum) tokens")
                    }
                    if let images = model.account?.supportsImages {
                        LabeledContent("图片处理", value: images ? "服务已开放" : "服务未开放")
                    }
                }
                if !isCloud {
                    LabeledContent("参数", value: card.parameters)
                    LabeledContent("量化", value: card.quantization)
                    LabeledContent("下载大小", value: ByteCountFormatter.string(fromByteCount: card.downloadBytes, countStyle: .file))
                    LabeledContent("模型内存", value: ByteCountFormatter.string(fromByteCount: card.memoryBytes, countStyle: .memory))
                    LabeledContent("模型声明的上下文", value: card.advertisedContext)
                    LabeledContent("iTalk 上下文", value: "\(card.iTalkContextTokens) tokens")
                    LabeledContent("许可", value: card.license)
                }
                Button(isSelected ? "当前模型" : "在对话中使用") {
                    if isCloud { center.setUsesCloud(true) }
                    else if let artifact = center.options.first(where: { $0.id == card.id }) {
                        center.select(artifact)
                        if center.selected.id == artifact.id { center.setUsesCloud(false) }
                    }
                }.disabled(isSelected || (isCloud && (!center.cloudAvailable || center.localSwitchBlocked)) || localSelectionBlocked || (center.usesCloud && center.localSwitchBlocked))
                if isCloud && !center.cloudAvailable { Text("请先配置本机 API Key。").font(.footnote).foregroundStyle(.secondary) }
                if localSelectionBlocked { Text("请等待当前任务或模型载入完成，并暂停当前下载后再切换。").font(.footnote).foregroundStyle(.secondary) }
            }
            if !isCloud && center.selected.id == card.id { LocalModelSection() }
            Section("能力") {
                ForEach(ModelCard.Capability.allCases, id: \.rawValue) { capability in
                    if let status = card.inITalk[capability] {
                        VStack(alignment: .leading, spacing: 3) {
                            Label(label(capability), systemImage: symbol(capability))
                            Text(capability == .reasoning && !isCloud
                                 ? "设备端可在模型管理中开启；语音对话不使用。"
                                 : description(status)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if !card.performance.isEmpty {
                Section("性能参考") {
                    ForEach(card.performance, id: \.label) { measure in
                        VStack(alignment: .leading, spacing: 3) {
                            LabeledContent(measure.label, value: measure.value)
                            Text(measure.context).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }.navigationTitle(card.name).navigationBarTitleDisplayMode(.inline)
    }
    private func label(_ value: ModelCard.Capability) -> String {
        switch value { case .text: "文字"; case .vision: "图片理解"; case .tools: "工具"; case .reasoning: "思考"; case .longContext: "长上下文"; case .multilingual: "多语言" }
    }
    private func symbol(_ value: ModelCard.Capability) -> String {
        switch value { case .text: "text.bubble"; case .vision: "photo"; case .tools: "wrench.and.screwdriver"; case .reasoning: "ellipsis.circle"; case .longContext: "text.alignleft"; case .multilingual: "character.bubble" }
    }
    private func description(_ value: ModelCard.Status) -> String {
        switch value { case .verified(let note): "已验证 · \(note)"; case .implementedUnverified(let note): "待验证 · \(note)"; case .notImplemented(let note): "暂不可用 · \(note)" }
    }
}

/// Settings section for the on-device model. Visual style is Codex's to refine; state semantics live in `LocalModelCenter`.
struct LocalModelSection: View {
    @Environment(LocalModelCenter.self) private var center
    @State private var confirmDownload = false
    @State private var confirmDelete = false

    var body: some View {
        Section {
            switch center.state {
            case .downloading(let fraction, _):
                DownloadProgressRow(fraction: fraction, done: center.downloadedBytes, total: center.selected.totalBytes,
                                    speed: center.bytesPerSecond, remaining: center.secondsRemaining, note: center.sourceNote)
                    .accessibilityIdentifier("localModel.progress")
                Button("暂停", role: .cancel) { center.cancelDownload() }
            case .verifying:
                LabeledContent("状态") { ProgressView().controlSize(.small) }
            case .notInstalled, .failed:
                if case .failed(let reason) = center.state { Text(reason).font(.footnote).foregroundStyle(.red) }
                Button(center.downloadedBytes > 0 ? "继续下载（\(size(center.downloadedBytes)) / \(size(center.selected.totalBytes))）"
                                                  : "下载（\(size(center.selected.totalBytes))）") { confirmDownload = true }
                    .disabled(center.switchingModel || center.visionDownloadBusy)
                    .accessibilityIdentifier("localModel.download")
            case .installed, .ready, .loading:
                LabeledContent("状态", value: center.state == .loading ? "正在载入" : "已就绪")
                    .accessibilityIdentifier("localModel.status")
                Button("删除模型", role: .destructive) { confirmDelete = true }
                    .disabled(center.localSwitchBlocked || center.visionDownloadBusy).accessibilityIdentifier("localModel.remove")
            }
            if let note = center.deviceNote { Text(note).font(.footnote).foregroundStyle(.secondary) }
            ReasoningToggle()
        } header: { Text("本地模型") } footer: {
            Text("下载后可离线使用，免费。")
        }
        .confirmationDialog("下载「\(center.selected.displayName)」？", isPresented: $confirmDownload, titleVisibility: .visible) {
            Button("下载") { center.download() }
        }
        .confirmationDialog("删除「\(center.selected.displayName)」？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) { center.remove() }
        } message: { Text("删除后需要重新下载才能使用。") }
    }

    private func size(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
}

struct DownloadProgressRow: View {
    let fraction: Double
    let done: Int64?, total: Int64?
    let speed: Double?, remaining: Double?, note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("正在下载")
                Spacer()
                Text(fraction, format: .percent.precision(.fractionLength(0))).foregroundStyle(.secondary)
            }
            ProgressView(value: fraction)
            if let done, let total {
                HStack {
                    Text("\(fmt(done)) / \(fmt(total))")
                    Spacer()
                    Text(rate)
                }
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
            } else if let total, total > 0 {
                Text("总大小 \(fmt(total))").font(.footnote).foregroundStyle(.secondary)
            }
            if let note { Text(note).font(.footnote).foregroundStyle(.secondary) }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var rate: String {
        guard let speed, speed > 0 else { return "正在连接…" }
        let s = ByteCountFormatter.string(fromByteCount: Int64(speed), countStyle: .file) + "/s"
        guard let remaining else { return s }
        return s + " · 剩余 " + Self.eta(remaining)
    }
    private func fmt(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }
    static func eta(_ t: Double) -> String {
        if t < 60 { return "不到 1 分钟" }
        let m = Int((t / 60).rounded(.up))
        return m < 60 ? "约 \(m) 分钟" : "约 \(m / 60) 小时 \(m % 60) 分钟"
    }
}

/// Thinking mode. Models that can reason stream their real reasoning into the conversation; others show nothing extra.
struct ReasoningToggle: View {
    @State private var platform = AgentPlatform.shared
    var body: some View {
        Toggle("显示模型的思考过程", isOn: Binding(get: { platform.reasoningEnabled }, set: { platform.setReasoning($0) }))
            .accessibilityIdentifier("agent.reasoning.toggle")
        Text("开启后，支持思考的模型会先思考再回答，思考内容实时显示在对话里，回答会慢一些、更耗电。语音对话不使用。不支持思考的模型（部分云端模型）不会显示任何思考内容，iTalk 也不会替它编造。")
            .font(.footnote).foregroundStyle(.secondary)
    }
}
