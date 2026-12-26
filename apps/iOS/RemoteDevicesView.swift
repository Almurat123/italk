import SwiftUI
import AVFoundation
import UserNotifications
import AgentRuntime
import RemoteAgent

/// The person's own computers. Everything shown is what the computer or the iTalk service reported; nothing is a placeholder. With no computer yet the
/// page is the setup guide (install, scan, account, first task); with one, it is status, model access, what it can do, and its tasks.
struct RemoteDevicesView: View {
    @Environment(RemoteDeviceCenter.self) private var center
    @State private var scanning = false

    var body: some View {
        Group {
            if !center.isSupported {
                ContentUnavailableView { Label("暂未开放", systemImage: "laptopcomputer.slash") } description: { Text(center.unsupportedReason) }
            } else if center.devices.isEmpty {
                ScrollView {
                    VStack(spacing: 16) {
                        pairingBanner
                        RemoteOnboardingView(scan: { scanning = true }, paste: pair)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
                }
                .background(Color(.systemGroupedBackground))
            } else {
                List {
                    pairingSection
                    Section {
                        ForEach(center.devices) { device in
                            NavigationLink { RemoteDeviceDetailView(id: device.id) } label: { row(device) }.accessibilityIdentifier("remote.device.\(device.name)")
                        }
                    } header: { Text("我的电脑") }
                    Section {
                        NavigationLink {
                            RemoteInstallGuideSheet(scan: { scanning = true }, paste: pair, embedded: true)
                        } label: {
                            Label("添加电脑", systemImage: "plus.circle")
                        }
                    }
                }
            }
        }
        .navigationTitle("我的电脑").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { scanning = true } label: { Image(systemName: "qrcode.viewfinder") }
                    .disabled(!center.isSupported).accessibilityLabel("扫码添加电脑").accessibilityIdentifier("remote.scan")
            }
        }
        .fullScreenCover(isPresented: $scanning) {
            QRScannerView { payload in scanning = false; Task { await center.beginPairing(payload: payload) } } cancel: { scanning = false }
        }
        .task { await center.refresh() }
        .refreshable { await center.refresh() }
    }

    private func pair(_ link: String) { Task { await center.beginPairing(payload: link.trimmingCharacters(in: .whitespacesAndNewlines)) } }

    @ViewBuilder private var pairingBanner: some View {
        switch center.pairing {
        case .failed(let failure):
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(failure.message).font(.subheadline).foregroundStyle(.primary)
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        case .awaitingApprovalOnComputer(let fp):
            VStack(alignment: .leading, spacing: 8) {
                Label("请在 Mac 上确认配对码", systemImage: "desktopcomputer").font(.headline)
                Text("在 Mac 核对相同安全码后确认连接。").font(.subheadline).foregroundStyle(.secondary)
                Text(fp).font(.title2.monospaced().weight(.semibold)).accessibilityIdentifier("remote.pairing.code")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        case .connecting:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("正在连接电脑…").font(.subheadline)
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        default: EmptyView()
        }
    }

    @ViewBuilder private var pairingSection: some View {
        switch center.pairing {
        case .failed(let failure): Section { Label(failure.message, systemImage: "exclamationmark.triangle").font(.subheadline).foregroundStyle(.orange) }
        case .awaitingApprovalOnComputer(let fp):
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label("请在 Mac 上确认", systemImage: "desktopcomputer").font(.headline)
                    Text("在 Mac 核对相同安全码后确认；不一致时拒绝。").font(.subheadline).foregroundStyle(.secondary)
                    Text(fp).font(.title2.monospaced().weight(.semibold)).accessibilityIdentifier("remote.pairing.code")
                }.fixedSize(horizontal: false, vertical: true).padding(.vertical, 4)
            }
        case .connecting: Section { HStack { ProgressView().controlSize(.small); Text("正在连接电脑…").font(.subheadline) } }
        default: EmptyView()
        }
    }

    private func row(_ device: RemoteDeviceInfo) -> some View {
        HStack(spacing:12) {
            SettingsRow(device.name,Self.symbol(device.os),value:device.state.isOnline ? "已连接" : "未连接",detail:accessHint(device))
            if device.tasks.contains(where:{!$0.state.isFinished}) { ProgressView().controlSize(.small) }
        }
    }

    private func accessHint(_ device: RemoteDeviceInfo) -> String? {
        device.models.isEmpty ? center.modelStatusText(device.id) : nil
    }

    static func symbol(_ os: RemoteOS) -> String {
        switch os { case .mac: "laptopcomputer"; case .windows: "pc"; case .linux: "terminal"; case .other: "desktopcomputer" }
    }
    static func osName(_ os: RemoteOS) -> String {
        switch os { case .mac: "macOS"; case .windows: "Windows"; case .linux: "Linux"; case .other: "电脑" }
    }
    static func stateText(_ state: RemoteConnectionState) -> String { RemoteStatusText.connection(state) }
}

