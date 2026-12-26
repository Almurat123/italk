import SwiftUI
import PhotosUI
import StoreKit
import AgentRuntime
import ImageIO

/// The account page owns identity, security and subscription management. Model selection lives in ModelCenterView.
struct CloudServiceView: View {
    @Environment(AccountCenter.self) private var center
    @Environment(LocalModelCenter.self) private var models
    @Environment(\.openURL) private var openURL
    @State private var showSignIn = false
    @State private var confirmSignOut = false
    @State private var notice: String?

    static func statusText(_ availability: CloudAvailability) -> String {
        switch availability {
        case .notDeployed: "云端服务暂未开放"
        case .needsSignIn: "登录后管理 iTalk 账号"
        case .offline: "当前无网络连接"
        case .needsSubscription: "登录后管理订阅"
        case .available: "云端服务可用"
        case .serviceError(let msg): msg.contains("未连接") || msg.contains("无法连接") ? "云端服务器未连接" : "云端服务暂时出错"
        }
    }

    var body: some View {
        List {
            identity
            if center.isSignedIn {
                Section {
                    NavigationLink { AccountProfileEditView() } label: {
                        SettingsRow("个人信息","person.crop.circle")
                    }.accessibilityIdentifier("account.profile")
                    NavigationLink { AccountSecurityView() } label: {
                        SettingsRow("账号与安全","lock.shield")
                    }.accessibilityIdentifier("account.security")
                }
            }
            Section {
                NavigationLink { DomesticProvidersView() } label: {
                    SettingsRow("API Key 与服务商","key",value:"\(models.configuredProviders.count) 个已配置")
                }.accessibilityIdentifier("account.providers")
            } header: { Text("模型服务") }
            if center.isSignedIn {
                Section {
                    Button("退出登录", role: .destructive) { confirmSignOut = true }
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("account.signOut")
                } footer: { Text("退出后，本机模型和数据仍可使用。") }
            }
            if let notice { Section { Text(notice).font(.footnote).foregroundStyle(.secondary) } }
        }
        .listStyle(.insetGrouped).navigationTitle("我的 iTalk").navigationBarTitleDisplayMode(.inline)
        .task { await center.refresh() }
        .refreshable { await center.refresh() }
        .sheet(isPresented: $showSignIn) { SignInSheet() }
        .confirmationDialog("退出登录？", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) { center.signOut() }
        } message: {
            Text("退出 iTalk 账号不会移除本机 API Key。个人模型和本机数据仍可使用。")
        }
    }

    private var identity: some View {
        Section {
            VStack(spacing: 9) {
                AccountAvatar(data: center.avatarData,
                              name: center.profile?.displayName ?? center.profile?.email,
                              size: 88)
                if center.isSignedIn {
                    Text(center.profile?.displayName?.isEmpty == false ? (center.profile?.displayName ?? "") : (center.profile?.email ?? "iTalk"))
                        .font(.title2.weight(.semibold)).settingsSingleLine()
                        .multilineTextAlignment(.center)
                    if let email = center.profile?.email, let name = center.profile?.displayName, !name.isEmpty, email != name {
                        Text(email).font(.subheadline).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                } else {
                    Text("登录 iTalk").font(.title2.weight(.semibold))
                    Text("登录后管理 iTalk 账号和订阅。").font(.subheadline)
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("登录或注册") { showSignIn = true }
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color(uiColor: .systemBlue))
                        .buttonStyle(.plain)
                        .padding(.vertical, 5)
                        .accessibilityIdentifier("account.signIn")
                    Text("本机模型和个人 API Key 无需登录。").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .listRowBackground(Color.clear)
            .accessibilityIdentifier("account.identity")
        }
    }

    private var subscription: some View {
        Section {
            let entitlement = center.entitlement
            let name = center.plans.first(where: { $0.id == entitlement.planId })?.name
            LabeledContent("当前方案", value: entitlement.status == .none ? "免费" : (name ?? entitlement.tier ?? "云端方案"))
            LabeledContent("状态", value: status(entitlement.status))
            if let end = entitlement.periodEnd {
                LabeledContent("有效至") { Text(end, style: .date) }
            }
            ForEach(center.windows) { window in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(window.title)
                        Spacer()
                        Text("\(points(window.used)) / \(points(window.limit)) 点").foregroundStyle(.secondary)
                    }
                    ProgressView(value: window.fraction).tint(window.fraction > 0.9 ? .orange : .accentColor)
                    Text("重置于 \(window.resetsAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(.vertical, 4)
            }
            if case .serviceError = center.availability {
                Text("暂时无法刷新账户信息，请稍后重试。") .font(.footnote).foregroundStyle(.secondary)
            } else if center.availability == .offline {
                Text("当前离线，账户和用量可能不是最新信息。") .font(.footnote).foregroundStyle(.secondary)
            }
            NavigationLink { AccountPlansView() } label: { Label("查看方案与权益", systemImage: "sparkles") }
            Button { openURL(URL(string: "https://apps.apple.com/account/subscriptions")!) } label: {
                Label("管理 Apple 订阅", systemImage: "arrow.up.right.square")
            }
            Button("恢复 Apple 购买") { Task { await restore() } }
        } header: { Text("订阅与用量") } footer: {
            Text("Apple 订阅的变更和取消由 App Store 管理；本机模型无需订阅。")
        }
    }

    private func restore() async {
        do { try await center.restorePurchases(); notice = "购买已恢复。" }
        catch { notice = error.localizedDescription }
    }
    private func points(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...1)))
    }
    private func status(_ value: EntitlementStatus) -> String {
        switch value {
        case .none: "未订阅"; case .active: "使用中"; case .gracePeriod: "宽限期"
        case .billingRetry: "扣款重试中"; case .expired: "已过期"; case .revoked: "已撤销"; case .refunded: "已退款"
        }
    }
}

