import SwiftUI
import AgentRuntime
import RemoteAgent

/// Plain-language status for a connection, shared by the list and the detail page.
enum RemoteStatusText {
    static func connection(_ state: RemoteConnectionState) -> String {
        switch state {
        case .disconnected: "未连接"
        case .connecting: "正在连接…"
        case .authenticating: "正在验证…"
        case .connected: "已连接"
        case .reconnecting(let n): "正在重连（第 \(n) 次）"
        case .unreachable(let since): "找不到这台电脑（\(away(since))）"
        case .revoked: "这台电脑已取消了对此手机的授权"
        case .failed(let why): "连接失败：\(why)"
        }
    }
    private static func away(_ since: Date) -> String {
        let seconds = max(0, Int(Date().timeIntervalSince(since)))
        if seconds < 60 { return "刚刚断开" }
        if seconds < 3600 { return "已 \(seconds / 60) 分钟" }
        return "已 \(seconds / 3600) 小时"
    }
    static func color(_ state: RemoteConnectionState) -> Color {
        switch state { case .connected: .green; case .reconnecting, .connecting, .authenticating: .orange; case .unreachable, .revoked, .failed: .red; case .disconnected: .secondary }
    }
}

/// Clean feature-introduction onboarding page shown in「我的电脑」before any Mac is paired.
/// Keeps the hero focused on capabilities + primary Scan CTA, tucking the terminal install command into a sheet.
struct RemoteOnboardingView: View {
    let scan: () -> Void
    let paste: (String) -> Void
    @State private var showInstallGuide = false

    var body: some View {
        VStack(spacing: 24) {
            // Hero
            VStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Color.accentColor.opacity(0.22), Color.accentColor.opacity(0.06)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 84, height: 84)
                    Image(systemName: "laptopcomputer.and.iphone")
                        .font(.system(size: 36, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .symbolRenderingMode(.hierarchical)
                }
                .padding(.top, 12)

                Text("连接你的 Mac")
                    .font(.title2.weight(.bold))

                Text("在手机上安全指挥你的电脑，处理本地文件、运行命令、调用本机大模型。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8)
            }

            // Feature cards
            VStack(spacing: 0) {
                featureRow(
                    icon: "terminal.fill",
                    tint: .blue,
                    title: "远程执行本地任务",
                    detail: "读写文件夹、运行终端命令、整理资料与自动化脚本"
                )
                Divider().padding(.leading, 56)
                featureRow(
                    icon: "cpu.fill",
                    tint: .purple,
                    title: "调用 Mac 本地算力",
                    detail: "同步电脑提供的模型，使用电脑的本地算力或已配置的 API Key"
                )
                Divider().padding(.leading, 56)
                featureRow(
                    icon: "lock.shield.fill",
                    tint: .green,
                    title: "端到端配对与审批",
                    detail: "扫码并核对安全码后自动准备跨网络连接，默认逐步审批"
                )
            }
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))

            // Primary + Secondary CTAs
            VStack(spacing: 12) {
                Button {
                    scan()
                } label: {
                    Label("扫码连接 Mac", systemImage: "qrcode.viewfinder")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .accessibilityIdentifier("remote.scanInline")

                HStack(spacing: 12) {
                    Button {
                        showInstallGuide = true
                    } label: {
                        Label("Mac 终端连接指南", systemImage: "terminal")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)

                    PasteButton(payloadType: String.self) { strings in
                        if let link = strings.first { paste(link) }
                    }
                    .labelStyle(.titleAndIcon)
                    .buttonBorderShape(.capsule)
                    .accessibilityIdentifier("remote.pasteLink")
                }
            }
            .padding(.top, 4)
        }
        .sheet(isPresented: $showInstallGuide) {
            NavigationStack {
                RemoteInstallGuideSheet(scan: {
                    showInstallGuide = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { scan() }
                }, paste: { link in
                    showInstallGuide = false
                    paste(link)
                }, embedded: false)
            }
            .presentationDetents([.medium, .large])
        }
    }

    private func featureRow(icon: String, tint: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(tint.opacity(0.14))
                    .frame(width: 34, height: 34)
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(tint)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
    }
}

