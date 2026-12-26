import SwiftUI
import AppleSkills
import AgentRuntime

/// One place for what iTalk may do. Each row pairs iTalk's own switch with the real iOS state read live from the system.
/// A tool runs only when BOTH allow it. Functional native layout; Codex owns the visual design.
struct PermissionCenterView: View {
    @State private var platform = AgentPlatform.shared
    @State private var rows: [PermissionRow] = []
    @State private var working: String?
    @State private var note: String?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    @State private var healthHelp = false
    @State private var loaded = false
    private var deviceRows: [PermissionRow] { rows.filter { $0.system != .none } }
    private var otherRows: [PermissionRow] {
        rows.filter { $0.system == .none && ![.cloudPersonalData, .cloudHealthData].contains($0.capability) }
    }

    var body: some View {
        List {
            if !loaded { ProgressView().frame(maxWidth: .infinity) }
            if !deviceRows.isEmpty {
                Section {
                    ForEach(deviceRows) { row($0) }
                } header: { Text("设备访问") } footer: {
                    Text("开关控制 iTalk 是否使用该能力。系统未授权时，点按“授权”或“设置”，按 iOS 提示操作。")
                }
            }
            if !otherRows.isEmpty {
                Section("应用能力") { ForEach(otherRows) { row($0) } }
            }
            if let note { Section { Text(note).font(.footnote).foregroundStyle(.orange) } }
        }
        .listStyle(.insetGrouped).navigationTitle("系统权限").navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
        .onChange(of: scenePhase) { _, p in if p == .active { Task { await reload() } } }
        .refreshable { await reload() }
        .alert("健康数据权限", isPresented: $healthHelp) {
            Button("打开系统设置") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
            Button("好", role: .cancel) {}
        } message: {
            Text("在健康 App 的头像 → App 与服务 → iTalk 中检查读取权限。iOS 不会向 iTalk 返回健康数据的读取授权结果。")
        }
    }

    private func row(_ r: PermissionRow) -> some View {
        HStack(spacing: 12) {
            SettingsGlyph(symbol: r.symbol)
            Text(r.title).font(.body).foregroundStyle(.primary).settingsSingleLine().layoutPriority(1)
                .accessibilityHint(purpose(r.capability))
            Spacer(minLength:4)
            if r.system != .none && r.switchOn {
                statusControl(r)
            }
            Toggle(r.title, isOn: Binding(get: { platform.settings.isOn(r.capability) }, set: { on in
                platform.settings.set(r.capability, on)
                Task { await reload() }
            }))
            .labelsHidden()
            .accessibilityIdentifier("permission.switch.\(r.capability.rawValue)")
            .accessibilityHint("控制 iTalk 是否使用此能力")
        }.frame(minHeight:28).padding(.vertical,1)
    }

    @ViewBuilder private func statusControl(_ r: PermissionRow) -> some View {
        switch r.action {
        case .request:
            Button(working == r.id ? "请求中" : "授权") { request(r) }
                .font(.caption.weight(.medium)).buttonStyle(.borderless)
                .foregroundStyle(Color(uiColor: .systemBlue))
                .disabled(working != nil)
                .accessibilityIdentifier("permission.request.\(r.capability.rawValue)")
                .accessibilityHint(r.statusText)
        case .openSettings:
            Button(r.state == .unknownByDesign ? "检查" : "设置") {
                if r.system == .health { healthHelp = true }
                else { openURL(URL(string: UIApplication.openSettingsURLString)!) }
            }.font(.caption.weight(.medium)).buttonStyle(.borderless)
                .foregroundStyle(Color(uiColor: .systemBlue))
                .accessibilityIdentifier("permission.settings.\(r.capability.rawValue)")
                .accessibilityHint(r.statusText)
        case .none, .enableSwitch:
            Text(status(r.state)).font(.subheadline).foregroundStyle(.secondary).settingsSingleLine()
                .accessibilityHint(r.statusText)
        }
    }

    private func status(_ state: PermissionState) -> String {
        switch state {
        case .granted: "已授权"
        case .limited: "部分授权"
        case .notDetermined: "未授权"
        case .denied: "已拒绝"
        case .restricted: "受限制"
        case .unsupported: "不可用"
        case .unknownByDesign: "待检查"
        }
    }

    private func purpose(_ c: Capability) -> String {
        switch c {
        case .calendar: "读取和管理日程"
        case .reminders: "查看和创建提醒"
        case .notifications: "发送通知"
        case .health: "读取健康与活动数据"
        case .location: "获取当前位置"
        case .maps: "查地点与路线"
        case .weather: "查询天气"
        case .contacts: "查找联系人"
        case .communication: "协助发送消息或邮件"
        case .photos: "访问所需照片"
        case .camera: "拍摄图片和视频"
        case .vision: "识别图片内容"
        case .files: "读取所选文件"
        case .documents: "分析文档"
        case .audio: "处理音频"
        case .media: "控制媒体播放"
        case .home: "访问家庭设备"
        case .sensors: "读取设备传感器"
        case .device: "查询设备状态"
        case .bluetooth: "访问蓝牙设备"
        case .nfc: "读取 NFC 标签"
        case .clipboard: "读取剪贴板"
        case .apps: "与其他 App 交互"
        case .web: "搜索网页"
        case .translation: "翻译文本"
        case .memory: "访问本机记忆"
        case .thirdPartySkills: "调用已配置的技能"
        default: "允许使用此能力"
        }
    }

    private func request(_ r: PermissionRow) {
        working = r.id; note = nil
        Task {
            let state = await platform.authority.request(r.system)
            if r.system == .health, let e = ApplePermissionAuthority.healthError { note = "健康权限请求没有成功：\(e)" }
            else if state == .notDetermined { note = "系统没有弹出请求。请回到 iTalk 前台后再试。" }
            working = nil
            await reload()
        }
    }

    private func reload() async { rows = await platform.permissionRows(); loaded = true }
}