struct AccountAvatar: View {
    let data: Data?
    let name: String?
    var size: CGFloat = 52
    var body: some View {
        Group {
            if let data, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: size, height: size).clipShape(Circle())
            } else if let initial = name?.trimmingCharacters(in: .whitespacesAndNewlines).first {
                Text(String(initial).uppercased())
                    .font(.system(size: size * 0.38, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: size, height: size)
                    .background(Color(uiColor: .systemGray2).gradient, in: Circle())
            } else {
                Image(systemName: "person.crop.circle.fill")
                    .resizable().scaledToFit()
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Color(uiColor: .systemGray2))
                    .frame(width: size, height: size)
            }
        }.accessibilityHidden(true)
    }
}

private struct AccountProfileEditView: View {
    @Environment(AccountCenter.self) private var center
    @State private var photo: PhotosPickerItem?
    @State private var showPhotoOptions = false
    @State private var showPicker = false
    @State private var confirmRemoval = false
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        List {
            Section {
                VStack(spacing: 10) {
                    Button { showPhotoOptions = true } label: {
                        AccountAvatar(data: center.avatarData, name: center.profile?.displayName ?? center.profile?.email, size: 88)
                    }.buttonStyle(.plain).disabled(busy)
                        .accessibilityLabel("编辑头像")
                    Button("编辑") { showPhotoOptions = true }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color(uiColor: .systemBlue))
                        .disabled(busy)
                        .accessibilityIdentifier("profile.avatar.edit")
                    if busy { ProgressView().controlSize(.small) }
                }.frame(maxWidth: .infinity).padding(.vertical, 10)
                    .listRowBackground(Color.clear)
            }
            Section {
                NavigationLink { AccountNameEditView() } label: {
                    LabeledContent("姓名", value: center.profile?.displayName?.isEmpty == false ? (center.profile?.displayName ?? "") : "未设置")
                }.accessibilityIdentifier("profile.name")
            } footer: {
                Text("姓名和头像用于显示你的 iTalk 账号资料。")
            }
            if let message { Section { Text(message).font(.footnote).foregroundStyle(.secondary) } }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("个人信息").navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("头像", isPresented: $showPhotoOptions, titleVisibility: .visible) {
            Button("选取照片") { showPicker = true }
            if center.avatarData != nil {
                Button("移除照片", role: .destructive) { confirmRemoval = true }
            }
            Button("取消", role: .cancel) {}
        }
        .photosPicker(isPresented: $showPicker, selection: $photo, matching: .images)
        .alert("移除头像？", isPresented: $confirmRemoval) {
            Button("移除", role: .destructive) { Task { await removeAvatar() } }
            Button("取消", role: .cancel) {}
        }
        .onChange(of: photo) { _, selected in
            guard let selected else { return }
            Task { await upload(selected) }
        }
    }

    private func upload(_ item: PhotosPickerItem) async {
        guard !busy else { return }
        busy = true; message = nil; defer { busy = false; photo = nil }
        do {
            guard let data = try await item.loadTransferable(type: Data.self),
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 768
                  ] as CFDictionary),
                  let jpeg = UIImage(cgImage: thumbnail).jpegData(compressionQuality: 0.65), jpeg.count <= 512 * 1024 else {
                message = "图片无法使用或超过 512 KB，请选择较小的图片。"; return
            }
            try await center.setAvatar(jpeg)
        } catch { message = error.localizedDescription }
    }
    private func removeAvatar() async {
        guard !busy else { return }
        busy = true; message = nil; defer { busy = false }
        do { try await center.removeAvatar() }
        catch { message = error.localizedDescription }
    }
}

