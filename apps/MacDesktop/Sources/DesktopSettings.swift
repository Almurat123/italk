import SwiftUI
import AppKit
import AVFoundation
import Speech
import AgentRuntime
import AppleSkills
import ApplicationServices
import CoreGraphics
import AssistantCore

enum DesktopSettingsPage: String, CaseIterable, Identifiable {
    case account, models, engines, cloud, voice, skills, devices, privacy, permissions, diagnostics, about
    var id:String{rawValue}
    var title:String{switch self{case .account:"我的 iTalk";case .models:"模型中心";case .engines:"推理引擎";case .cloud:"云端 API";case .voice:"语音";case .skills:"技能";case .devices:"我的手机";case .privacy:"隐私与数据";case .permissions:"系统权限";case .diagnostics:"运行与错误日志";case .about:"关于"}}
    var icon:String{switch self{case .account:"person.crop.circle";case .models:"square.stack.3d.up";case .engines:"cpu";case .cloud:"key.horizontal";case .voice:"waveform";case .skills:"sparkles";case .devices:"laptopcomputer.and.iphone";case .privacy:"lock.shield";case .permissions:"hand.raised";case .diagnostics:"doc.text.magnifyingglass";case .about:"info.circle"}}
}
// Settings uses native macOS typography, controls and semantic system colors.
enum SettingsMetrics {
    static let width: CGFloat = 740
    static let margin: CGFloat = 24
    static let sectionGap: CGFloat = 24
    static let row: CGFloat = 44
    static let icon: CGFloat = 20
    static let inset: CGFloat = 12
    static let gap: CGFloat = 12
}
struct SettingsContentWidth: ViewModifier {
    var top: CGFloat = 20
    var bottom: CGFloat = 28
    func body(content: Content) -> some View {
        content.frame(maxWidth: SettingsMetrics.width, alignment: .leading)
            .padding(.horizontal, SettingsMetrics.margin)
            .padding(.top, top).padding(.bottom, bottom)
            .frame(maxWidth: .infinity, alignment: .center)
    }
}
struct SettingsSectionHeading: View {
    let title: String
    var detail: String? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit() }
        }
    }
}
struct SettingsSurface: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(.horizontal, SettingsMetrics.inset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 0.5).allowsHitTesting(false) }
    }
}
struct SettingsStatus: View {
    let text: String
    var positive: Bool? = nil
    var body: some View {
        HStack(spacing: 6) {
            if let positive {
                Circle().fill(positive ? Color(nsColor: .systemGreen) : Color(nsColor: .tertiaryLabelColor))
                    .frame(width: 6, height: 6).accessibilityHidden(true)
            }
            Text(text).font(.caption).foregroundStyle(.secondary)
        }.fixedSize(horizontal: true, vertical: false)
    }
}
struct SettingsIdentity: View {
    let title: String
    let subtitle: String
    var symbol: String? = nil
    var body: some View {
        HStack(spacing: 14) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 30)).foregroundStyle(.secondary).frame(width: 54, height: 54)
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)).resizable().scaledToFit().frame(width: 54, height: 54)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.title3.weight(.semibold))
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }.padding(.bottom, 4)
    }
}
struct DesktopSettingsGlyph: View {
    var symbol: String
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .regular))
            .foregroundStyle(.secondary)
            .frame(width: SettingsMetrics.icon, height: SettingsMetrics.icon)
            .accessibilityHidden(true)
    }
}
struct SettingsRow<T: View>: View {
    var icon: String
    var title: String
    var detail: String? = nil
    @ViewBuilder var trailing: () -> T
    private var label: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.body)
            if let detail, !detail.isEmpty {
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: SettingsMetrics.gap) {
                label.frame(minWidth: 112, idealWidth: 160, maxWidth: .infinity, alignment: .leading)
                trailing().controlSize(.regular).fixedSize(horizontal: true, vertical: false).layoutPriority(1)
            }
            VStack(alignment: .leading, spacing: 8) {
                label
                trailing().controlSize(.regular).frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.vertical, 10)
        .frame(minHeight: SettingsMetrics.row)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SettingsGroup<C: View>: View {
    let title: String
    @ViewBuilder let content: () -> C
    init(_ title: String, @ViewBuilder content: @escaping () -> C) { self.title = title; self.content = content }
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            SettingsSectionHeading(title: title)
            VStack(alignment: .leading, spacing: 0) { content() }
                .modifier(SettingsSurface())
        }
    }
}
struct SettingsDivider: View { var body: some View { Divider() } }
struct SettingsNote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
    }
}
/// AppKit's actual search field, with native clear button and focus behavior.
struct DesktopSettingsSearchField: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String
    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }
    func makeNSView(context: Context) -> NSSearchField {
        let view = NSSearchField()
        view.placeholderString = placeholder
        view.delegate = context.coordinator
        view.sendsSearchStringImmediately = true
        view.controlSize = .regular
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setAccessibilityLabel(placeholder)
        return view
    }
    func updateNSView(_ view: NSSearchField, context: Context) {
        context.coordinator.text = $text
        if view.stringValue != text { view.stringValue = text }
        view.placeholderString = placeholder
    }
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }
        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSSearchField { text.wrappedValue = field.stringValue }
        }
    }
}
// Native menu rows highlight the entire hit target, including empty trailing space.
struct DesktopMenuRowStyle:ButtonStyle{
    var selected=false
    func makeBody(configuration:Configuration)->some View{
        HoverBody(configuration:configuration,selected:selected)
    }
    private struct HoverBody:View{
        let configuration:ButtonStyle.Configuration
        let selected:Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovered=false
        var body:some View{
            configuration.label
                .background(
                    Color.primary.opacity(!enabled ? 0 : configuration.isPressed ? 0.18 : hovered ? 0.105 : selected ? 0.055 : 0),
                    in:RoundedRectangle(cornerRadius:8))
                .contentShape(Rectangle())
                .onHover{hovered=$0}
                .opacity(enabled ? 1:0.5)
        }
    }
}
// Shared metrics for every composer popover. Text starts at the same x
// position and the selection indicator has a fixed trailing column.
struct DesktopPopoverHeading:View{
    let title:String
    var body:some View{
        Text(title).font(.system(size:13,weight:.semibold))
            .frame(maxWidth:.infinity,alignment:.leading)
            .padding(.horizontal,10).frame(height:30)
    }
}
struct DesktopPopoverRow:View{
    let title:String
    var detail:String?=nil
    var selected=false
    var body:some View{
        HStack(spacing:8){
            VStack(alignment:.leading,spacing:3){
                Text(title).font(.system(size:13,weight:.medium)).lineLimit(1)
                if let detail,!detail.isEmpty{
                    Text(detail).font(.system(size:11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }.frame(maxWidth:.infinity,alignment:.leading)
            Image(systemName:"checkmark").font(.system(size:12,weight:.semibold))
                .foregroundStyle(Color.accentColor).opacity(selected ? 1:0)
                .frame(width:16).accessibilityHidden(true)
        }.padding(.horizontal,10).frame(height:46)
    }
}
enum DesktopEffortPresentation{
    static func title(_ level:String,toggle:Bool=false)->String{
        switch level{
        case "none":return "即时"
        case "minimal":return "极低"
        case "low":return "低"
        case "medium":return "中"
        case "high":return toggle ? "深度思考":"高"
        case "xhigh":return "超高"
        case "max":return "最大"
        default:return level
        }
    }
    static func detail(_ level:String)->String{
        switch level{
        case "none":return "不启用思考，快速回答"
        case "minimal","low":return "适合简单问题，减少等待"
        case "medium":return "平衡速度与推理"
        case "high":return "适合复杂问题与分析"
        case "xhigh","max":return "更充分的推理，可能更慢"
        default:return ""
        }
    }
    static func icon(_ level:String)->String{level=="none" ? "bolt":"brain"}
}
struct NativeModelPicker:View {
    @ObservedObject var store:DesktopStore
    var onClose:()->Void
    var maximumHeight:CGFloat=400
    @State private var query=""
    private struct GroupItem:Identifiable{
        let title:String
        let models:[DesktopModelChoice]
        var id:String{title}
    }
    private static func groups(_ store:DesktopStore)->[GroupItem]{
        var result:[GroupItem]=[]
        let local=store.models.filter{$0.local && !$0.isMedia}
        if !local.isEmpty{result.append(.init(title:"本地模型",models:local))}
        for (backend,title) in [("localImage","本地图片生成"),("localVideo","本地视频生成")]{
            let rows=store.models.filter{$0.backend==backend}
            if !rows.isEmpty{result.append(.init(title:title,models:rows))}
        }
        let cloud=store.models.filter{!$0.local}
        for p in DesktopDomesticProvider.allCases{
            let rows=cloud.filter{store.cloud.parseProvider($0.name)?.0==p}
            if !rows.isEmpty{result.append(.init(title:p.name,models:rows))}
        }
        let other=cloud.filter{store.cloud.parseProvider($0.name)==nil}
        if !other.isEmpty{result.append(.init(title:"其他云端接口",models:other))}
        return result
    }
    static func contentHeight(_ store:DesktopStore)->CGFloat{
        let groups=groups(store)
        let count=store.models.count
        let rows=groups.reduce(0){$0+$1.models.count}
        return min(330,CGFloat(max(1,rows)*48+groups.count*23+max(0,groups.count-1)*7+(count>8 ? 36:0)))
    }
    var body:some View{
        let groups=Self.groups(store).compactMap{g -> GroupItem? in
            let matches=g.models.filter{query.isEmpty || store.modelTitle($0).localizedCaseInsensitiveContains(query) || g.title.localizedCaseInsensitiveContains(query)}
            return matches.isEmpty ? nil:GroupItem(title:g.title,models:matches)
        }
        VStack(alignment:.leading,spacing:7){
            DesktopPopoverHeading(title:"选择模型")
            if store.models.count>8{
                TextField("搜索模型",text:$query).textFieldStyle(.plain)
                    .font(.system(size:12)).padding(10).background(Color.primary.opacity(0.055),in:RoundedRectangle(cornerRadius:7))
            }
            ScrollView{
                LazyVStack(alignment:.leading,spacing:7){
                    if groups.isEmpty{
                        Text(query.isEmpty ? "暂无可用模型，请下载或连接服务商":"没有匹配的模型").font(.system(size:12)).foregroundStyle(.secondary).padding(8)
                    }
                    ForEach(groups){group in
                        VStack(alignment:.leading,spacing:2){
                            Text(group.title).font(.system(size:11,weight:.medium)).foregroundStyle(.secondary).padding(.horizontal,10).padding(.top,3)
                            ForEach(group.models){m in row(m)}
                        }
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }.frame(height:max(1,min(Self.contentHeight(store)-(store.models.count>8 ? 36:0),maximumHeight-83-(store.models.count>8 ? 36:0))))
            Divider()
            HStack(spacing:2){
                Button{onClose();store.settings(.models)}label:{Text("管理模型").frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,10).frame(height:34)}
                    .buttonStyle(DesktopMenuRowStyle())
                Button{onClose();store.settings(.cloud)}label:{Text("API Key").frame(maxWidth:.infinity,alignment:.trailing).padding(.horizontal,10).frame(height:34)}
                    .buttonStyle(DesktopMenuRowStyle())
            }.font(.system(size:13,weight:.medium)).foregroundStyle(.blue)
        }
    }
    private func row(_ m:DesktopModelChoice)->some View{
        let selected=store.model==m
        let reasoning=m.backend=="byok" ? store.cloud.reasoningConfig(m.name).mode:"unknown"
        let supportsEffort=m.backend=="byok" && !store.cloud.effortLevels(m.name).isEmpty
        let subtitle=m.isMedia ? (m.isVideo ? "视频生成":"图片生成") : m.local ? "本机推理" : supportsEffort ? "支持思考设置" : reasoning=="always" ? "始终思考":"云端对话"
        return Button{store.chooseModel(m);onClose()}label:{
            DesktopPopoverRow(title:store.modelTitle(m),detail:subtitle,selected:selected)
        }.buttonStyle(DesktopMenuRowStyle(selected:selected)).disabled(store.active)
        .accessibilityIdentifier("desktop.model."+m.id)
        .accessibilityAddTraits(selected ? .isSelected:[])
    }
}
struct ModelGroups:View {
    @ObservedObject var store:DesktopStore
    var onChoose:()->Void={}
    var body:some View{
        VStack(alignment:.leading,spacing:18){
            ForEach([true,false],id:\.self){local in
                SettingsGroup(local ? "本地模型":"云端模型"){
                    let list=store.models.filter{$0.local==local}
                    if list.isEmpty {
                        SettingsRow(icon:local ? "cpu":"cloud",title:"暂无可用模型",detail:local ? "请在模型中心下载本机 MLX 模型":"在「云端 API」添加自己的 API Key"){EmptyView()}
                    }
                    ForEach(Array(list.enumerated()),id:\.element.id){index,m in
                        if index>0{SettingsDivider()}
                        Button{store.chooseModel(m);onChoose()}label:{
                            SettingsRow(icon:m.local ? "cpu":"cloud",title:store.modelTitle(m),detail:m.backend=="mlx" ? "MLX · 本机 GPU":m.backend=="gguf" ? "llama.cpp · 本机 GPU":m.backend=="byok" ? "自带 API Key · 直连服务商":m.local ? "Ollama · 外部本机服务":"iTalk 云端"){
                                Image(systemName:store.model==m ? "checkmark.circle.fill":"circle").foregroundStyle(store.model==m ? Color.blue:Color.secondary).font(.system(size:17))
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
    }
}
struct DesktopSettingsSidebar: View {
    @ObservedObject var store: DesktopStore
    private var selection: Binding<DesktopSettingsPage?> {
        Binding(get: { store.settingsPage }, set: { if let page = $0 { store.settingsPage = page } })
    }
    private let groups: [(String, [DesktopSettingsPage])] = [
        ("", [.account]),
        ("智能助手", [.models, .engines, .cloud, .voice, .skills]),
        ("设备与安全", [.devices, .permissions, .privacy]),
        ("支持", [.diagnostics, .about])
    ]
    var body: some View {
        List(selection: selection) {
            ForEach(groups.indices, id: \.self) { index in
                let group = groups[index]
                Section {
                    ForEach(group.1) { page in
                        Label(page.title, systemImage: page.icon)
                            .tag(page)
                            .accessibilityIdentifier("settings.sidebar." + page.rawValue)
                    }
                } header: {
                    if !group.0.isEmpty { Text(group.0) }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 176, ideal: 196, max: 240)
        .accessibilityIdentifier("settings.sidebar")
    }
}

/// A separate, single-instance macOS window, independent of the conversation.
struct DesktopSettingsWindow: View {
    @ObservedObject var store: DesktopStore
    @State private var notice: String?
    var body: some View {
        NavigationSplitView {
            DesktopSettingsSidebar(store: store)
        } detail: {
            VStack(spacing: 0) {
                NativeSettings(store: store)
                if let notice {
                    Divider()
                    HStack(alignment: .center, spacing: 10) {
                        Image(systemName: "info.circle").foregroundStyle(.secondary)
                        Text(notice).font(.caption).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button { self.notice = nil } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("关闭提示")
                    }.padding(12)
                }
            }
            .navigationTitle(store.settingsPage.title)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 720, minHeight: 490)
        .onReceive(store.$error.compactMap { $0 }) { notice = $0 }
        .sheet(isPresented: Binding(get: { store.showPair && store.pairInSettings },
                                    set: { if !$0 && store.pairInSettings { store.showPair = false } }),
               onDismiss: { store.cancelPair() }) { PairSheet(store: store) }
        // Keep the settings window useful if the main chat window is closed.
        .task {
            while !Task.isCancelled {
                if !NSApp.windows.contains(where: { $0.identifier?.rawValue.hasPrefix("main-") == true && $0.isVisible }) {
                    await store.refresh()
                    await store.refreshApprovals()
                    await store.syncComputerApprovalMode()
                }
                do { try await Task.sleep(for: .seconds(2)) } catch { break }
            }
        }
    }
}
struct NativeSettings:View {
    @ObservedObject var store:DesktopStore
    @AppStorage("italk.desktop.speechLocale", store: desktopNativePreferences()) private var language="zh-CN"
    @AppStorage(SpeechCorrection.preferenceKey, store: desktopNativePreferences()) private var correctSpeech=true
    @AppStorage(SpeechCorrection.vocabularyKey, store: desktopNativePreferences()) private var speechVocabulary=""
    var body:some View {
        VStack(alignment:.leading,spacing:0){
            if store.settingsPage == .models {
                DesktopModelCenter(store:store,library:store.library)
            }else if store.settingsPage == .skills {
                DesktopSkillCenter(store:store,library:store.skillLibrary)
            }else{
                ScrollView{
                    VStack(alignment:.leading,spacing:SettingsMetrics.sectionGap){pageBody}
                        .modifier(SettingsContentWidth())
                }.id(store.settingsPage).scrollIndicators(.automatic)
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
    }
    private func openPair(){
        store.openPair(inSettings: true)
    }
    private var micStatus:String {
        switch AVCaptureDevice.authorizationStatus(for:.audio){case .authorized:"已授权";case .denied,.restricted:"未授权";default:"未请求"}
    }
    private var recognitionStatus:String {
        switch SFSpeechRecognizer.authorizationStatus(){case .authorized:"已授权";case .denied,.restricted:"未授权";default:"未请求"}
    }
    @ViewBuilder var pageBody:some View {
        switch store.settingsPage {
        case .account:
            SettingsIdentity(title:"iTalk",subtitle:"本机功能无需登录")
            SettingsGroup("账号与安全"){
                SettingsRow(icon:"person.badge.key",title:"账号",detail:"桌面账号管理尚未接入"){Text("暂未登录").foregroundStyle(.secondary)}
                SettingsDivider()
                SettingsRow(icon:"iphone",title:"连接手机",detail:"使用已有 iTalk 连接服务"){Button("连接"){openPair()}}
            }
            SettingsGroup("智能助手"){
                SettingsRow(icon:"cpu",title:"模型中心"){Button("管理"){store.settingsPage = .models}}
                SettingsDivider()
                SettingsRow(icon:"waveform",title:"语音设置"){Button("打开"){store.settingsPage = .voice}}
            }
        case .models:
            DesktopModelCenter(store:store,library:store.library)
        case .engines:
            DesktopEngineSettings(store:store)
        case .cloud:
            DesktopCloudSettings(store:store,cloud:store.cloud)
        case .voice:
            SettingsGroup("语音识别"){
                SettingsRow(icon:"globe",title:"识别语言",detail:"音频只在本机识别"){
                    Picker("语言",selection:$language){Text("简体中文").tag("zh-CN");Text("English").tag("en-US")}.labelsHidden().frame(width:110)
                }
                SettingsDivider()
                SettingsRow(icon:"waveform",title:"本机识别",detail:"macOS 26+ 使用 SpeechAnalyzer，必要时安装系统语言资源"){Text("本地").foregroundStyle(.secondary)}
                SettingsDivider()
                SettingsRow(icon:"text.badge.checkmark",title:"自动纠错",detail:"仅在本机修正最终转写；超时保留原文"){
                    Toggle("自动纠错",isOn:$correctSpeech).labelsHidden()
                }
                if correctSpeech {
                    SettingsDivider()
                    SettingsRow(icon:"text.book.closed",title:"专有词汇",detail:"逗号分隔，下次录音时生效"){
                        TextField("例如 iTalk, Qwen",text:$speechVocabulary).frame(width:180)
                    }
                }
            }
            DesktopVoiceModelSettings(store:store,library:store.library)
            SettingsGroup("语音权限"){
                SettingsRow(icon:"mic",title:"麦克风"){Text(micStatus).foregroundStyle(.secondary)}
                SettingsDivider()
                SettingsRow(icon:"text.bubble",title:"语音识别"){Text(recognitionStatus).foregroundStyle(.secondary)}
                SettingsDivider()
                SettingsRow(icon:"lock.shield",title:"系统隐私设置"){Button("打开"){if let url=URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"){NSWorkspace.shared.open(url)}}}
            }
            SettingsNote("语音识别使用 macOS 本机语言资源，语音合成使用 iTalk 神经语音模型。两者分别管理，不会自动切换到云端。")
        case .skills:
            DesktopSkillCenter(store:store,library:store.skillLibrary)
        case .devices:
            SettingsIdentity(title:store.name,subtitle:store.online ? "本机连接服务运行中":"本机连接服务未启动",symbol:"laptopcomputer.and.iphone")
            SettingsGroup("已配对设备"){
                SettingsRow(icon:"laptopcomputer",title:"本机连接服务",detail:store.name){Text(store.online ? "运行中":"未启动").foregroundStyle(.secondary)}
                ForEach(store.devices){d in SettingsDivider();SettingsRow(icon:"iphone",title:d.name){SettingsStatus(text:"已配对",positive:true)}}
                SettingsDivider()
                SettingsRow(icon:"qrcode",title:"连接与管理手机"){Button("打开"){openPair()}}
            }
            SettingsGroup("跨设备同步"){
                ForEach(store.devices){d in
                    let all = store.sharedProfile?.phoneId==d.id && store.sharedProfile?.allAllowed==true
                    SettingsRow(icon:"iphone",title:d.name,detail:all ? store.sharedProfileStatus : "在已配对的手机上开启同步，Mac 自动跟随"){
                        Button(all ? "停止同步" : "同步全部"){
                            Task{await store.configureSharedProfile(all ? nil:d.id)}
                        }.disabled(store.profileConfiguring)
                    }
                }
                if store.sharedProfile?.enabled == true {
                    SettingsNote("技能：\(store.packageSyncStatus) · 聊天历史：\(store.historySyncStatus)")
                }
                SettingsNote("手机开启同步后，Mac 自动同步全部支持的内容，无需再次确认。系统权限、API 密钥和本机模型文件不会复制。")
            }
            SettingsGroup("持续在线"){
                SettingsRow(icon:"bolt.circle",title:"接电时保持在线",detail:"允许屏幕休眠；不阻止合盖、关机或电池休眠"){
                    Toggle("接电时保持在线",isOn:Binding(get:{store.personalNodeEnabled},set:{value in Task{await store.setPersonalNode(value)}})).labelsHidden().disabled(!store.online || store.personalNodeChanging)
                }
                SettingsDivider()
                SettingsRow(icon:"power",title:"电源保活",detail:"独立于单次任务") {Text(store.personalNodeAssertion ? "接电保活已申请":"未运行").foregroundStyle(.secondary)}
                SettingsDivider()
                SettingsRow(icon:"arrow.clockwise",title:"登录后启动 iTalk",detail:store.personalNodeLoginStatus){
                    Toggle("登录后启动 iTalk",isOn:Binding(get:{store.personalNodeLoginEnabled},set:{store.setPersonalNodeLogin($0)})).labelsHidden()
                }
                SettingsDivider()
                SettingsRow(icon:"cpu",title:"本地推理服务",detail:"关闭主窗口仍可运行，退出 App 会中断") {Text(store.personalNodeNativeAttached ? "已连接":"未连接").foregroundStyle(.secondary)}

                if let error=store.personalNodeError{SettingsNote(error)}
                SettingsNote("无需开放公网端口。Mac 保持开机、接电且登录时可提供模型推理；锁屏和系统安全限制仍适用于 Computer Use。")
            }
            SettingsGroup("网络连接"){DesktopRelaySettings(store:store)}
            SettingsGroup("服务维护"){
                SettingsRow(icon:"arrow.triangle.2.circlepath",title:"桌面对话服务",detail:store.protocolReady ? "协议已就绪":"需要更新协议"){
                    Button(store.installing ? "处理中…":store.online ? "更新":"启动"){Task{await store.install()}}.disabled(store.installing || store.runningTasks>0)
                }
            }
        case .privacy:
            SettingsGroup("本机数据"){
                SettingsRow(icon:"internaldrive",title:"对话历史",detail:"聊天记录存储在 Mac"){Button("打开目录"){store.openStorage()}}
                SettingsDivider()
                SettingsRow(icon:"mic",title:"语音识别",detail:"不会自动回退到云端识别"){Text("本地").foregroundStyle(.secondary)}
            }
            SettingsNote("自带 API Key 的请求直接发送给所选服务商。聊天历史、记忆及技能包可在设备设置中一键开启配对同步。系统权限与密钥始终保留在本机。")
            DesktopPairedMemorySettings(store:store)
        case .permissions:
            if !store.approvals.isEmpty{
                SettingsGroup("待确认操作"){
                    ForEach(store.approvals){a in
                        SettingsRow(icon:"exclamationmark.shield",title:a.tool,detail:a.summary){
                            HStack{Button("拒绝"){Task{await store.resolve(a,allow:false)}};Button("允许一次"){Task{await store.resolve(a,allow:true)}}}
                        }
                        if !a.detail.isEmpty {DisclosureGroup("操作详情"){Text(a.detail).font(.system(size:11,design:.monospaced)).textSelection(.enabled)}.padding(.horizontal,14).padding(.bottom,8)}
                    }
                }
            }
            DesktopComputerUseSettings(store:store)
            DesktopSkillPermissionSettings()
        case .diagnostics:
            SettingsGroup("运行状态"){
                SettingsRow(icon:"network",title:"连接服务"){SettingsStatus(text:store.online ? "已连接":"未连接",positive:store.online)}
                SettingsDivider()
                SettingsRow(icon:"bubble.left",title:"桌面对话"){SettingsStatus(text:store.modelReady ? "已就绪":"未选择可用模型",positive:store.modelReady)}
                SettingsDivider()
                SettingsRow(icon:"list.bullet",title:"运行任务"){Text(String(store.runningTasks)).monospacedDigit()}
                SettingsDivider()
                SettingsRow(icon:"cpu",title:"可用模型"){Text(String(store.models.count)).monospacedDigit()}
            }
            SettingsGroup("诊断"){
                SettingsRow(icon:"arrow.clockwise",title:"刷新状态"){Button("刷新"){Task{await store.refresh()}}}
                SettingsDivider()
                SettingsRow(icon:"doc.text",title:"Agent 日志"){Button("打开"){store.openAgentLog()}}
            }
        case .about:
            VStack(spacing:8){
                Image(nsImage:NSWorkspace.shared.icon(forFile:Bundle.main.bundlePath)).resizable().scaledToFit().frame(width:76,height:76)
                Text("iTalk").font(.title.weight(.semibold))
                Text("macOS 原生应用").font(.subheadline).foregroundStyle(.secondary)
            }.frame(maxWidth:.infinity).padding(.vertical,16)
            SettingsGroup("应用信息"){
                SettingsRow(icon:"info.circle",title:"版本"){Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0").foregroundStyle(.secondary)}
                SettingsDivider()
                SettingsRow(icon:"swift",title:"界面技术"){Text("SwiftUI / AppKit").foregroundStyle(.secondary)}
            }
        }
    }
}

// Compact native model library. Discover and manage are distinct, so older
// installed weights are never silently deleted when the catalog changes.
private struct DesktopModelCenter:View {
    @ObservedObject var store:DesktopStore
    @ObservedObject var library:DesktopLibrary
    @State private var category="chat"
    @State private var query=""
    private let tabs=[("chat","对话"),("vision","图像理解"),("speech","语音"),("image","图片生成"),("video","视频生成"),("downloads","下载管理")]
    @State private var quantFilter="全部"
    private var source:[ModelArtifact]{
        category=="downloads" ? library.managed:DesktopCatalog.byCategory[category] ?? []
    }
    private var quantities:[String]{
        ["全部"]+Array(Set(source.compactMap{DesktopCatalog.rowMetadata[$0.id]?.quant}.filter{!$0.isEmpty})).sorted()
    }
    private var visible:[ModelArtifact]{
        source.filter{a in
            guard let row=DesktopCatalog.rowMetadata[a.id] else{return false}
            return (query.isEmpty || a.displayName.localizedCaseInsensitiveContains(query) || row.family.localizedCaseInsensitiveContains(query)) && (quantFilter=="全部" || row.quant==quantFilter)
        }
    }
    var body:some View{
        let rows=visible
        VStack(spacing:0){
            header(count:rows.count)
                .modifier(SettingsContentWidth(top:16,bottom:12))
            Divider()
            ScrollView{
                LazyVStack(alignment:.leading,spacing:0){
                if library.discoveringModels {
                    HStack{ProgressView().controlSize(.small);Text("正在识别本机模型…").font(.system(size:12))}.padding(.bottom,12)
                }
                if !library.discoveredModels.isEmpty {
                    SettingsGroup("发现的本机模型 · 待校验"){
                        ForEach(library.discoveredModels){match in
                            VStack(alignment:.leading,spacing:6){
                                Text(match.artifact.displayName).font(.system(size:13,weight:.medium))
                                Text(match.folder.path).font(.system(size:10)).foregroundStyle(.secondary).lineLimit(2)
                                HStack{
                                    Button("导入"){library.importDiscovered(match,associate:false)}
                                    if !match.folder.path.hasPrefix(library.root.path+"/") {
                                        Button("关联原目录"){library.importDiscovered(match,associate:true)}
                                    }
                                    if library.status(match.artifact.id) == .verifying {ProgressView().controlSize(.mini)}
                                }.buttonStyle(.link).disabled(store.active || library.status(match.artifact.id) == .verifying)
                            }.padding(10)
                        }
                    }.padding(.bottom,14)
                }
                if rows.isEmpty{
                    Text("暂无模型").font(.system(size:12)).foregroundStyle(.secondary).frame(maxWidth:.infinity).padding(24)
                }
                ForEach(Array(rows.enumerated()),id:\.element.id){i,a in
                    VStack(spacing:0){
                        if i>0{Divider()}
                        DesktopArtifactRow(store:store,library:library,artifact:a).equatable()
                    }

                }
                footer.padding(.top,14)
                }.modifier(SettingsContentWidth(top:4))
            }.scrollIndicators(.automatic)
        }.task{
            await library.refresh()
            if !store.active{library.discoverExternalModels(chooseFolder:false)}
            // Keep discovery bounded to the visible model center; no full-disk background scan.
            while !Task.isCancelled {
                do{try await Task.sleep(for:.seconds(30))}catch{break}
                if !store.active && !library.discoveryDirectories.isEmpty{library.discoverExternalModels(chooseFolder:false)}
            }
        }
    }
    private func header(count:Int)->some View{
        VStack(alignment:.leading,spacing:14){
            HStack(spacing:10){
                Image(systemName:"desktopcomputer").font(.system(size:15)).foregroundStyle(.secondary)
                Text("Apple Silicon").font(.system(size:12,weight:.medium))
                Text("·").foregroundStyle(.tertiary)
                Text("\(Int(ProcessInfo.processInfo.physicalMemory/1_073_741_824)) GB").font(.system(size:12)).foregroundStyle(.secondary)
                Spacer()
                Button{Task{await library.refresh(force:true);await store.refresh()}}label:{Image(systemName:"arrow.clockwise").frame(width:28,height:28)}.buttonStyle(.plain).help("刷新")
                Button{library.openFolder()}label:{Image(systemName:"folder").frame(width:28,height:28)}.buttonStyle(.plain).help("模型目录")
                Menu {
                    Button("导入 / 关联外部模型…"){library.discoverExternalModels(chooseFolder:true)}
                    Button("发现本机下载目录中的模型"){library.discoverExternalModels(chooseFolder:false)}
                    Button("自动导入 iTalk 下载目录"){library.discoverExternalModels(chooseFolder:false,autoImport:true)}
                    Divider()
                    Button("添加自动发现目录…"){library.addDiscoveryDirectory(automaticallyAssociate:false)}
                    Button("添加自动关联目录…"){library.addDiscoveryDirectory(automaticallyAssociate:true)}
                    if !library.discoveryDirectories.isEmpty {
                        Menu("移除自动发现目录"){
                            ForEach(library.discoveryDirectories.keys.sorted(),id:\.self){path in
                                Button(path){library.forgetDiscoveryDirectory(path)}
                            }
                        }
                    }
                } label:{Image(systemName:"plus.circle").font(.system(size:18)).foregroundStyle(.blue)}
                    .menuStyle(.borderlessButton).fixedSize().disabled(library.discoveringModels || store.active)
            }.foregroundStyle(.secondary)
            Picker("模型分类", selection: $category) {
                ForEach(tabs, id: \.0) { tab in Text(tab.1).tag(tab.0) }
            }.pickerStyle(.segmented).labelsHidden()
                .onChange(of: category) { _, _ in quantFilter = "全部" }
            HStack(spacing: 10) {
                DesktopSettingsSearchField(placeholder: "搜索模型", text: $query).frame(height: 25)
                Picker("量化",selection:$quantFilter){ForEach(quantities,id:\.self){Text($0).tag($0)}}.frame(width:142)
            }
            HStack(spacing: 8) {
                Text(category == "image" || category == "video" ? "stable-diffusion.cpp · Metal" : category == "speech" ? "本地语音引擎" : "MLX / llama.cpp · 本地推理")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("引擎管理…") { store.settingsPage = .engines }
                    .controlSize(.small)
            }
            HStack(spacing:8){
                Spacer()
                Toggle("仅国内镜像入口",isOn:$library.domesticOnly).toggleStyle(.switch).controlSize(.mini).font(.system(size:11))
            }
            SettingsSectionHeading(title:category=="chat" ? "对话模型":category=="vision" ? "图像理解":category=="speech" ? "语音模型":category=="image" ? "图片生成":category=="video" ? "视频生成":"本机文件",detail:"\(count) 个版本")
        }
    }
    private var footer:some View{
        VStack(alignment:.leading,spacing:14){
            if category=="image" || category=="video"{
                let cloudModels=store.cloud.mediaChoices.filter{$0.isVideo == (category=="video")}
                SettingsGroup("云端生成"){
                    if cloudModels.isEmpty{
                        SettingsRow(icon:"key.horizontal",title:"连接服务商后使用云端模型"){Button("API Key"){store.settingsPage = .cloud}.buttonStyle(.link)}
                    }
                    ForEach(cloudModels){m in
                        SettingsRow(icon:m.isVideo ? "film":"photo",title:store.modelTitle(m),detail:"使用已有服务商 API Key"){
                            Button(store.model==m ? "已选择":"选择"){store.chooseModel(m)}.disabled(store.active)
                        }
                    }
                }
                SettingsNote("本机 Metal 推理 · 下载完整模型包后可直接生成。大型模型需要更多内存，尚未完成全部实机生成测试。")
            }
            if category=="chat" && query.isEmpty{
                let remote=store.models.filter{!["mlx","gguf","byok"].contains($0.backend) && !$0.isMedia}
                if !remote.isEmpty{
                    SettingsGroup("外部模型"){
                        ForEach(remote){m in SettingsRow(icon:"server.rack",title:store.modelTitle(m)){Button(store.model==m ? "已选择":"选择"){store.chooseModel(m)}.disabled(store.active)}}
                    }
                }
            }
            SettingsNote("生成模型优先魔搭原生接口，逐组件校验 SHA-256；镜像回退可能跳转海外 CDN，国内无代理完整下载待验证。")
            if let issue=library.issue{SettingsNote(issue)}
        }
    }
    private func pending(_ name:String,_ detail:String)->some View{
        HStack(spacing:10){
            Image(systemName:"cpu").font(.system(size:16)).foregroundStyle(.secondary).frame(width:30,height:30)
            VStack(alignment:.leading,spacing:4){Text(name).font(.system(size:13,weight:.medium));Text(detail).font(.system(size:11)).foregroundStyle(.secondary)}
            Spacer(minLength:6)
            Text("待适配").font(.system(size:11)).foregroundStyle(.tertiary)
        }.padding(.horizontal,12).frame(minHeight:60)
    }
}
private struct DesktopArtifactRow:View,Equatable {
    let store:DesktopStore
    let library:DesktopLibrary
    let artifact:ModelArtifact
    let status:DesktopLibrary.Status
    let selected:Bool
    let active:Bool
    let bundled:Bool
    let fitLabel:String
    let ggufReady:Bool
    let diffusionReady:Bool
    let linked:Bool
    @State private var confirmDelete=false
    @State private var showGeneration=false
    init(store:DesktopStore,library:DesktopLibrary,artifact a:ModelArtifact){
        self.store=store;self.library=library;self.artifact=a
        status=library.status(a.id);active=store.active;bundled=library.isBundled(a.id);fitLabel=library.fit(a)
        ggufReady=library.ggufReady;diffusionReady=library.diffusionReady
        linked=library.linkedDirectories[a.id] != nil
        if DesktopCatalog.downloadOnly(a) || DesktopCatalog.mediaRecipe(a) != nil{selected=false}
        else if a.role == .speechSynthesis{selected=library.speechID==a.id && status == .installed}
        else if a.role == .visionModel{selected=library.effectiveScreenVisionID==a.id && status == .installed}
        else{selected=store.model?.backend==DesktopCatalog.backend(a) && store.model?.name==a.id}
    }
    nonisolated static func ==(lhs:Self,rhs:Self)->Bool{
        lhs.store === rhs.store && lhs.library === rhs.library && lhs.artifact.id==rhs.artifact.id && lhs.artifact.version==rhs.artifact.version && lhs.status==rhs.status && lhs.selected==rhs.selected && lhs.active==rhs.active && lhs.bundled==rhs.bundled && lhs.fitLabel==rhs.fitLabel && lhs.ggufReady==rhs.ggufReady && lhs.diffusionReady==rhs.diffusionReady && lhs.linked==rhs.linked
    }
    private var a:ModelArtifact{artifact}
    private var meta:DesktopCatalog.RowMetadata{DesktopCatalog.rowMetadata[a.id]!}
    private func bytes(_ n:Int64)->String{ByteCountFormatter.string(fromByteCount:n,countStyle:.file)}
    private var name:String{meta.family}
    private var glyph:String{
        switch meta.category{case "speech":"waveform";case "vision":"eye";case "image":"photo";case "video":"film";default:"cpu"}
    }
    private var hasPartial:Bool{
        switch status{case .missing(let n),.failed(_,let n):return n>0;default:return false}
    }
    var body:some View{
        VStack(alignment:.leading,spacing:7){
            HStack(spacing:10){
                DesktopSettingsGlyph(symbol:glyph)
                VStack(alignment:.leading,spacing:4){
                    HStack(spacing:6){
                        Text(name).font(.system(size:13,weight:.medium)).lineLimit(2)
                        if !meta.quant.isEmpty{
                            Text(meta.quant).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                    HStack(spacing:5){
                        Text(meta.sizeLabel)
                        Text("·")
                        Text(bundled ? "内置":fitLabel)
                        if linked{Text("· 外部关联")}
                        if meta.engine=="gguf"{Text("· GGUF")}
                    }.font(.system(size:11)).foregroundStyle(.secondary)
                }
                Spacer(minLength:6)
                action.frame(width:64)
                if !bundled{
                    Menu {
                        if status == .installed {
                            Button(linked ? "移除关联":"删除模型",role:.destructive){confirmDelete=true}.disabled(active)
                        } else {
                            Button("导入本机文件夹…"){library.importVerified(a)}.disabled(active)
                            if hasPartial { Button("清除未完成下载",role:.destructive){confirmDelete=true} }
                        }
                    } label: {
                        Image(systemName:"ellipsis.circle").font(.system(size:15))
                    }.menuStyle(.borderlessButton).fixedSize().help("更多操作")
                }else{Color.clear.frame(width:26,height:28)}
            }.frame(minHeight:44)
            switch status{
            case .downloading(let f,let source,let speed):
                ProgressView(value:f).tint(.blue)
                HStack{Text(source).lineLimit(1);Spacer();Text("\(Int(f*100))%");if let speed,speed>0{Text(bytes(Int64(speed))+"/s")}}.font(.system(size:11)).foregroundStyle(.secondary)
            case .verifying:Text("校验中…").font(.system(size:11)).foregroundStyle(.secondary)
            case .failed(let reason,let partial):Text(reason+(partial>0 ? " · 已保留 "+bytes(partial):"")).font(.system(size:11)).foregroundStyle(.secondary)
            case .missing(let partial):if partial>0{Text("已下载 "+bytes(partial)).font(.system(size:11)).foregroundStyle(.secondary)}
            case .installed:EmptyView()
            }
        }.padding(.vertical,8)
        .sheet(isPresented:$showGeneration){DesktopMediaGenerationView(artifact:a,library:library)}
        .confirmationDialog(linked ? "移除关联？原始文件不会删除。":status == .installed ? "删除模型？":"清除未完成下载？",isPresented:$confirmDelete){
            Button(linked ? "移除关联":"删除",role:.destructive){if library.installed(a.id){Task{await library.remove(a)}}else{library.discardPartial(a)}};Button("取消",role:.cancel){}
        }
    }
    @ViewBuilder private var action:some View{
        switch status{
        case .installed:
            if meta.engine=="gguf" && !ggufReady{actionButton("装引擎"){store.settingsPage = .engines}}
            else if DesktopCatalog.mediaRecipe(a) != nil && !diffusionReady{actionButton("装引擎"){store.settingsPage = .engines}}
            else if DesktopCatalog.mediaRecipe(a) != nil{actionButton("生成"){showGeneration=true}.disabled(active || !diffusionReady)}
            else if DesktopCatalog.downloadOnly(a){Text("已下载").font(.system(size:11)).foregroundStyle(.secondary)}
            else if selected{Image(systemName:"checkmark.circle.fill").font(.system(size:17)).foregroundStyle(Color.blue).help("已选择")}
            else{actionButton("选择"){if a.role == .speechSynthesis || a.role == .visionModel{library.choose(a)}else{store.chooseModel(DesktopModelChoice(backend:DesktopCatalog.backend(a),name:a.id))}}.disabled(active)}
        case .downloading:actionButton("暂停"){library.pause(a.id)}
        case .verifying:ProgressView().controlSize(.mini)
        case .missing(let n),.failed(_,let n):actionButton(n>0 ? "继续":"下载"){library.download(a)}
        }
    }
    private func actionButton(_ title:String,action:@escaping()->Void)->some View{
        Button(title, action: action).buttonStyle(.bordered).controlSize(.regular)
    }
}
private struct DesktopVoiceModelSettings:View{
    @ObservedObject var store:DesktopStore
    @ObservedObject var library:DesktopLibrary
    var body:some View{
        SettingsGroup("语音合成"){
            ForEach(library.artifacts.filter{$0.role == .speechSynthesis}){a in
                DesktopArtifactRow(store:store,library:library,artifact:a).equatable()
                SettingsDivider()
            }
            SettingsRow(icon:"person.wave.2",title:"声线"){
                Picker("声线",selection:Binding(get:{library.voiceID},set:{library.chooseVoice($0)})){
                    ForEach(library.voices,id:\.0){v in Text(v.1).tag(v.0)}
                }.labelsHidden().disabled(store.active || !library.installed(library.speechID))
            }
        }
    }
}

/// macOS is the sole authority for TCC permissions. The iTalk switch only
/// controls the existing, short-lived local application share.
private enum DesktopPrivacyPane: String, Identifiable {
    case accessibility = "Privacy_Accessibility"
    case screen = "Privacy_ScreenCapture"
    case microphone = "Privacy_Microphone"
    case speech = "Privacy_SpeechRecognition"
    case localNetwork = "Privacy_LocalNetwork"
    case calendars = "Privacy_Calendars"
    case reminders = "Privacy_Reminders"
    case contacts = "Privacy_Contacts"
    case photos = "Privacy_Photos"
    case location = "Privacy_LocationServices"
    case bluetooth = "Privacy_Bluetooth"
    case inputMonitoring = "Privacy_ListenEvent"
    case automation = "Privacy_Automation"
    case filesAndFolders = "Privacy_FilesAndFolders"
    case fullDisk = "Privacy_AllFiles"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .accessibility: "辅助功能"
        case .screen: "屏幕与系统音频录制"
        case .microphone: "麦克风"
        case .speech: "语音识别"
        case .localNetwork: "本地网络"
        case .calendars: "日历"
        case .reminders: "提醒事项"
        case .contacts: "通讯录"
        case .photos: "照片"
        case .location: "定位服务"
        case .bluetooth: "蓝牙"
        case .inputMonitoring: "输入监控"
        case .automation: "自动化"
        case .filesAndFolders: "文件与文件夹"
        case .fullDisk: "完全磁盘访问"
        }
    }
    var symbol: String {
        switch self {
        case .accessibility: "hand.point.up.left"
        case .screen: "macwindow"
        case .microphone: "mic"
        case .speech: "waveform"
        case .localNetwork: "network"
        case .calendars: "calendar"
        case .reminders: "checklist"
        case .contacts: "person.crop.rectangle"
        case .photos: "photo.on.rectangle"
        case .location: "location"
        case .bluetooth: "antenna.radiowaves.left.and.right"
        case .inputMonitoring: "keyboard"
        case .automation: "gearshape.2"
        case .filesAndFolders: "folder"
        case .fullDisk: "internaldrive"
        }
    }
    @discardableResult func open() -> Bool {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + rawValue) else { return false }
        return NSWorkspace.shared.open(url)
    }
}

// Native, draggable authorization guide; it never edits the system's
// privacy database, changes permissions or clicks the system toggle.
@MainActor private final class DesktopPermissionGuide: NSObject, ObservableObject, NSWindowDelegate {
    private var panel: NSPanel?
    func show(_ pane: DesktopPrivacyPane, executable: URL?, check: @escaping @MainActor () async -> Bool) {
        close()
        let target = executable ?? Bundle.main.bundleURL
        let helperName = "iTalk Desktop"
        let view = VStack(alignment:.leading,spacing:16) {
            HStack(spacing:12) {
                DesktopSettingsGlyph(symbol:pane.symbol)
                VStack(alignment:.leading,spacing:4) {
                    Text("授权" + pane.title).font(.system(size:17,weight:.semibold))
                    Text("在 macOS 系统设置中完成授权").font(.system(size:12)).foregroundStyle(.secondary)
                }
                Spacer()
            }
            VStack(alignment:.leading,spacing:12) {
                HStack(spacing:12) {
                    Image(nsImage:NSWorkspace.shared.icon(forFile:target.path))
                        .resizable().scaledToFit().frame(width:40,height:40)
                    VStack(alignment:.leading,spacing:4) {
                        Text(helperName).font(.system(size:14,weight:.medium))
                        Text("将此项目拖入右侧授权列表").font(.system(size:11)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName:"arrow.up.right").font(.system(size:18)).foregroundStyle(.secondary)
                }
                .padding(12)
                .background(Color.primary.opacity(0.055),in:RoundedRectangle(cornerRadius:10))
                .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(Color.primary.opacity(0.12),style:StrokeStyle(lineWidth:1,dash:[5,4])))
                .onDrag { NSItemProvider(object:target as NSURL) }
                Text("1. 在系统列表中添加对应项目。\n2. 打开系统授权开关，必要时验证身份。\n3. 返回 iTalk，确认实际权限状态。")
                    .font(.system(size:12)).foregroundStyle(.secondary).lineSpacing(5)
                    .fixedSize(horizontal:false,vertical:true)
                if executable != nil {
                    SettingsNote("只授权 iTalk Desktop；以实际权限检测结果为准。")
                }
            }
            HStack {
                Button("打开系统设置"){pane.open()}.buttonStyle(.link)
                Spacer()
                Button("关闭"){self.close()}
                Button("重新检测"){Task{if await check(){self.close()}}}
                    .buttonStyle(.borderedProminent)
            }
        }.padding(20).frame(width:370)
        let host = NSHostingController(rootView:view)
        let p = NSPanel(contentRect:NSRect(x:0,y:0,width:410,height:310),
                        styleMask:[.titled,.closable,.utilityWindow,.nonactivatingPanel],
                        backing:.buffered,defer:false)
        p.title = "iTalk · 系统授权"
        p.contentViewController = host
        p.isFloatingPanel = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.delegate = self
        p.collectionBehavior = [.moveToActiveSpace]
        p.center()
        if let screen = NSScreen.main?.visibleFrame {
            let size=p.frame.size
            p.setFrameOrigin(NSPoint(x:screen.minX+24,y:screen.midY-size.height/2))
        }
        panel=p
        pane.open()
        p.orderFrontRegardless()
    }
    func close(){panel?.orderOut(nil);panel=nil}
    func windowWillClose(_ notification:Notification){panel=nil}
}

private struct DesktopComputerUseSettings: View {
    @ObservedObject var store:DesktopStore
    private struct Target: Identifiable { let id:String;let name:String }
    private enum SetupStep:CaseIterable {
        case accessibility,screen,eventSynthesizing,microphone,speech,capture
        var title:String{
            switch self{
            case .accessibility:"辅助功能"
            case .screen:"屏幕录制"
            case .eventSynthesizing:"键鼠操作"
            case .microphone:"麦克风"
            case .speech:"语音识别"
            case .capture:"实际截图验证"
            }
        }
        var pane:DesktopPrivacyPane{
            switch self{
            case .accessibility,.eventSynthesizing:.accessibility
            case .screen,.capture:.screen
            case .microphone:.microphone
            case .speech:.speech
            }
        }
    }
    @State private var setupRequested=false
    @State private var setupStep:SetupStep?
    @State private var advancing=false
    @State private var openingError:String?
    @State private var permissionCheckError:String?
    @State private var refreshError:String?
    @State private var revision=0
    @State private var apps:[Target]=[]
    @State private var pendingShare:Target?
    @State private var confirmShare=false
    @State private var shared=""
    @State private var expiresAt:Date?
    @State private var persistentShare=false
    @State private var installed=false
    @State private var accessibility=false
    @State private var screenRecording=false
    @State private var appAccessibility=AXIsProcessTrusted()
    @State private var appScreenRecording=CGPreflightScreenCaptureAccess()
    @State private var eventSynthesizing=CGPreflightPostEventAccess()
    @State private var captureVerified=false
    @State private var ready=false
    @State private var busy=false
    @State private var checking=false
    @State private var error:String?
    @State private var mic=AVCaptureDevice.authorizationStatus(for:.audio)
    @State private var speech=SFSpeechRecognizer.authorizationStatus()
    private var computerGranted:Bool{appAccessibility && appScreenRecording && eventSynthesizing}
    private var voiceGranted:Bool{mic == .authorized && speech == .authorized}
    private var computerAvailable:Bool{ready && installed && permissionCheckError == nil && accessibility && screenRecording && computerGranted}
    private var computerReady:Bool{computerAvailable && captureVerified}
    private var active:Bool{computerAvailable && !shared.isEmpty && (persistentShare || (expiresAt ?? .distantPast)>Date())}
    private var missingSteps:[SetupStep]{SetupStep.allCases.filter{!granted($0)}}
    private var sharedName:String{shared=="*" ? "全部普通应用":apps.first(where:{$0.id==shared})?.name ?? shared}
    private var shareDetail:String{
        if !shared.isEmpty{return sharedName+(active ? (persistentShare ? " · 持续共享":" · 临时共享"):" · 当前不可用")}
        if !computerGranted{return "请先完成电脑控制的系统授权"}
        if !computerAvailable{return "控制引擎未就绪，请重新检测"}
        if !captureVerified{return "需完成实际截图验证"}
        if store.devices.isEmpty{return "请先连接个人手机"}
        if store.devices.count==1{return "默认持续共享全部普通应用给已配对的个人设备，可随时停止"}
        return "已配对多台设备，持续共享须绑定唯一个人设备"
    }
    private var computerDetail:String{
        if !computerGranted{return "观察屏幕、点击、输入与快捷键"}
        if !ready || !installed || permissionCheckError != nil || !accessibility || !screenRecording{return "系统已授权，控制引擎待检测"}
        if !captureVerified{return "系统已授权，需验证实际屏幕捕获"}
        return "屏幕观察与键鼠操作已就绪"
    }
    var body:some View{
        VStack(alignment:.leading,spacing:16){
            HStack(spacing:12){
                Text("一次准备，按需使用。").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button{Task{await refresh()}}label:{
                    if checking{ProgressView().controlSize(.small)}
                    else{Label("重新检测", systemImage:"arrow.clockwise")}
                }.disabled(checking || busy || advancing)
            }
            SettingsGroup("基本权限"){
                SettingsRow(icon:"display",title:"电脑控制",detail:computerDetail){
                    status(computerReady ? "已就绪":computerGranted ? "待检测":"待授权",ok:computerReady)
                }
                SettingsDivider()
                SettingsRow(icon:"waveform",title:"语音对话",detail:"麦克风与语音识别"){
                    status(voiceGranted ? "已就绪":"待授权",ok:voiceGranted)
                }
                if !missingSteps.isEmpty || setupRequested{
                    SettingsDivider()
                    VStack(alignment:.leading,spacing:10){
                        if let step=setupStep{
                            HStack(spacing:8){
                                if advancing{ProgressView().controlSize(.small)}
                                Text("当前："+step.title).font(.system(size:13,weight:.medium))
                                Spacer()
                                Text("已完成 "+String(SetupStep.allCases.count-missingSteps.count)+"/"+String(SetupStep.allCases.count)).font(.system(size:11)).foregroundStyle(.secondary)
                            }
                            SettingsNote(step == .capture ? "验证整屏和 Finder 窗口截图。macOS 可能显示额外的屏幕与音频访问确认；截图仅在本机验证，不保存、不发送、不录音。" : "在 macOS 弹窗或系统设置中允许 iTalk，返回后自动检查并继续。若未生效，可返回此处继续；必要时重启应用。")
                            HStack{
                                if !advancing{
                                    Button("打开系统设置"){openPane(step.pane)}.buttonStyle(.borderless)
                                }
                                Spacer()
                                Button("暂不设置"){setupRequested=false;setupStep=nil;openingError=nil}.disabled(advancing)
                                Button("继续"){Task{await advanceSetup()}}.buttonStyle(.borderedProminent).disabled(advancing || checking)
                            }
                        }else{
                            HStack{
                                SettingsNote("仅请求缺少的权限，并验证真实截图；已授权项目自动跳过。截图不保存或发送。")
                                Button(missingSteps == [.capture] ? "验证权限":"完成授权"){setupRequested=true;Task{await advanceSetup()}}.buttonStyle(.borderedProminent).disabled(checking || busy || advancing)
                            }
                        }
                        if let openingError{SettingsNote(openingError)}
                    }.padding(14)
                }
            }
            SettingsGroup("无人值守访问"){
                SettingsRow(icon:"display.and.arrow.down",title:"远程桌面授权",detail:"Apple 持续屏幕捕获需要单独审批；普通屏幕录制授权不代表持续访问已获准。"){
                    Button("检查系统设置"){
                        if let url=URL(string:"x-apple.systempreferences:com.apple.preference.security"){NSWorkspace.shared.open(url)}
                    }
                }
                SettingsNote("在隐私与安全性 → 远程桌面中检查 iTalk Desktop。若没有此项目，当前构建可能尚未取得 Apple 的持续捕获权限。不能从手机远程授予。")
            }
            SettingsGroup("特殊系统授权") {
                ForEach([DesktopPrivacyPane.inputMonitoring,.automation,.filesAndFolders,.fullDisk,.localNetwork]) { pane in
                    SettingsRow(icon:pane.symbol,title:pane.title,detail:pane == .inputMonitoring ? "监听输入事件，与发送键鼠事件不同；普通远程操作不要求开启。" : "按实际功能需要在系统设置中确认，不要求全部开启。") {
                        HStack(spacing:8) {
                            Text(pane == .inputMonitoring ? (CGPreflightListenEventAccess() ? "已授权":"未授权") : "系统确认")
                                .font(.system(size:11)).foregroundStyle(.secondary)
                            Button("管理"){pane.open()}
                        }.buttonStyle(.bordered).controlSize(.small)
                    }
                }
                SettingsNote("自动化按目标应用授权，文件权限按目录授权，完全磁盘访问不作为默认运行条件。没有公开、可靠的被动检测接口时，不将状态认定为已授权。")
            }
            SettingsGroup("设备与共享"){
                SettingsRow(icon:"iphone.and.arrow.forward",title:"手机连接",detail:store.online ? (store.devices.isEmpty ? "连接服务已就绪，尚未配对": "连接服务已就绪 · 已配对 "+String(store.devices.count)+" 台设备"):"连接服务未就绪"){
                    Menu{
                        Button("连接手机"){store.openPair(inSettings: true)}
                        Button("管理本地网络权限"){DesktopPrivacyPane.localNetwork.open()}
                        Button("重新检测"){Task{await store.refresh();await refresh()}}
                    }label:{Text("管理")}
                    .menuStyle(.borderlessButton).fixedSize()
                }
                SettingsDivider()
                SettingsRow(icon:"macwindow",title:"应用共享",detail:shareDetail){
                    if busy{ProgressView().controlSize(.small)}
                    else if !shared.isEmpty{Button("停止共享"){Task{await change(nil)}}}
                    else if computerReady && !store.devices.isEmpty{
                        HStack(spacing:8){
                            if store.devices.count==1{
                                Button("启用全部应用共享"){Task{await change("*",persistent:true)}}
                                    .buttonStyle(.borderedProminent)
                            }
                            Menu{
                                Button("全部普通应用 · 临时共享"){pendingShare=Target(id:"*",name:"全部普通应用");confirmShare=true}
                                Divider()
                                ForEach(apps){app in Button(app.name){pendingShare=app;confirmShare=true}}
                                Divider()
                                Button("刷新应用列表"){refreshApps()}
                            }label:{Text("其他范围")}.menuStyle(.borderlessButton).fixedSize()
                        }
                    }else if computerAvailable && !captureVerified{
                        Button("验证权限"){Task{await verifyShareCapture()}}.disabled(checking || advancing || busy)
                    }else if computerReady && store.devices.isEmpty{
                        Button("连接手机"){store.openPair(inSettings:true)}
                    }else{Button("重新检测"){Task{await refresh()}}.disabled(checking || advancing)}
                }
            }
            if let error{SettingsNote(error)}
            if let refreshError{SettingsNote(refreshError)}
            if let permissionCheckError{SettingsNote("控制引擎："+permissionCheckError)}
            SettingsNote("macOS 授权由你确认。设备共享和操作审批仍独立生效。")
        }.task{
            refreshApps()
            await refresh()
        }.onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)){_ in
            Task{
                refreshApps()
                await refresh()
                // Continue only after an explicitly started setup step has
                // actually been granted. Never repeat a denied prompt on focus.
                if setupRequested,let step=setupStep,granted(step),!advancing{await advanceSetup()}
            }
        }.onDisappear{setupRequested=false;setupStep=nil}
        .confirmationDialog("共享 \(pendingShare?.name ?? "应用")？",isPresented:$confirmShare,titleVisibility:.visible){
            if let target=pendingShare{
                if store.devices.count==1 && target.id != "*"{
                    Button("持续共享给当前个人设备"){Task{await change(target.id,persistent:true)}}
                }
                Button("共享 30 分钟"){Task{await change(target.id)}}
            }
            Button("取消",role:.cancel){}
        }message:{Text("持续共享仅绑定当前唯一已配对的个人设备，可随时停止。系统安全界面和受保护应用不在共享范围内。操作仍遵循原有审批设置。")}
    }
    private func status(_ label:String,ok:Bool)->some View{
        HStack(spacing:5){
            Image(systemName:ok ? "checkmark.circle.fill":"circle").foregroundStyle(ok ? Color.green:Color.secondary)
            Text(label).foregroundStyle(.secondary)
        }.font(.system(size:11,weight:.medium))
    }
    private func granted(_ step:SetupStep)->Bool{
        switch step{
        case .accessibility:appAccessibility
        case .screen:appScreenRecording
        case .eventSynthesizing:eventSynthesizing
        case .microphone:mic == .authorized
        case .speech:speech == .authorized
        case .capture:captureVerified
        }
    }
    private func readSystem(){
        appAccessibility=AXIsProcessTrusted()
        appScreenRecording=CGPreflightScreenCaptureAccess()
        eventSynthesizing=CGPreflightPostEventAccess()
        mic=AVCaptureDevice.authorizationStatus(for:.audio)
        speech=SFSpeechRecognizer.authorizationStatus()
        captureVerified=store.nativeBridge.captureVerified
    }
    @MainActor private func advanceSetup() async{
        guard setupRequested,!advancing else{return}
        advancing=true;defer{advancing=false}
        openingError=nil
        readSystem()
        while setupRequested,!Task.isCancelled,let step=missingSteps.first{
            setupStep=step
            var openSettings=true
            switch step{
            case .accessibility:
                let key=kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                _=AXIsProcessTrustedWithOptions([key:true] as CFDictionary)
            case .screen:_=CGRequestScreenCaptureAccess()
            case .eventSynthesizing:_=CGRequestPostEventAccess()
            case .microphone:
                if mic == .notDetermined{
                    _=await AVCaptureDevice.requestAccess(for:.audio)
                    openSettings=false
                }else if mic == .restricted{
                    openingError="麦克风访问受系统限制。";return
                }
            case .speech:
                if speech == .notDetermined{
                    _=await withCheckedContinuation{(c:CheckedContinuation<SFSpeechRecognizerAuthorizationStatus,Never>) in
                        SFSpeechRecognizer.requestAuthorization{c.resume(returning:$0)}
                    }
                    openSettings=false
                }else if speech == .restricted{
                    openingError="语音识别受系统限制。";return
                }
            case .capture:
                do{try await store.nativeBridge.verifyCapturePermission()}
                catch{openingError=error.localizedDescription;readSystem();return}
                openSettings=false
            }
            readSystem()
            guard setupRequested,!Task.isCancelled else{return}
            if granted(step){continue}
            if openSettings{openPane(step.pane)}
            return // Await user's confirmation; no polling or repeat prompts.
        }
        setupStep=nil;setupRequested=false
        await refresh()
    }
    private func openPane(_ pane:DesktopPrivacyPane){
        openingError=pane.open() ? nil:"请手动打开系统设置 → 隐私与安全性 → "+pane.title
    }
    private func refreshApps(){
        let rows=NSWorkspace.shared.runningApplications.compactMap{app -> Target? in
            guard app.activationPolicy == .regular,let id=app.bundleIdentifier,let name=app.localizedName,
                  id.range(of:"systempreferences|securityagent|loginwindow|keychain|password|authenticator|terminal|iterm|italk|remote.?desktop",options:[.regularExpression,.caseInsensitive]) == nil else{return nil}
            return Target(id:id,name:name)
        }
        var seen=Set<String>()
        apps=rows.filter{seen.insert($0.id).inserted}.sorted{$0.name.localizedStandardCompare($1.name) == .orderedAscending}
    }
    private func update(_ row:[String:Any]){
        guard row["type"] as? String == "computer_use_status" else{ready=false;return}
        installed=DesktopCuaRuntime.packaged && (row["installed"] as? Bool ?? false)
        permissionCheckError=row["permissionCheckError"] as? String
        accessibility=row["accessibility"] as? Bool ?? false
        screenRecording=row["screenRecording"] as? Bool ?? false
        readSystem()
        shared=row["sharedApplication"] as? String ?? ""
        expiresAt=(row["expiresAt"] as? Double).map{Date(timeIntervalSince1970:$0/1000)}
        persistentShare=row["persistent"] as? Bool ?? false
        ready=true
    }
    @MainActor private func verifyShareCapture() async{
        guard !checking,!busy,!advancing else{return}
        advancing=true;defer{advancing=false}
        do{try await store.nativeBridge.verifyCapturePermission();openingError=nil;error=nil}
        catch{self.error=error.localizedDescription}
        await refresh()
    }
    private func change(_ app:String?,persistent:Bool=false) async{
        guard !busy else{return}
        busy=true;revision+=1;defer{busy=false}
        do{update(try await AgentSocket.request(["op":"computer_use_share","app":app as Any? ?? NSNull(),"persistent":persistent]));error=nil;refreshError=nil}
        catch{self.error=error.localizedDescription;ready=false}
    }
    private func refresh() async{
        readSystem()
        guard !checking,!busy else{return}
        checking=true;defer{checking=false}
        let current=revision
        do{
            let row=try await AgentSocket.request(["op":"computer_use_status"])
            guard current==revision else{return}
            update(row);refreshError=nil
        }catch{
            guard current==revision else{return}
            ready=false;refreshError="无法检测后台权限，请检查连接服务。"
        }
    }
}

/// Inspect permissions without fetching personal data or prompting. Each grant
/// is explicitly initiated by the person; internal tool switches remain separate.
private struct DesktopSkillPermissionSettings: View {
    private struct Entry: Identifiable {
        let id:SystemPermission
        let pane:DesktopPrivacyPane?
        let detail:String
        var symbol:String{pane?.symbol ?? "bell"}
    }
    private let entries:[Entry] = [
        .init(id:.calendar,pane:.calendars,detail:"查询和管理日程"),
        .init(id:.reminders,pane:.reminders,detail:"读取、创建和完成提醒事项"),
        .init(id:.contacts,pane:.contacts,detail:"按请求查找和管理联系人"),
        .init(id:.photos,pane:.photos,detail:"读取已允许访问的照片与视频"),
        .init(id:.photosAddOnly,pane:.photos,detail:"仅向相册保存图片或视频"),
        .init(id:.location,pane:.location,detail:"附近地点、天气与路线"),
        .init(id:.bluetooth,pane:.bluetooth,detail:"按请求发现附近 BLE 设备"),
        .init(id:.notifications,pane:nil,detail:"iTalk 自己的通知，不读取其他应用通知")
    ]
    @State private var expanded=false
    @State private var states:[SystemPermission:PermissionState]=[:]
    @State private var requesting:SystemPermission?
    @State private var checking=false
    private let authority=ApplePermissionAuthority(switches:{_ in true})
    var body:some View{
        SettingsGroup("其他权限"){
            Button{
                withAnimation(.easeInOut(duration:0.16)){expanded.toggle()}
            }label:{
                SettingsRow(icon:"lock.shield",title:"按需授权",detail:"日历、联系人、照片等可在使用时授权"){
                    Image(systemName:expanded ? "chevron.down":"chevron.right").foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if expanded{
                ForEach(entries){entry in
                    SettingsDivider()
                    SettingsRow(icon:entry.symbol,title:entry.id.settingsLabel,detail:entry.detail){
                        HStack(spacing:8){
                            Text(label(states[entry.id])).font(.system(size:11)).foregroundStyle(states[entry.id] == .granted ? Color.green:Color.secondary)
                            if requesting == entry.id{ProgressView().controlSize(.small)}
                            else if states[entry.id] == .notDetermined{
                                Button("授权"){Task{await request(entry.id)}}.disabled(requesting != nil || checking)
                            }else if let pane=entry.pane{
                                Button("管理"){pane.open()}
                            }else{
                                Button("管理"){if let url=URL(string:"x-apple.systempreferences:com.apple.Notifications-Settings.extension"){NSWorkspace.shared.open(url)}}
                            }
                        }.buttonStyle(.bordered).controlSize(.small)
                    }
                }
                SettingsDivider()
                SettingsRow(icon:"arrow.clockwise",title:"检查授权状态"){
                    Button("检查"){Task{await refresh()}}.disabled(checking || requesting != nil)
                }
            }
        }.onChange(of:expanded){_,value in if value{Task{await refresh()}}}
            .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)){_ in
                if expanded{Task{await refresh()}}
            }
    }
    private func label(_ state:PermissionState?)->String{
        guard let state else{return "待检测"}
        switch state{
        case .granted:return "已授权"
        case .limited:return "部分授权"
        case .notDetermined:return "尚未请求"
        case .denied:return "未授权"
        case .restricted:return "系统限制"
        case .unsupported:return "不支持"
        case .unknownByDesign:return "系统不公开状态"
        }
    }
    private func refresh() async{
        guard !checking,requesting == nil else{return}
        checking=true;defer{checking=false}
        for entry in entries{states[entry.id]=await authority.status(entry.id)}
    }
    private func request(_ permission:SystemPermission) async{
        guard requesting == nil,states[permission] == .notDetermined else{return}
        requesting=permission
        states[permission]=await authority.request(permission)
        requesting=nil
        await refresh()
    }
}


private struct DesktopPairedMemorySettings: View {
    @ObservedObject var store: DesktopStore
    @State private var draft=""
    var body: some View {
        VStack(alignment:.leading,spacing:SettingsMetrics.sectionGap){
        SettingsGroup("记忆"){
            SettingsRow(icon:"brain",title:"使用记忆"){Toggle("",isOn:Binding(get:{store.memorySettings.enabled},set:{v in var m=store.memorySettings;m.enabled=v;Task{await store.setMemorySettings(m)}})).labelsHidden()}
            SettingsDivider()
            SettingsRow(icon:"sparkles",title:"自动学习"){Toggle("",isOn:Binding(get:{store.memorySettings.learnAutomatically},set:{v in var m=store.memorySettings;m.learnAutomatically=v;Task{await store.setMemorySettings(m)}})).labelsHidden()}
        }
        SettingsGroup("记忆记录"){
            HStack{TextField("添加一条记忆",text:$draft);Button("添加"){let t=draft;draft="";Task{await store.addMemory(t)}}.disabled(draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)}.padding(12)
            ForEach(store.memoryItems){m in
                SettingsDivider()
                HStack{Text(m.text).textSelection(.enabled);Spacer();Button("删除",role:.destructive){Task{await store.deleteMemory(m.id)}}}.padding(12)
            }
        }}.task{await store.refreshMemory()}
    }
}

private struct DesktopRelaySettings: View {
    @ObservedObject var store:DesktopStore
    @State private var editing=false
    @State private var address=""
    var body:some View {
        VStack(spacing:8){
            SettingsRow(icon:"network",title:"跨网络连接",detail:"首次确认配对后自动准备，仅允许授权设备；必要时使用免费的加密中继。公共发现会公开节点地址，可随时关闭。") {
                HStack(spacing:8){Text(store.irohReady ? (store.irohRelayOnline ? "可用":"仅直连 · 中继未就绪") : store.irohEnabled ? "启动中":"未启用").foregroundStyle(.secondary)
                    Toggle("",isOn:Binding(get:{store.irohEnabled},set:{enabled in Task{await store.setIroh(enabled)}})).labelsHidden().disabled(!store.online || store.irohChanging)
                }
            }
            SettingsDivider()
            SettingsRow(icon:"point.3.connected.trianglepath.dotted",title:"高级连接设置",detail:store.relayCustomURL ?? "可选；普通配对无需填写域名") {
                HStack(spacing:10){
                    Text(store.relayOnline ? "已连接":store.relayURL == nil ? "未启用":"连接中").foregroundStyle(.secondary)
                    Button("高级"){address=store.relayCustomURL ?? "";editing=true}.disabled(!store.online || store.relayChanging)
                }
            }
        }.sheet(isPresented:$editing){
            VStack(alignment:.leading,spacing:14){
                Text("高级 · 自建中继").font(.headline)
                Text("输入可信的 HTTPS 中继地址。中继仅转发原配对 TLS 加密数据，不接收本地模型内容。留空可关闭。手机在局域网刷新后自动保存地址。") .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                TextField("https://relay.example.com",text:$address).textFieldStyle(.roundedBorder)
                HStack{Spacer();Button("取消"){editing=false};Button("保存"){let url=address;editing=false;Task{await store.setRelay(url)}}.keyboardShortcut(.defaultAction)}
            }.padding(24).frame(width:430)
        }
    }
}
