import SwiftUI
import AssistantCore
import AgentRuntime
import UIKit
import UniformTypeIdentifiers
#if ITALK_SOLO
import PhoneKit
#endif

/// iPhone Settings. One short row per item, grouped by what the person is trying to do.
/// Every value is read from the same stores the rest of the app uses; nothing here keeps its own copy.
struct SettingsHome: View {
    @Environment(AppModel.self) private var model
    @Environment(SkillRegistryCenter.self) private var skillCenter
    @Environment(MemoryCenter.self) private var memoryCenter
    @Environment(AccountCenter.self) private var accountCenter
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @Environment(RemoteDeviceCenter.self) private var remote
    /// What is true right now, not a placeholder: nothing paired, how many computers are reachable, or the one that needs attention.
    private var remoteSummary: String {
        guard remote.hasDevices else { return "未添加" }
        if remote.onlineCount == 0 { return "未连接" }
        return "已连接"
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink { CloudServiceView() } label: { accountRow }
                        .accessibilityIdentifier("settings.account")
                }
                Section("智能助手") {
                    NavigationLink { ModelCenterView() } label: {
                        SettingsRow("模型中心", "square.stack.3d.up", detail: "API、语音与视频")
                    }.accessibilityIdentifier("settings.modelCenter")
                    NavigationLink { SkillsHubView() } label: {
                        SettingsRow("技能", "sparkles", value: skillCenter.skills.isEmpty ? nil : skillCenter.countLabel)
                    }
                    .accessibilityValue(skillCenter.skills.isEmpty ? "正在读取" : skillCenter.countLabel)
                    .accessibilityIdentifier("settings.skills")
                }
                Section("对话与语音") {
                    Toggle(isOn: preference(\.speakResponses)) { SettingsRow("朗读回答", "speaker.wave.2") }
                        .accessibilityIdentifier("settings.speakResponses")
                    Toggle(isOn: preference(\.autoListen)) { SettingsRow("自动开始聆听", "ear") }
                        .accessibilityIdentifier("settings.autoListen")
                }
                Section("设备与个性化") {
                    #if ITALK_SOLO
                    NavigationLink { PhoneSessionSettings() } label: {
                        SettingsRow("手机操作", "iphone", value: AgentPlatform.shared.pairedPhoneTarget == nil ? "未连接" : "已连接",
                                    detail: "从这台 iPhone 启动跨 App 操作")
                    }
                    #endif
                    NavigationLink { RemoteDevicesView() } label: {
                        SettingsRow("我的电脑", "laptopcomputer.and.iphone", value: remoteSummary)
                    }.accessibilityIdentifier("settings.remote")
                    NavigationLink { AppIconSettingsView() } label: { SettingsRow("App 图标", "app.badge") }
                        .accessibilityIdentifier("settings.appIcon")
                    NavigationLink { MemoryManagerView() } label: {
                        SettingsRow("记忆", "bookmark", value: memoryCenter.isActive ? "\(memoryCenter.items.count) 条" : "已关闭")
                    }
                }
                Section("隐私与支持") {
                    NavigationLink { PrivacySettingsView() } label: {
                        SettingsRow("隐私与数据", "lock.shield")
                    }.accessibilityIdentifier("settings.privacy")
                    NavigationLink { PermissionCenterView() } label: {
                        SettingsRow("系统权限", "hand.raised")
                    }.accessibilityIdentifier("settings.permissions")
                    NavigationLink { SystemBridgeSettingsView() } label: {
                        SettingsRow("快捷指令", "square.stack.3d.up", value: SystemShortcutBridge.shared.statusLabel, detail: "Apple 系统能力")
                    }.accessibilityIdentifier("settings.shortcuts")
                    NavigationLink { RuntimeLogsView() } label: {
                        SettingsRow("运行与错误日志", "doc.text.magnifyingglass")
                    }.accessibilityIdentifier("settings.runtimeLogs")
                }
                Section("关于") {
                    LabeledContent("版本", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")
                }
                if let message = model.message { Section { Text(message).font(.subheadline).foregroundStyle(.secondary) } }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("设置").navigationBarTitleDisplayMode(.inline)
            .task { await skillCenter.refresh() }
            .onChange(of: scenePhase) { _, phase in if phase == .active { Task { await skillCenter.refresh() } } }

            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }

    private var accountRow: some View {
        HStack(spacing: 14) {
            AccountAvatar(data: accountCenter.avatarData, name: accountCenter.profile?.displayName ?? accountCenter.profile?.email)
            VStack(alignment: .leading, spacing: 4) {
                Text(accountCenter.profile?.displayName ?? accountCenter.profile?.email ?? "我的 iTalk")
                    .font(.headline).foregroundStyle(.primary).settingsSingleLine()
                Text(accountCenter.isSignedIn ? "个人资料与账号安全" : "登录或注册 · 本机功能无需登录")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 7)
    }

    private func preference(_ path: WritableKeyPath<Preferences, Bool>) -> Binding<Bool> {
        Binding(get: { model.archive.preferences[keyPath: path] }, set: { model.archive.preferences[keyPath: path] = $0; model.persist() })
    }

}

private struct DataManagementView: View {
    @Environment(AppModel.self) private var model
    @State private var exportURL: URL?
    @State private var deleteAll = false
    @State private var error: String?
    var body: some View {
        List {
            Section {
                Button {
                    do { exportURL = try model.exportData(); error = nil }
                    catch { self.error = error.localizedDescription }
                } label: { SettingsRow("导出本机数据", "square.and.arrow.up") }
                if let exportURL { ShareLink("分享导出文件（含私人内容）", item: exportURL) }
                if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
            } header: { Text("数据备份") }
            Section {
                Button("删除本机数据", role: .destructive) { deleteAll = true }
            } header: { Text("删除数据") } footer: {
                Text("删除本机的历史、记忆、设置及访问凭证，不会删除 Apple 健康、系统日历里的原始记录。")
            }
        }
        .navigationTitle("本机数据").navigationBarTitleDisplayMode(.inline)
        .onDisappear { if let exportURL { try? FileManager.default.removeItem(at: exportURL) }; exportURL = nil }
        .confirmationDialog("删除本机的历史、记忆、设置及访问凭证？", isPresented: $deleteAll, titleVisibility: .visible) {
            Button("删除本机数据", role: .destructive) { model.deleteAll() }
        }
    }
}

private struct AppIconSettingsView: View {
    @State private var currentIcon = UIApplication.shared.alternateIconName
    @State private var changing = false
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section {
                choice("方圆精灵", image: "OrbIconDefault", iconName: nil)
                choice("圆形精灵", image: "OrbIconCircle", iconName: "OrbCircle")
            } footer: {
                Text("切换 iPhone 主屏幕上的 iTalk 图标，不会改变对话里的精灵球。")
            }
            if let errorMessage { Section { Text(errorMessage).foregroundStyle(.secondary) } }
            if !UIApplication.shared.supportsAlternateIcons {
                Section { Text("当前设备暂不支持切换 App 图标。") }
            }
        }
        .navigationTitle("App 图标").navigationBarTitleDisplayMode(.inline)
        .onAppear { currentIcon = UIApplication.shared.alternateIconName }
    }

    private func choice(_ title: String, image: String, iconName: String?) -> some View {
        Button {
            guard currentIcon != iconName, !changing else { return }
            changing = true; errorMessage = nil
            UIApplication.shared.setAlternateIconName(iconName) { error in
                Task { @MainActor in
                    currentIcon = UIApplication.shared.alternateIconName
                    errorMessage = error.map { "无法切换图标：\($0.localizedDescription)" }
                    changing = false
                }
            }
        } label: {
            HStack(spacing: 14) {
                Image(image).resizable().scaledToFit().frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                Text(title).font(.body).foregroundStyle(.primary).settingsSingleLine()
                Spacer()
                if currentIcon == iconName { Image(systemName: "checkmark").foregroundStyle(.tint) }
            }
        }
        .disabled(changing || !UIApplication.shared.supportsAlternateIcons)
        .accessibilityIdentifier("settings.appIcon.\(iconName ?? "default")")
    }
}