private struct AccountNameEditView: View {
    @Environment(AccountCenter.self) private var center
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var busy = false
    @State private var error: String?
    private var cleaned: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool { !busy && !cleaned.isEmpty && cleaned.count <= 40 && cleaned != center.profile?.displayName }

    var body: some View {
        Form {
            Section {
                TextField("姓名", text: $name)
                    .textContentType(.name)
                    .autocorrectionDisabled()
                    .disabled(busy)
                    .accessibilityIdentifier("profile.name.field")
            } footer: { Text("最多 40 个字符。") }
            if let error { Section { Text(error).font(.footnote).foregroundStyle(.secondary) } }
        }
        .navigationTitle("姓名").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if busy { ProgressView().controlSize(.small) }
                else { Button("完成") { Task { await save() } }.disabled(!canSave) }
            }
        }
        .task { name = center.profile?.displayName ?? "" }
    }

    private func save() async {
        guard canSave else { return }
        busy = true; error = nil; defer { busy = false }
        do { try await center.updateProfile(displayName: cleaned); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}

// Account security uses the real account methods and server session list; no
// security score, unverifiable trusted-device badge or placeholder MFA switch.
private struct AccountSecurityView: View {
    @Environment(AccountCenter.self) private var center
    var body: some View {
        List {
            Section("电子邮件与登录方式") {
                if let email = center.profile?.email {
                    NavigationLink { AccountEmailDetailsView() } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(email).foregroundStyle(.primary)
                            Text(center.emailVerified ? "登录邮箱 · 已验证" : "登录邮箱 · 待验证")
                                .font(.footnote).foregroundStyle(.secondary)
                        }.padding(.vertical, 3)
                    }.accessibilityIdentifier("security.email")
                }
                if center.signInMethods.contains("password") {
                    NavigationLink { AccountPasswordView() } label: {
                        Text("修改密码").foregroundStyle(.primary)
                    }.accessibilityIdentifier("security.password")
                }
                if center.signInMethods.contains("apple") {
                    NavigationLink { AccountAppleDetailsView() } label: {
                        LabeledContent("Apple 登录", value: "已关联")
                    }.accessibilityIdentifier("security.apple")
                }
                if center.signInMethods.isEmpty {
                    Text("正在获取登录方式").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Section {
                NavigationLink { AccountSessionsView() } label: {
                    Text("登录设备").foregroundStyle(.primary)
                }.accessibilityIdentifier("security.sessions")
            } header: { Text("设备安全") } footer: {
                Text("如果发现陌生设备，请退出该设备并修改密码。")
            }
            if !center.signInMethods.isEmpty {
                Section {
                    NavigationLink { AccountDeleteView() } label: {
                        Text("注销账号").foregroundStyle(.red)
                    }.accessibilityIdentifier("security.delete")
                } header: { Text("账号管理") }
            }
        }
        .listStyle(.insetGrouped).navigationTitle("账号与安全").navigationBarTitleDisplayMode(.inline)
        .refreshable { await center.refresh() }
    }
}

private func maskedEmail(_ email: String?) -> String {
    guard let email, let at = email.firstIndex(of: "@"), let first = email.first, at > email.startIndex else { return "未绑定" }
    return "\(first)***\(email[at...])"
}

private struct SecurityNotice: View {
    let message: String
    var success = false
    var body: some View {
        Text(message).font(.footnote).fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(success ? Color.green : Color.secondary)
    }
}

private struct SecuritySubmit: View {
    let title: String
    let busy: Bool
    var destructive = false
    let action: () -> Void
    var body: some View {
        Button(role: destructive ? .destructive : nil, action: action) {
            HStack {
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Text(busy ? "处理中…" : title).font(.body.weight(.medium))
                Spacer()
            }
        }.disabled(busy)
    }
}

private struct SecurityResend: View {
    let nextSend: Date
    let busy: Bool
    let action: () -> Void
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let seconds = max(0, Int(ceil(nextSend.timeIntervalSince(context.date))))
            Button(seconds == 0 ? "重新发送验证码" : "重新发送（\(seconds)s）", action: action)
                .font(.subheadline).disabled(busy || seconds > 0)
        }
    }
}