struct RemoteDeviceDetailView: View {
    let id: String
    @Environment(RemoteDeviceCenter.self) private var center
    @Environment(AppModel.self) private var model
    @Environment(MemoryCenter.self) private var memoryCenter
    @Environment(SkillRegistryCenter.self) private var skillCenter
    @Environment(ConversationLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var confirmRemove = false
    @State private var editingName = false
    @State private var draftName = ""
    @State private var removing = false
    @State private var failure: String?
    @State private var notificationState: UNAuthorizationStatus?

    var body: some View {
        if let device = center.device(id) {
            List {
                overview(device)
                capabilitiesSection(device)
                syncSection
                Section {
                    Button { draftName=device.name; editingName=true } label: {
                        SettingsRow("设备名称", "pencil", value: device.name)
                    }.foregroundStyle(.primary)
                    NavigationLink { connectionDetails } label: {
                        SettingsRow("连接与安全", "lock.shield", value: device.state.isOnline ? "已验证" : nil)
                    }.accessibilityIdentifier("remote.connection.details")
                    Button(role: .destructive) { confirmRemove=true } label: {
                        Label(removing ? "正在解除配对…" : "解除配对",systemImage:"iphone.slash")
                    }.disabled(removing)
                } header: { Text("设备管理") } footer: { Text("只允许已配对的设备访问。解除配对会撤销此手机的访问权限。") }
            }
            .navigationTitle(device.name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Task { await reload() } } label: { Image(systemName:"arrow.clockwise") }
                        .accessibilityLabel("刷新电脑").accessibilityIdentifier("remote.reconnect")
                }
            }
            .alert("设备名称",isPresented:$editingName) {
                TextField("名称",text:$draftName)
                Button("保存"){center.rename(id,to:draftName)}
                Button("取消",role:.cancel){}
            }
            .confirmationDialog("解除配对？",isPresented:$confirmRemove,titleVisibility:.visible) {
                Button("解除配对",role:.destructive) {
                    removing=true
                    Task { defer{removing=false};do{try await center.revoke(id);dismiss()}catch{failure=error.localizedDescription} }
                }
            } message: { Text("需要电脑确认撤销后才能移除。重新连接时需要再次扫码。") }
            .alert("无法解除配对",isPresented:Binding(get:{failure != nil},set:{if !$0{failure=nil}})) {
                Button("好",role:.cancel){failure=nil}
            } message: { Text(failure ?? "") }
            .task { await reload() }
            .refreshable { await reload() }
        } else { ContentUnavailableView("这台电脑已移除",systemImage:"laptopcomputer.slash") }
    }

    private func reload() async {
        await center.reconnect(id)
        if center.device(id)?.state.isOnline == true {
            await center.loadCapabilities(deviceId:id)
            await center.syncComputerApprovalMode()
        }
    }

    private func overview(_ device: RemoteDeviceInfo) -> some View {
        Section {
            VStack(spacing: 11) {
                Image(systemName:RemoteDevicesView.symbol(device.os))
                    .font(.system(size:47,weight:.light)).foregroundStyle(.primary)
                    .frame(width:86,height:78)
                Text(device.name).font(.title2.weight(.semibold)).settingsSingleLine()
                HStack(spacing:6) {
                    Circle().fill(RemoteStatusText.color(device.state)).frame(width:7,height:7)
                    Text(RemoteStatusText.connection(device.state)).font(.subheadline.weight(.medium))
                }.foregroundStyle(RemoteStatusText.color(device.state))
                if device.state.isOnline {
                    Text(center.connectionRouteText(id)+" · 已加密").font(.footnote).foregroundStyle(.secondary)
                } else if let seen=device.lastSeen {
                    HStack(spacing:3){Text("最后在线");Text(seen,style:.relative)}.font(.footnote).foregroundStyle(.secondary)
                }
                if !device.state.isOnline {
                    Button { Task { await reload() } } label: { Label("重新连接",systemImage:"arrow.clockwise") }
                        .buttonStyle(.bordered).controlSize(.regular)
                    Text("请确认电脑开机、登录并运行 iTalk。连接可用后将自动恢复。")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
            }.frame(maxWidth:.infinity).padding(.vertical,16)
            .accessibilityIdentifier("remote.device.overview")
        }
    }

    private func capabilitiesSection(_ device:RemoteDeviceInfo) -> some View {
        Section("功能") {
            let cu=center.capabilities[id]?.computerUse
            let operation: (title: String, detail: String)? = device.state.isOnline && center.statuses[id]?.connection?.nativeAttached == false
                ? ("服务离线", "Mac 在线，请打开 iTalk Desktop 并保持运行")
                : cu.map{computerUseStatus($0,online:device.state.isOnline)}
            SettingsRow("电脑操作", "display", value: operation?.title ?? (device.state.isOnline ? "待检查" : "离线"), detail:operation?.detail)
                .accessibilityIdentifier("remote.computer.use")
            NavigationLink { permissionPage } label: {
                SettingsRow("系统授权", "hand.raised", value: device.state.isOnline ? "查看":"离线")
            }.accessibilityIdentifier("remote.permission.settings")
            NavigationLink { modelsPage } label: {
                SettingsRow("电脑模型", "cpu", value: device.models.isEmpty ? "暂无模型" : "\(device.models.count) 个", detail:device.state.isOnline ? "使用电脑算力与已配置的模型" : "电脑离线")
            }.accessibilityIdentifier("remote.models")
            if let caps=center.capabilities[id] {
                NavigationLink { RemoteCapabilitiesView(caps:caps) } label: {
                    SettingsRow("技能与工具", "sparkles", value:"\(caps.skills.count) 个技能")
                }.accessibilityIdentifier("remote.capabilities")
            } else {
                Button { Task { await center.loadCapabilities(deviceId:id) } } label: {
                    SettingsRow("技能与工具", "sparkles",value:device.state.isOnline ? "检查" : "离线")
                }.disabled(!device.state.isOnline)
            }
            let active=device.tasks.filter{!$0.state.isFinished}
            if !active.isEmpty {
                NavigationLink {
                    List(active) { task in
                        NavigationLink { RemoteTaskView(taskId:task.id,deviceId:id) } label: {
                            SettingsRow(task.title,"clock.arrow.circlepath",detail:task.summary.isEmpty ? nil:task.summary)
                        }
                    }.navigationTitle("进行中的任务").navigationBarTitleDisplayMode(.inline)
                } label: { SettingsRow("进行中的任务","clock.arrow.circlepath",value:"\(active.count)") }
            }
        }
    }

    private var syncSection:some View {
        Section {
            Toggle(isOn:Binding(get:{center.profileDeviceID==id && center.allSyncRequested},set:{enabled in
                center.selectProfileDevice(enabled ? id:nil)
                Task {
                    await center.syncProfile(model:model,memory:memoryCenter,skills:skillCenter,historyEnabled:library.historyEnabled)
                    if enabled{await center.syncPairedContent(library:library,skills:skillCenter)}
                }
            })) {
                SettingsRow("同步全部","arrow.triangle.2.circlepath",detail:"设置、技能、聊天历史和记忆")
            }.accessibilityIdentifier("remote.sync.all")
            if center.profileDeviceID==id {
                Text(center.profileStatus).font(.footnote).foregroundStyle(.secondary)
                LabeledContent("技能",value:center.packageSyncStatus).font(.footnote)
                LabeledContent("聊天历史",value:center.historySyncStatus).font(.footnote)
            }
        } header: { Text("跨设备同步") } footer: { Text("系统权限、API 密钥和模型文件不会同步。") }
    }

    private var modelsPage:some View {
        List {
            if let device=center.device(id) {
                Section {
                    if device.models.isEmpty { Label(center.modelStatusText(id),systemImage:"cpu").foregroundStyle(.secondary) }
                    ForEach(device.models) { item in
                        SettingsRow(item.name,item.runtime == .local ? "cpu":"cloud",value:device.state.isOnline ? "可用":"离线",detail:item.supportsTools ? "支持电脑任务":"对话模型")
                    }
                } footer: { Text("电脑本地模型在 Mac 推理；API Key 模型由电脑按服务商规则调用。不会复制密钥，也无需 iTalk 订阅。") }
            }
        }.navigationTitle("电脑模型").navigationBarTitleDisplayMode(.inline).refreshable{await reload()}
    }

    private var permissionPage: some View {
        List {
            Section {
                let cu=center.capabilities[id]?.computerUse
                let available=center.device(id)?.state.isOnline == true && cu?.permissionCheckError == nil
                SettingsRow("辅助功能","hand.point.up.left",value:permissionLabel(available ? cu?.appAccessibility:nil))
                SettingsRow("屏幕录制","macwindow",value:permissionLabel(available ? cu?.appScreenRecording:nil))
                SettingsRow("键鼠操作","cursorarrow",value:permissionLabel(available ? cu?.eventSynthesizing:nil))
                SettingsRow("输入监控","keyboard",value:permissionLabel(available ? cu?.inputMonitoring:nil),detail:"监听输入事件；不是普通操作的必需授权")
            } header:{Text("电脑操作")} footer:{Text("状态由 Mac 实际检测；请在电脑本机的隐私与安全性中授权。")}
            Section {
                SettingsRow("远程桌面","display.and.arrow.down",value:"系统确认")
                SettingsRow("自动化","gearshape.2",value:"按应用授权")
                SettingsRow("文件与文件夹","folder",value:"按目录授权")
                SettingsRow("完全磁盘访问","internaldrive",value:"系统确认")
                SettingsRow("本地网络","network",value:"系统确认")
            } header:{Text("特殊授权")} footer:{Text("这些状态无法统一被动检测。仅在相应功能需要时授权，无需全部开启。")}
            Section {
                Button {
                    Task {
                        let current=await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
                        if current == .notDetermined {
                            _=try? await UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound])
                        } else if let url=URL(string:UIApplication.openSettingsURLString) {
                            await UIApplication.shared.open(url)
                        }
                        await refreshNotificationState()
                    }
                } label:{SettingsRow("授权提醒","bell",value:notificationLabel)}.buttonStyle(.plain)
            } header:{Text("通知")} footer:{Text("已连接时接收授权事件。切入后台后仅在系统允许的短暂执行期间提醒；完全挂起后暂不支持推送，返回 App 会同步任务状态。")}
        }.navigationTitle("系统授权").navigationBarTitleDisplayMode(.inline)
            .task {await center.loadCapabilities(deviceId:id);await refreshNotificationState()}
            .refreshable {await reload();await refreshNotificationState()}
            .onReceive(NotificationCenter.default.publisher(for:UIApplication.didBecomeActiveNotification)){_ in Task{await refreshNotificationState()}}
    }
    private func permissionLabel(_ value:Bool?)->String {
        guard let value else{return "未确认"};return value ? "已授权":"未授权"
    }
    private var notificationLabel:String {
        switch notificationState {
        case .authorized,.provisional,.ephemeral:return "已允许"
        case .denied:return "已关闭"
        case .notDetermined:return "开启"
        default:return "待检测"
        }
    }
    private func refreshNotificationState() async {
        notificationState=await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    private var connectionDetails:some View {
        List {
            if let device=center.device(id) {
                Section {
                    Label("配对身份验证",systemImage:"lock.shield").foregroundStyle(.primary)
                    LabeledContent("设备指纹",value:device.fingerprint).font(.footnote.monospaced())
                    LabeledContent("配对时间"){Text(device.pairedAt,style:.date)}
                } header: { Text("安全") } footer: { Text("连接需验证已配对的设备身份及请求签名。公共中继只传输加密数据，无法直接访问电脑工具或模型。") }
                Section {
                    LabeledContent("当前线路",value:device.state.isOnline ? center.connectionRouteText(id):"未连接")
                    if let info=center.statuses[id]?.connection {
                        LabeledContent("跨网络连接",value:info.iroh?.relayOnline == true || info.relay?.online == true ? "已就绪" : info.iroh?.enabled == true ? "等待可用线路":"未启用")
                        LabeledContent("接电保活",value:info.personalNode.assertionRunning ? "运行中":info.personalNode.enabled ? "已开启":"未开启")
                        LabeledContent("推理服务",value:info.nativeAttached ? "运行中":"未连接")
                    }
                    LabeledContent("系统",value:RemoteDevicesView.osName(device.os))
                    if let v=device.agentVersion{LabeledContent("连接服务版本",value:v)}
                } header: { Text("连接诊断") } footer: { Text("连接方式由 iTalk 自动选择。无需配置域名、中继地址或 VPN。若公共服务不可达，仍可使用局域网。") }
            }
        }.navigationTitle("连接与安全").navigationBarTitleDisplayMode(.inline).refreshable{await reload()}
    }

    private func computerUseStatus(_ cu:AgentCapabilities.ComputerUse,online:Bool)->(title:String,detail:String){
        guard online else{return ("离线","等待电脑重新连接")}
        if cu.ready ?? (cu.enabled && cu.nativeGUI != false) {
            let scope=cu.sharedApplication == "*" ? "全部普通应用":"已授权应用"
            return ("已启用",scope+" · "+center.computerApprovalModeText(id))
        }
        if cu.appAccessibility == false {return ("待授权","辅助功能")}
        if cu.appScreenRecording == false {return ("待授权","屏幕录制")}
        if cu.eventSynthesizing == false {return ("待授权","键鼠操作")}
        switch cu.reason {
        case "tool_disabled":return ("已关闭","在 Mac 技能与工具设置中开启")
        case "computer_bridge_offline":return ("服务离线","请打开 iTalk Desktop")
        case "computer_permission_check_unavailable":return ("检测中断","暂时无法读取 Mac 权限状态")
        case "computer_permission_required":return ("需要授权","检查 Mac 辅助功能和屏幕录制权限")
        case "computer_unavailable":return ("不支持","当前电脑不支持原生界面操作")
        default:return ("待共享","在 Mac 设置中启用电脑使用")
        }
    }
}