/// Common settings typography and icon column. Native list owns insets and chevrons.
struct SettingsGlyph: View {
    let symbol: String
    var size: CGFloat = 28
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.48, weight: .medium))
            .foregroundStyle(Color(uiColor: .systemBlue))
            .frame(width: size, height: size)
            .background(Color(uiColor: .systemBlue).opacity(0.10), in: RoundedRectangle(cornerRadius: size * 0.28))
            .accessibilityHidden(true)
    }
}

/// Shared single-line title treatment. Preserve Dynamic Type and VoiceOver;
/// truncate long names instead of squeezing the font or wrapping the row.
extension View {
    func settingsSingleLine() -> some View { lineLimit(1).truncationMode(.tail) }
}

struct SettingsRow: View {
    let title: String, symbol: String, value: String?, detail: String?
    init(_ title: String, _ symbol: String, value: String? = nil, detail: String? = nil) {
        self.title = title; self.symbol = symbol; self.value = value; self.detail = detail
    }
    var body: some View {
        HStack(spacing: 12) {
            SettingsGlyph(symbol: symbol)
            Text(title).font(.body).foregroundStyle(.primary).settingsSingleLine().layoutPriority(1)
            Spacer(minLength: 4)
            if let trailing=value ?? detail {
                Text(trailing).font(.subheadline).foregroundStyle(.secondary).settingsSingleLine()
            }
        }.frame(minHeight:28).padding(.vertical,1)
            .accessibilityElement(children:.combine)
            .accessibilityLabel(title)
            .accessibilityValue(value ?? "")
            .accessibilityHint(detail ?? "")
    }
}

struct SettingsPageIntro: View {
    let symbol: String
    let title: String
    let detail: String
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            SettingsGlyph(symbol: symbol, size: 46)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.title3.weight(.semibold)).foregroundStyle(.primary).settingsSingleLine()
                Text(detail).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
    }
}