private struct AccountEmailDetailsView: View {
    @Environment(AccountCenter.self) private var center
    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(center.profile?.email ?? "未绑定").font(.body)
                        .textSelection(.enabled)
                    Text(center.emailVerified ? "登录邮箱 · 已验证" : "登录邮箱 · 待验证")
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding(.vertical, 3)
            } footer: { Text("用于登录、接收验证邮件和找回账号。当前版本不支持更换登录邮箱。") }
            if !center.emailVerified {
                Section {
                    if center.capabilities.emailVerification {
                        NavigationLink { AccountEmailVerifyView() } label: {
                            Text("验证邮箱").foregroundStyle(Color(uiColor: .systemBlue))
                        }
                    } else {
                        SecurityNotice(message: "邮箱验证服务暂不可用。")
                    }
                }
            }
        }.listStyle(.insetGrouped).navigationTitle("登录邮箱").navigationBarTitleDisplayMode(.inline)
    }
}

private struct AccountAppleDetailsView: View {
    @Environment(AccountCenter.self) private var center
    var body: some View {
        List {
            Section {
                LabeledContent("Apple 登录", value: "已关联")
                if let email = center.profile?.email {
                    LabeledContent("账号邮箱", value: email)
                }
            } footer: {
                Text("使用 Apple 账号验证身份。可以在 iPhone 设置的 Apple 账号中查看与 iTalk 的关联。")
            }
            Section {
                Link(destination: URL(string: "https://support.apple.com/102571")!) {
                    Text("了解如何管理 Apple 登录")
                }
            }
        }.listStyle(.insetGrouped).navigationTitle("Apple 登录").navigationBarTitleDisplayMode(.inline)
    }
}

private struct AccountPasswordView: View {
    @Environment(AccountCenter.self) private var center
    @Environment(\.dismiss) private var dismiss
    @State private var current = ""
    @State private var next = ""
    @State private var confirm = ""
    @State private var code = ""
    @State private var message: String?
    @State private var busy = false
    @State private var verified = false
    @State private var completed = false
    @State private var nextSend = Date.distantPast
    private var canSend: Bool { center.capabilities.emailVerification && center.emailVerified && !current.isEmpty && !busy }
    private var cleanCode: String { code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
    private var canSave: Bool { !busy && cleanCode.count == 8 && next.count >= 8 && next == confirm && next != current }

    var body: some View {
        Form {
            if completed {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("密码已更新").font(.body.weight(.medium))
                        Text("其他登录设备已退出").font(.footnote).foregroundStyle(.secondary)
                    }
                    SecuritySubmit(title: "完成", busy: false) { dismiss() }
                }
            } else if !verified {
                Section {
                    SecureField("当前密码", text: $current)
                        .textContentType(.password).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .privacySensitive().disabled(busy).accessibilityIdentifier("security.password.current")
                } header: { Text("验证身份") } footer: {
                    Text("输入当前密码，验证码将发送至 \(maskedEmail(center.profile?.email))。")
                }
                if !center.capabilities.emailVerification {
                    Section { SecurityNotice(message: "邮箱验证服务暂不可用，无法修改密码。") }
                } else if !center.emailVerified {
                    Section {
                        NavigationLink { AccountEmailVerifyView() } label: {
                            Text("验证登录邮箱").foregroundStyle(Color(uiColor: .systemBlue))
                        }
                    }
                }
                if let message { Section { SecurityNotice(message: message) } }
                Section {
                    SecuritySubmit(title: "发送验证码", busy: busy) { Task { await verify() } }
                        .disabled(!canSend)
                }
            } else {
                Section {
                    TextField("8 位邮箱验证码", text: $code)
                        .textContentType(.oneTimeCode).textInputAutocapitalization(.characters).autocorrectionDisabled()
                        .privacySensitive().accessibilityIdentifier("security.password.code")
                    SecurityResend(nextSend: nextSend, busy: busy) { Task { await verify() } }
                } header: { Text("邮箱验证") } footer: {
                    Text("已请求发送至 \(maskedEmail(center.profile?.email))，验证码有效期 15 分钟。")
                }
                Section {
                    SecureField("新密码（至少 8 位）", text: $next).textContentType(.newPassword).privacySensitive()
                    SecureField("确认新密码", text: $confirm).textContentType(.newPassword).privacySensitive()
                    if !confirm.isEmpty && next != confirm {
                        SecurityNotice(message: "两次输入的密码不一致。")
                    } else if !next.isEmpty && next == current {
                        SecurityNotice(message: "新密码不能与当前密码相同。")
                    }
                } header: { Text("设置新密码") } footer: {
                    Text("保存后，其他设备将退出登录。当前设备保持登录。")
                }
                if let message { Section { SecurityNotice(message: message) } }
                Section {
                    SecuritySubmit(title: "保存新密码", busy: busy) { Task { await save() } }.disabled(!canSave)
                    Button("返回身份验证") { reset() }.disabled(busy)
                }
            }
        }
        .navigationTitle("修改密码").navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .disabled(busy)
    }
    private func reset() {
        current = ""; next = ""; confirm = ""; code = ""; verified = false; message = nil
    }
    private func verify() async {
        guard canSend else { return }
        busy = true; defer { busy = false }
        do {
            try await center.requestPasswordChangeCode(current: current)
            verified = true; code = ""; message = nil; nextSend = .now.addingTimeInterval(60)
        } catch let error as CloudAPIError where error.code == "invalid_credentials" {
            reset(); message = "当前密码不正确，请重新输入。"
        } catch let error as CloudAPIError where error.code == "email_not_verified" {
            reset(); message = "请先验证账户邮箱。"
        } catch { message = error.localizedDescription }
    }
    private func save() async {
        guard canSave else { return }
        busy = true; defer { busy = false }
        do {
            try await center.changePassword(current: current, new: next, code: cleanCode)
            reset(); completed = true
        } catch let error as CloudAPIError where error.code == "invalid_credentials" {
            reset(); message = "身份验证已失效，请重新验证。"
        } catch let error as CloudAPIError where error.code == "invalid_token" {
            message = "验证码不正确或已过期，请检查邮件或重新发送。"
        } catch { message = error.localizedDescription }
    }
}