/// Concise step-by-step Mac agent installation sheet (only shown when the user taps「安装 Mac 端指南」).
/// Distribution is separate from the account gateway and from the Mac's pairing addresses.
enum RemoteMacInstaller {
    static func command(for raw: String?) -> String? {
        guard let raw, raw.range(of: #"^https://(?:[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?\.)+[A-Za-z]{2,63}/[A-Za-z0-9._~/-]+\.sh$"#, options: .regularExpression) != nil,
              let url = URL(string: raw), let host = url.host?.lowercased(),
              ![".local", ".localhost", ".internal", ".test", ".example", ".invalid", ".lan", ".home", ".trycloudflare.com"].contains(where: { host.hasSuffix($0) }),
              !["example.com", "example.org", "example.net"].contains(where: { host == $0 || host.hasSuffix("." + $0) })
        else { return nil }
        return "curl -fsSL '\(url.absoluteString)' | sh"
    }
}

struct RemoteInstallGuideSheet: View {
    @Environment(\.dismiss) private var dismiss
    let scan: () -> Void
    let paste: (String) -> Void
    var embedded: Bool = false
    @State private var copied = false
    @State private var copiedPair = false

    private var installCommand: String? {
        RemoteMacInstaller.command(for: Bundle.main.object(forInfoDictionaryKey: "ITalkMacInstallURL") as? String)
    }

    var body: some View {
        List {
            Section {
                if let command = installCommand {
                    Text("在你要连接的 Mac 上打开「终端」，粘贴下方命令并回车。命令会自动配置连接服务并显示配对二维码，无需安装图形客户端。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    HStack(alignment: .top, spacing: 10) {
                        Text(command)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            UIPasteboard.general.string = command
                            copied = true
                        } label: {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        }
                        .buttonStyle(.bordered).controlSize(.small)
                        .accessibilityLabel("复制安装命令")
                        .accessibilityIdentifier("remote.copyInstall")
                    }
                    .padding(.vertical, 4)
                    ShareLink(item: command) {
                        Label("发送到 Mac（隔空投送或信息）", systemImage: "square.and.arrow.up")
                    }
                } else {
                    Text("首次连接使用的终端命令尚未发布到公开地址。已经配置过 iTalk 连接服务的 Mac，可运行下方命令重新生成配对二维码。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("已配置过连接服务？").font(.subheadline.weight(.medium))
                    HStack(alignment: .center, spacing: 10) {
                        Text("~/.local/bin/italk-agent pair")
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            UIPasteboard.general.string = "~/.local/bin/italk-agent pair"
                            copiedPair = true
                        } label: {
                            Image(systemName: copiedPair ? "checkmark" : "doc.on.doc")
                        }
                        .buttonStyle(.bordered).controlSize(.small)
                        .accessibilityLabel("复制配对命令")
                    }
                }
            } header: { Text("第 1 步 · 在终端运行命令") } footer: {
                Text("需要 macOS 13 及以上系统。终端服务会自动识别这台 Mac 的连接地址，无需手动填写 IP。")
            }

            Section {
                Button {
                    scan()
                } label: {
                    Label("扫描终端二维码", systemImage: "qrcode.viewfinder")
                }
                PasteButton(payloadType: String.self) { strings in
                    if let link = strings.first { paste(link) }
                }
            } header: { Text("第 2 步 · 扫码或粘贴配对") } footer: {
                Text("首次配对请让 iPhone 与 Mac 连接同一网络。扫描二维码或粘贴配对链接，核对两端的 12 位安全码后确认。首次确认配对后，iTalk 自动准备跨网络连接，必要时使用免费的加密公共中继。连接可用性取决于两端网络；无需自己填写地址。")
            }
        }
        .navigationTitle("Mac 终端连接")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !embedded {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