#if ITALK_SOLO
// IT-1222-EMBED (PhoneControl.swift). Enrollment and startup share a single route.
private struct PhoneSessionSettings: View {
    @State private var platform = AgentPlatform.shared
    @State private var selection = Set(PhoneLaunch.systemApps)
    // IT-1222-SOLO (PhoneControl.swift). Pairing is an explicit local action.
    @State private var localPair = LocalPair()
    @State private var pairedHere = LocalPair.present
    @State private var pairing = false
    @State private var removing = false
    @State private var status: String?
    private var needsPair: Bool { pairing || removing || !pairedHere }
    @ViewBuilder private var pairControls: some View {
        if pairing {
            Button("取消配对", role: .cancel) { localPair.cancel() }
        } else {
            Button(pairedHere ? "重新配对这台 iPhone" : "配对这台 iPhone") {
                pairing = true
                status = "请允许访问本地网络。"
                Task {
                    defer { pairing = false; pairedHere = LocalPair.present }
                    do {
                        try await localPair.pair {
                            status = "请前往系统设置 → 隐私与安全性 → 开发者模式，批准 iTalk 后返回。"
                        }
                        status = "已配对。"
                    } catch is CancellationError { status = nil }
                    catch { status = error.localizedDescription }
                }
            }
            if pairedHere {
                Button("移除本机配对", role: .destructive) {
                    removing = true
                    Task {
                        defer { removing = false }
                        do { try await LocalPair.clear(); status = nil }
                        catch { status = "未能完全清除，请检查系统 VPN 设置。" }
                        pairedHere = LocalPair.present
                    }
                }
            }
        }
    }
    private var enrollment: some View {
        Section {
            if pairedHere {
                DisclosureGroup("管理本机配对") { pairControls }
            } else {
                pairControls
            }
            if let status { Text(status).font(.footnote) }
        } header: { Text(pairedHere ? "本机已配对" : "首次设置") } footer: {
            Text("请连接可信 Wi-Fi，开启开发者模式。配对凭据只存本机钥匙串。")
        }.disabled(platform.startingPhone || removing)
    }
    @State private var additional = ""
    private let names = ["计算器", "天气", "地图", "翻译", "时钟", "音乐"]
    private var targets: [String] {
        PhoneLaunch.systemApps.filter { selection.contains($0) } +
            additional.split { $0 == "," || $0.isWhitespace }.map(String.init)
    }
    var body: some View {
        List {
            if let active = platform.pairedPhoneTarget {
                Section("已连接 · 本机") {
                    Button("停止手机操作", role: .destructive) { Task { await platform.disconnectPhone() } }
                    if let deadline = platform.phoneIdleEnd {
                        HStack {
                            Text("空闲后自动停止")
                            Spacer()
                            Text(timerInterval: min(Date(), deadline)...deadline).monospacedDigit()
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    Text(active).font(.footnote.monospaced())
                }
            } else {
                if !pairedHere { enrollment }
                Section {
                    Button {
                        let approved = targets
                        Task { await platform.startPhone(targets: approved) }
                    } label: {
                        if platform.startingPhone { ProgressView(platform.phonePhase) }
                        else { Label("启动手机操作", systemImage: "play.fill") }
                    }.disabled(needsPair || platform.startingPhone || !PhoneLaunch.accepts(targets))
                    .accessibilityIdentifier("phone.start")
                    if platform.startingPhone {
                        Button("取消启动", role: .cancel) { platform.cancelStartingPhone() }
                    }
                    if let message = platform.phoneMessage { Text(message).foregroundStyle(.secondary) }
                } footer: {
                    Text("iTalk 会自动连接本机 VPN，可能替换正在使用的 VPN。如需挂载开发者映像，会下载映像并向 Apple 申请设备签名。")
                    Text("请竖屏操作，并在系统面板允许共享整个屏幕。每次查看或操作仍需单独确认。只选择已安装且不含敏感信息的 App。")
                }
                Section("本次允许的 App") {
                    ForEach(PhoneLaunch.systemApps.indices, id: \.self) { i in
                        let id = PhoneLaunch.systemApps[i]
                        Toggle(names[i], isOn: Binding(get: { selection.contains(id) }, set: {
                            if $0 { selection.insert(id) } else { selection.remove(id) }
                        }))
                    }
                    TextField("其他 App 的 Bundle ID（可选）", text: $additional)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }.disabled(platform.startingPhone)
                if pairedHere { enrollment }
            }
            Section("使用说明") {
                Text("回到聊天页说出要操作的 App 和目标。确认后，iTalk 会切换到该 App，读取界面文字和控件，再返回。云端模型按你的数据共享设置接收结果。")
                Text("iOS 会显示屏幕共享指示。可在此停止，或从系统结束共享。任务结束或空闲 90 秒后自动停止，最长 10 分钟。")
            }.font(.footnote).foregroundStyle(.secondary)
        }.navigationTitle("手机操作")
    }
}
#endif

/// Data sharing is controlled separately from iOS device access. Each existing
/// authorization remains independent; moving a switch does not change its value.
struct PrivacySettingsView: View {
    // IT-1222-AUTO: the single consent controls hosted search and public fallbacks.
    @AppStorage("italk.web.automatic") private var automaticSearch = false
    @Environment(AppModel.self) private var model
    @State private var platform = AgentPlatform.shared
    var body: some View {
        List {
            Section {
                grant("云端 AI 处理", "cloud", .cloudAI, detail: "允许云端模型处理对话")
                grant("云端语音", "waveform", .cloudVoice, detail: "允许发送朗读文本或 Live 通话音频")
                capability("个人数据共享", "person.crop.circle", .cloudPersonalData, detail: "允许云端模型读取个人工具结果")
                capability("健康工具数据共享", "heart.text.square", .cloudHealthData, detail: "允许云端模型读取健康工具结果")
                grant("健康文本共享", "heart", .cloudHealth, detail: "允许含健康信息的文本发送到云端")
            } header: { Text("云端数据使用") } footer: {
                Text("本地模型不需要云端 AI。云端图片理解还需要个人及健康数据共享授权，避免无意发送敏感原图。")
            }
            Section {
                Toggle(isOn: Binding(get: {
                    automaticSearch && model.grants.contains(.research) &&
                        platform.settings.isOn(.web) && platform.settings.isSkillOn("web") && platform.settings.isToolOn("web_search")
                }, set: { enabled in
                    automaticSearch = enabled
                    model.setGrant(.research, allowed: enabled)
                    platform.setSkillEnabled("web", enabled)
                    if enabled {
                        platform.settings.set(.web, true)
                        platform.setToolEnabled("web_search", true)
                    }
                })) {
                    SettingsRow("联网搜索", "globe", detail: "需要时自动搜索并核对网页")
                }.accessibilityIdentifier("privacy.webSearch")
            } footer: {
                Text("按当前模型自动选择搜索方式。已允许云端 AI 时，可能使用该模型的密钥并产生费用。搜索服务会收到搜索词或公开网址。必要时使用公开搜索和隔离浏览器，不读取 Safari 登录信息。")
            }
            Section {
                grant("保存对话历史", "clock.arrow.circlepath", .history, detail: "控制历史记录保存")
                grant("手动记忆确认", "bookmark", .memory, detail: "允许保存经你确认的记忆")
                grant("健康记忆", "heart", .healthMemory, detail: "允许保存健康相关记忆")
                grant("本地记忆整理", "wand.and.sparkles", .consolidation, detail: "仅提出整理建议")
            } header: { Text("历史与记忆") }
            Section("数据管理") {
                NavigationLink { DataManagementView() } label: { SettingsRow("导出与删除本机数据", "externaldrive") }
                    .accessibilityIdentifier("privacy.dataManagement")
            }
            if let message = model.message {
                Section { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }
        }.listStyle(.insetGrouped).navigationTitle("隐私与数据").navigationBarTitleDisplayMode(.inline)
    }
    private func grant(_ title: String, _ symbol: String, _ scope: Scope, detail: String) -> some View {
        Toggle(isOn: Binding(get: { model.grants.contains(scope) }, set: { model.setGrant(scope, allowed: $0) })) {
            SettingsRow(title, symbol, detail: detail)
        }.accessibilityIdentifier("privacy.scope.\(scope.rawValue)")
    }
    private func capability(_ title: String, _ symbol: String, _ capability: Capability, detail: String) -> some View {
        Toggle(isOn: Binding(get: { platform.settings.isOn(capability) }, set: { platform.settings.set(capability, $0) })) {
            SettingsRow(title, symbol, detail: detail)
        }.accessibilityIdentifier("privacy.capability.\(capability.rawValue)")
    }
}

// Shared, nonce-bound Shortcuts transport. A URL launch alone never proves success.
@MainActor @Observable final class SystemShortcutBridge {
    static let shared = SystemShortcutBridge()
    static func name(version: Int) -> String { "iTalk System Bridge v\(version)" }
    private static let versionKey = "italk.systemBridge.activeVersion"
    private(set) var activeVersion = UserDefaults.standard.integer(forKey: versionKey) == 3 ? 3 : 2
    private(set) var v3ConnectedThisLaunch = false
    // Release metadata: advance these together only after the Apple-hosted workflow is verified.
    static let publishedVersion = 3
    static let importURL = URL(string: "https://www.icloud.com/shortcuts/f90a8ef8111c4d0cbca1aad6dd1cbc4b")!
    private(set) var statusLabel = "未验证"
    private(set) var detail = "安装 iTalk 系统快捷指令后，测试是否连接成功。"
    private(set) var checking = false
    private var pendingNonce: String?
    private var reply: (path: String, result: String?)?

    func presentImport() async throws {
        guard !checking else { throw ToolFailure("请先完成当前快捷指令操作", retryable: false) }
        guard AgentPlatform.shared.settings.isOn(.shortcuts) else { throw ToolFailure("快捷指令能力已关闭", retryable: false) }
        guard await UIApplication.shared.open(Self.importURL) else {
            RuntimeLogStore.shared.log(.warn, category: "shortcut-bridge", "import_link_open_failed", detail: "version=\(Self.publishedVersion)")
            throw ToolFailure("无法打开 iCloud 快捷指令导入链接", retryable: false)
        }
        RuntimeLogStore.shared.log(.info, category: "shortcut-bridge", "import_link_opened", detail: "version=\(Self.publishedVersion)")
        statusLabel = "待验证"; detail = "请确认添加，返回 iTalk 点击测试。若出现权限弹窗，请选择 Always Allow（始终允许）。"
    }

    func check(version: Int? = nil) async -> Bool {
        let target = version ?? max(activeVersion, Self.publishedVersion)
        guard [2,3].contains(target), !checking else { return false }
        do {
            let result = try await run(action: "ping", fields: [:], mutation: false, version: target)
            guard result == "italk-system-bridge-v\(target)" else { throw ToolFailure("快捷指令版本不匹配", retryable: false) }
            activeVersion = target
            UserDefaults.standard.set(target, forKey: Self.versionKey)
            v3ConnectedThisLaunch = target == 3
            statusLabel = "已连接"; detail = "快捷指令连接正常。"
            RuntimeLogStore.shared.log(.info, category: "shortcut-bridge", "ping_verified", detail: "version=\(target)")
            return true
        } catch {
            statusLabel = "未验证"
            if target == 3 { v3ConnectedThisLaunch = false }
            if let failure = error as? ToolFailure { detail = failure.message }
            RuntimeLogStore.shared.log(.warn, category: "shortcut-bridge", "ping_not_verified", detail: "version=\(target)")
            return false
        }
    }

    func run(action: String, fields: [String: String], mutation: Bool, version: Int? = nil, capability: Capability = .alarms, timeout: Int = 25) async throws -> String {
        let target = version ?? activeVersion
        guard [2,3].contains(target) else { throw ToolFailure("不支持此快捷指令版本", retryable: false) }
        guard !checking else { throw ToolFailure("已有快捷指令正在运行", retryable: false) }
        guard AgentPlatform.shared.settings.isOn(.shortcuts), action == "ping" || AgentPlatform.shared.settings.isOn(capability) else {
            throw ToolFailure("快捷指令或对应系统能力已关闭", retryable: false)
        }
        checking = true; reply = nil
        let nonce = UUID().uuidString
        pendingNonce = nonce
        statusLabel = "检测中"; detail = "正在调用 Apple 快捷指令。"
        let logs = RuntimeLogStore.shared
        logs.log(.info, category: "shortcut-bridge", "run_start", detail: "action=\(action) version=\(target)")
        defer { checking = false; pendingNonce = nil; reply = nil }
        func callback(_ outcome: String) -> String {
            var parts = URLComponents()
            parts.scheme = "italk"; parts.host = "shortcut-bridge"; parts.path = "/" + outcome
            parts.queryItems = [.init(name: "nonce", value: nonce)]
            return parts.url!.absoluteString
        }
        var payload = fields; payload["action"] = action
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        var parts = URLComponents()
        parts.scheme = "shortcuts"; parts.host = "x-callback-url"; parts.path = "/run-shortcut"
        parts.queryItems = [.init(name: "name", value: Self.name(version: target)), .init(name: "input", value: "text"),
                            .init(name: "text", value: String(decoding: data, as: UTF8.self)),
                            .init(name: "x-success", value: callback("success")),
                            .init(name: "x-error", value: callback("error")),
                            .init(name: "x-cancel", value: callback("cancel"))]
        guard let url = parts.url, await UIApplication.shared.open(url) else {
            statusLabel = "未连接"; detail = "无法打开快捷指令 App。"
            logs.log(.warn, category: "shortcut-bridge", "open_failed", detail: "action=\(action)")
            throw ToolFailure(detail, retryable: false)
        }
        let deadline = ContinuousClock.now + .seconds(timeout)
        while reply == nil && ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(200)) } catch { break }
        }
        guard let response = reply else {
            statusLabel = "未验证"; detail = mutation ? "未收到回调，请在对应原生 App 核对；不要重复执行。" : "未收到连接回执，请确认已添加 iTalk 快捷指令后重新测试。"
            logs.log(.warn, category: "shortcut-bridge", "callback_missing", detail: "action=\(action)")
            throw ToolFailure(detail, retryable: false, outcomeUnknown: mutation)
        }
        guard response.path == "/success", let result = response.result, !result.hasPrefix("error:") else {
            statusLabel = "未验证"; detail = response.path == "/cancel" ? "已取消快捷指令。" : "快捷指令未完成，请检查是否已正确安装。"
            throw ToolFailure(detail, retryable: false, outcomeUnknown: mutation && response.path != "/cancel")
        }
        statusLabel = "已返回"; detail = "已收到快捷指令回执。"
        return result
    }