/// Which tools and skills the computer has, and what each can change. Read from the computer, not assumed.
struct RemoteCapabilitiesView: View {
    let caps: AgentCapabilities
    var body: some View {
        List {
            Section {
                if caps.skills.isEmpty { Text("没有技能。").foregroundStyle(.secondary) }
                ForEach(caps.skills) { skill in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack { Text(skill.name).font(.body).settingsSingleLine(); Spacer(); Text(Self.source(skill.source)).font(.caption).foregroundStyle(.secondary) }
                        Text(skill.description).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            } header: { Text("技能") } footer: { Text("技能是写好的做事步骤，只在任务需要时才读取。你可以在电脑上的“iTalk Agent/skills”文件夹或项目的 .italk/skills 里放自己的。") }
            Section("工具") {
                ForEach(caps.tools) { tool in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack { Text(tool.name).font(.body.monospaced()).settingsSingleLine(); Spacer(); Text(Self.risk(tool.risk)).font(.caption).foregroundStyle(tool.risk == "read" ? Color.secondary : Color.orange) }
                        Text(tool.summary).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            if let instructions = caps.instructions {
                Section("项目说明") { Label("\(instructions.file)（\(instructions.chars) 字）\(instructions.blocked ? " · 因内容不安全未加载" : "")", systemImage: "doc.text") }
            }
        }
        .navigationTitle("技能").navigationBarTitleDisplayMode(.inline)
    }
    static func risk(_ r: String) -> String { switch r { case "read": "只读"; case "modify": "会修改"; case "external": "联网/打开"; default: "敏感" } }
    static func source(_ s: String) -> String { switch s { case "bundled": "内置"; case "user": "我的"; case "workspace": "项目"; default: s } }
}

/// Camera QR reader. Returns the raw payload; validation belongs to the pairing protocol.
struct QRScannerView: View {
    let found: (String) -> Void
    let cancel: () -> Void
    var body: some View {
        ZStack(alignment: .topTrailing) {
            QRCamera(found: found).ignoresSafeArea()
            Button("取消", action: cancel).buttonStyle(.glass).padding()
        }
    }
}

private struct QRCamera: UIViewControllerRepresentable {
    let found: (String) -> Void
    func makeUIViewController(context: Context) -> Controller { Controller(found: found) }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController, @preconcurrency AVCaptureMetadataOutputObjectsDelegate {
        let session = AVCaptureSession(); let found: (String) -> Void; private var done = false
        init(found: @escaping (String) -> Void) { self.found = found; super.init(nibName: nil, bundle: nil) }
        required init?(coder: NSCoder) { fatalError() }
        override func viewDidLoad() {
            super.viewDidLoad()
            guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { return }
            session.addInput(input)
            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else { return }
            session.addOutput(output); output.setMetadataObjectsDelegate(self, queue: .main); output.metadataObjectTypes = [.qr]
            let layer = AVCaptureVideoPreviewLayer(session: session); layer.videoGravity = .resizeAspectFill; layer.frame = view.bounds
            view.layer.addSublayer(layer)
            DispatchQueue.global().async { [session] in session.startRunning() }
        }
        override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); view.layer.sublayers?.first?.frame = view.bounds }
        override func viewWillDisappear(_ animated: Bool) { super.viewWillDisappear(animated); session.stopRunning() }
        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard !done, let text = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }
            done = true; found(text)
        }
    }
}