private func sessionSymbol(_ platform: String) -> String {
    switch platform.lowercased() {
    case "agent", "macos", "mac", "windows", "linux": "laptopcomputer"
    case "web": "globe"
    case "ipad", "ipados": "ipad"
    default: "iphone"
    }
}

private struct AccountSessionsView: View {
    @Environment(AccountCenter.self) private var center
    @State private var sessions: [AccountCenter.AccountSession] = []
    @State private var loading = true
    @State private var error: String?
    @State private var confirmingOthers = false
    @State private var working = false
    var body: some View {
        List {
            if loading && sessions.isEmpty {
                Section { ProgressView().frame(maxWidth: .infinity) }
            } else if sessions.isEmpty && error == nil {
                ContentUnavailableView("暂无登录设备", systemImage: "laptopcomputer.and.iphone")
            }
            if !sessions.filter({ $0.current }).isEmpty {
                Section("当前设备") {
                    ForEach(sessions.filter { $0.current }) { session in sessionRow(session) }
                }
            }
            if !sessions.filter({ !$0.current }).isEmpty {
                Section("其他设备") {
                    ForEach(sessions.filter { !$0.current }) { session in sessionRow(session) }
                }
                Section {
                    SecuritySubmit(title: "退出其他所有设备", busy: working, destructive: true) { confirmingOthers = true }
                } footer: { Text("当前设备保持登录。其他设备需要重新登录。") }
            }
            if let error {
                Section {
                    SecurityNotice(message: error)
                    Button("重试") { Task { await refresh() } }.disabled(loading || working)
                }
            }
        }
        .listStyle(.insetGrouped).navigationTitle("登录设备").navigationBarTitleDisplayMode(.inline)
        .task { await refresh() }.refreshable { await refresh() }
        .confirmationDialog("退出其他所有设备？", isPresented: $confirmingOthers, titleVisibility: .visible) {
            Button("退出其他设备", role: .destructive) { Task { await revokeOthers() } }
        } message: { Text("当前设备保持登录。") }
    }
    private func sessionRow(_ session: AccountCenter.AccountSession) -> some View {
        NavigationLink {
            AccountSessionDetailView(session: session) { await refresh() }
        } label: {
            HStack(spacing: 14) {
                Image(systemName: sessionSymbol(session.platform))
                    .font(.system(size: 30, weight: .regular))
                    .foregroundStyle(.secondary).frame(width: 44)
                VStack(alignment: .leading, spacing: 4) {
                    Text(session.name).font(.body).foregroundStyle(.primary).settingsSingleLine()
                    Text(session.current ? "此设备" : (session.lastUsed.map { "最近活动 · " + $0.formatted(date: .abbreviated, time: .shortened) } ?? "最近活动未知"))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }.padding(.vertical, 4)
        }.disabled(working)
    }
    private func refresh() async {
        loading = true; defer { loading = false }
        do { sessions = try await center.accountSessions(); error = nil } catch { self.error = error.localizedDescription }
    }
    private func revokeOthers() async {
        guard !working else { return }
        working = true; defer { working = false }
        do { try await center.revokeOtherAccountSessions(); await refresh() } catch { self.error = error.localizedDescription }
    }
}

private struct AccountSessionDetailView: View {
    @Environment(AccountCenter.self) private var center
    @Environment(\.dismiss) private var dismiss
    let session: AccountCenter.AccountSession
    let onRevoked: () async -> Void
    @State private var confirm = false
    @State private var busy = false
    @State private var error: String?
    var body: some View {
        List {
            Section {
                VStack(spacing: 10) {
                    Image(systemName: sessionSymbol(session.platform))
                        .font(.system(size: 52, weight: .light)).foregroundStyle(.secondary)
                    Text(session.name).font(.title3.weight(.semibold)).settingsSingleLine()
                    Text(session.current ? "此设备" : "已登录设备").font(.footnote).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity).padding(.vertical, 16)
            }.listRowBackground(Color.clear)
            Section {
                if !session.platform.isEmpty {
                    LabeledContent("平台", value: session.platform == "agent" ? "电脑助手" : session.platform)
                }
                LabeledContent("最近活动") {
                    if let date = session.lastUsed { Text(date.formatted(date: .abbreviated, time: .shortened)) }
                    else { Text("未知") }
                }
            }
            if !session.current {
                Section {
                    SecuritySubmit(title: "退出此设备", busy: busy, destructive: true) { confirm = true }
                } footer: { Text("退出后，此设备需要重新登录才能使用账号服务。") }
            }
            if let error { Section { SecurityNotice(message: error) } }
        }.listStyle(.insetGrouped).navigationTitle("设备详情").navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("退出此设备？", isPresented: $confirm, titleVisibility: .visible) {
                Button("退出设备", role: .destructive) { Task { await revoke() } }
            } message: { Text(session.name) }
    }
    private func revoke() async {
        guard !busy, !session.current else { return }
        busy = true; defer { busy = false }
        do { try await center.revokeAccountSession(session.id); await onRevoked(); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}

private struct AccountEmailVerifyView: View {
    @Environment(AccountCenter.self) private var center
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var message: String?
    @State private var busy = false
    @State private var sent = false
    @State private var completed = false
    @State private var nextSend = Date.distantPast
    private var cleanCode: String { code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
    var body: some View {
        Form {
            if completed || center.emailVerified {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("邮箱已验证")
                        Text(maskedEmail(center.profile?.email)).font(.footnote).foregroundStyle(.secondary)
                    }
                    SecuritySubmit(title: "完成", busy: false) { dismiss() }
                }
            } else {
                Section {
                    Text(maskedEmail(center.profile?.email)).foregroundStyle(.primary)
                } footer: { Text("验证码用于确认你可以访问该邮箱。") }
                if sent {
                    Section {
                        TextField("8 位验证码", text: $code).textContentType(.oneTimeCode)
                            .textInputAutocapitalization(.characters).autocorrectionDisabled().privacySensitive()
                        SecurityResend(nextSend: nextSend, busy: busy) { Task { await send() } }
                    } header: { Text("邮箱验证码") } footer: { Text("请检查收件箱和垃圾邮件，验证码有效期 24 小时。") }
                }
                if let message { Section { SecurityNotice(message: message) } }
                Section {
                    if sent {
                        SecuritySubmit(title: "验证邮箱", busy: busy) { Task { await verify() } }.disabled(cleanCode.count != 8 || busy)
                    } else {
                        SecuritySubmit(title: "发送验证码", busy: busy) { Task { await send() } }
                            .disabled(!center.capabilities.emailVerification)
                    }
                }
            }
        }.navigationTitle("验证邮箱").navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively).disabled(busy)
    }
    private func send() async {
        guard !busy, center.capabilities.emailVerification else { return }
        busy = true; defer { busy = false }
        do { try await center.requestEmailVerification(); sent = true; code = ""; message = nil; nextSend = .now.addingTimeInterval(60) }
        catch { message = error.localizedDescription }
    }
    private func verify() async {
        guard !busy, cleanCode.count == 8 else { return }
        busy = true; defer { busy = false }
        do { try await center.confirmEmail(code: cleanCode); code = ""; completed = true; message = nil }
        catch let error as CloudAPIError where error.code == "invalid_token" { message = "验证码不正确或已过期，请重新发送。" }
        catch { message = error.localizedDescription }
    }
}

private struct AccountDeleteView: View {
    @Environment(AccountCenter.self) private var center
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var confirm = false
    @State private var busy = false
    @State private var message: String?
    var body: some View {
        Form {
            Section {
                Text("注销后无法恢复账号。").font(.headline)
                Text("账号资料和云端账户数据将被删除，法律要求保留的记录除外。本机模型及本机数据不会自动删除。")
                    .font(.subheadline).foregroundStyle(.secondary)
            } header: { Text("注销的影响") }
            Section {
                Link(destination: URL(string: "https://apps.apple.com/account/subscriptions")!) {
                    Text("管理 Apple 订阅")
                }
            } footer: { Text("注销不会自动取消 Apple 订阅。") }
            if center.signInMethods.contains("password") {
                Section {
                    SecureField("当前密码", text: $password).textContentType(.password)
                        .privacySensitive().textInputAutocapitalization(.never).autocorrectionDisabled()
                } header: { Text("验证身份") }
                if let message { Section { SecurityNotice(message: message) } }
                Section {
                    SecuritySubmit(title: "永久注销账号", busy: busy, destructive: true) { confirm = true }
                        .disabled(password.isEmpty)
                }
            } else {
                Section {
                    SecurityNotice(message: "当前版本尚未支持 Apple 登录账号的身份复验与注销，请勿将退出登录当作注销。")
                }
            }
        }.navigationTitle("注销账号").navigationBarTitleDisplayMode(.inline)
            .disabled(busy)
            .confirmationDialog("永久注销此账号？", isPresented: $confirm, titleVisibility: .visible) {
                Button("永久注销", role: .destructive) { Task { await delete() } }
            } message: { Text("此操作不可撤销。") }
    }
    private func delete() async {
        guard !busy, !password.isEmpty, center.signInMethods.contains("password") else { return }
        busy = true; defer { busy = false }
        do { try await center.deleteAccount(password: password); password = ""; dismiss() }
        catch { message = error.localizedDescription }
    }
}

private struct AccountPlansView: View {
    @Environment(AccountCenter.self) private var center
    @State private var period = PlanPeriod.monthly
    @State private var message: String?
    @State private var busy = false
    var body: some View {
        List {
            if center.plans.isEmpty { Text("暂无可显示的方案。") .foregroundStyle(.secondary) }
            else {
                Section {
                    Picker("计费周期", selection: $period) { Text("按月").tag(PlanPeriod.monthly); Text("按年").tag(PlanPeriod.annual) }.pickerStyle(.segmented)
                    ForEach(center.plans.filter { $0.period == period }) { plan in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack { Text(plan.name).font(.body).settingsSingleLine(); Spacer(); Text(plan.priceText).foregroundStyle(.secondary) }
                            Text(plan.includedSummary).font(.footnote).foregroundStyle(.secondary)
                            if plan.id == center.entitlement.planId && center.entitlement.status == .active { Text("当前权益").font(.caption).foregroundStyle(.secondary) }
                            else if center.purchaseBlockedReason == nil { Button("订阅") { Task { await purchase(plan) } }.disabled(busy) }
                        }.padding(.vertical, 4)
                    }
                } footer: { if let reason = center.purchaseBlockedReason { Text(reason) } }
            }
            if let message { Section { Text(message).font(.footnote).foregroundStyle(.secondary) } }
        }.navigationTitle("方案与权益").navigationBarTitleDisplayMode(.inline)
    }
    private func purchase(_ plan: SubscriptionPlan) async {
        busy = true; defer { busy = false }
        do { try await center.purchase(plan); message = nil } catch { message = error.localizedDescription }
    }
}