    func receive(_ url: URL) {
        guard url.scheme == "italk", url.host == "shortcut-bridge", checking, let pendingNonce,
              ["/success", "/error", "/cancel"].contains(url.path),
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              items.filter({ $0.name == "nonce" }).count == 1,
              items.first(where: { $0.name == "nonce" })?.value == pendingNonce,
              reply == nil else { return }
        let result = items.filter { $0.name == "result" }
        reply = (url.path, result.count == 1 ? result.first?.value : nil)
        RuntimeLogStore.shared.log(.info, category: "shortcut-bridge", "callback_received", detail: "outcome=\(url.path) resultPresent=\(result.count == 1)")
    }
}

private struct SystemBridgeSettingsView: View {
    @State private var bridge = SystemShortcutBridge.shared
    @State private var platform = AgentPlatform.shared
    @State private var error: String?
    var body: some View {
        List {
            Section {
                SettingsPageIntro(symbol: "square.stack.3d.up", title: "快捷指令", detail: "连接 Apple 快捷指令，使用原生系统功能。点击安装并添加快捷指令后，返回 iTalk 点击测试。首次测试若出现权限弹窗，请选择 Always Allow（始终允许）。")
                LabeledContent("连接状态", value: platform.settings.isOn(.shortcuts) ? bridge.statusLabel : "已关闭")
            }
            Section {
                Button {
                    Task {
                        do { try await bridge.presentImport(); error = nil }
                        catch let failure as ToolFailure { error = failure.message }
                        catch { self.error = error.localizedDescription }
                    }
                } label: { SettingsRow("安装", "square.and.arrow.down") }
                .disabled(bridge.checking || !platform.settings.isOn(.shortcuts))
                .accessibilityIdentifier("settings.shortcuts.install")
                Button {
                    Task { error = nil; _ = await bridge.check() }
                } label: { SettingsRow(bridge.checking ? "测试中…" : "测试", "link") }
                .disabled(bridge.checking || !platform.settings.isOn(.shortcuts))
                .accessibilityIdentifier("settings.shortcuts.check")
            } footer: {
                Text(error ?? (platform.settings.isOn(.shortcuts) ? bridge.detail : "请在系统权限中开启快捷指令。"))
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("快捷指令").navigationBarTitleDisplayMode(.inline)
    }
}
