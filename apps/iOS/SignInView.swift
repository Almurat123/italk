import SwiftUI
import AgentRuntime

/// Sign-in and registration. Local features never need an account, so the screen says how to keep using iTalk without one.
/// Only the contract's real calls exist here (`signIn`, `signUp`); anything else is described as not yet open. No success is ever simulated.
struct SignInSheet: View {
    private enum Field { case email, password }
    private enum ErrorLocation { case email, password, credentials, general }
    @Environment(AccountCenter.self) private var center
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var registering = false
    @State private var email = ""
    @State private var password = ""
    @State private var showsPassword = false
    @State private var working = false
    @State private var error: String?
    @State private var errorLocation: ErrorLocation?
    @State private var recoveryNote = false
    @State private var showRecovery = false
    @FocusState private var focus: Field?

    private var unavailable: Bool { center.availability == .notDeployed }
    private var emailValid: Bool {
        let parts = email.trimmingCharacters(in: .whitespaces).split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty && parts[1].contains(".") && !parts[1].hasSuffix(".")
    }
    private var passwordLongEnough: Bool { password.count >= 8 }
    private var canSubmit: Bool {
        !unavailable && !working && !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !password.isEmpty
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                header.padding(.top, 36)
                if unavailable { notice("账户服务暂未开通，现在无法登录或注册。", icon: "info.circle").padding(.top, 20) }
                form.padding(.top, 28)
                primaryButton.padding(.top, 20)
                secondaryActions.padding(.top, 14)
                footer.padding(.top, 28)
            }.padding(.horizontal, 24).padding(.bottom, 16).frame(maxWidth: 460).frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: email) { _, _ in
            if errorLocation == .email || errorLocation == .credentials { clearError() }
        }
        .onChange(of: password) { _, _ in
            if errorLocation == .password || errorLocation == .credentials { clearError() }
        }
        .background { backdrop.ignoresSafeArea() }
        .overlay(alignment: .topTrailing) {
            Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: 15, weight: .semibold)).frame(width: 36, height: 36) }
                .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .circle).tint(.primary)
                .padding(.top, 14).padding(.trailing, 16).accessibilityLabel("关闭")
        }
        .presentationDetents([.large]).presentationDragIndicator(.hidden)
        .sheet(isPresented: $showRecovery) { NavigationStack { PasswordRecoveryView(initialEmail: email) } }
        .alert("找回密码", isPresented: $recoveryNote) {
            Button("好", role: .cancel) {}
        } message: { Text("当前账户服务尚未配置邮件验证，暂时无法通过邮箱找回密码。") }
    }

    // MARK: Pieces

    private var backdrop: some View {
        ZStack(alignment: .top) {
            Color(.systemBackground)
            LinearGradient(colors: [Color.accentColor.opacity(0.20), Color.accentColor.opacity(0.05), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 360)
        }
    }

    private var header: some View {
        VStack(spacing: 14) {
            BrandAvatar(size: 76)
            HStack(spacing: 0) {
                Text("i").foregroundStyle(.tint); Text("Talk").foregroundStyle(.primary)
            }.font(.system(size: 34, weight: .semibold, design: .rounded)).tracking(-0.5)
            VStack(spacing: 6) {
                Text(registering ? "创建你的账户" : "欢迎回来").font(.title3.weight(.semibold)).contentTransition(.opacity)
                Text("登录后可管理 iTalk 账号与订阅；本机模型和个人 API Key 无需登录。")
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }.frame(maxWidth: .infinity)
    }

    private var form: some View {
        VStack(spacing: 0) {
            field(icon: "envelope", focused: focus == .email, invalid: errorLocation == .email) {
                TextField("邮箱", text: $email).textContentType(.emailAddress).keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .focused($focus, equals: .email).submitLabel(.next).onSubmit { focus = .password }
                    .accessibilityIdentifier("signin.email")
            }
            fieldMessage(for: .email)
            field(icon: "lock", focused: focus == .password, invalid: errorLocation == .password) {
                HStack {
                    Group {
                        if showsPassword { TextField("密码", text: $password) } else { SecureField("密码", text: $password) }
                    }.textContentType(registering ? .newPassword : .password).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .focused($focus, equals: .password).submitLabel(.go).onSubmit { if canSubmit { Task { await submit() } } }
                        .accessibilityIdentifier("signin.password")
                    Button { showsPassword.toggle() } label: {
                        Image(systemName: showsPassword ? "eye.slash" : "eye").foregroundStyle(.secondary).frame(width: 30, height: 30)
                    }.buttonStyle(.plain).accessibilityLabel(showsPassword ? "隐藏密码" : "显示密码")
                }
            }
            fieldMessage(for: .password)
            if errorLocation == .general, let error {
                Text(error).font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4).padding(.top, 4)
            }
        }.animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: registering)
    }

    private func fieldMessage(for location: ErrorLocation) -> some View {
        let shared = location == .password && errorLocation == .credentials
        let message = errorLocation == location || shared ? error : (location == .password && registering ? "至少 8 位" : nil)
        return Text(message ?? " ")
            .font(.caption)
            .foregroundStyle(errorLocation == location || shared ? Color.red.opacity(0.85) : Color.secondary)
            .frame(maxWidth: .infinity, minHeight: 22, alignment: shared ? .center : .leading)
            .padding(.horizontal, 4)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityHidden(message == nil)
    }

    private func field<Content: View>(icon: String, focused: Bool, invalid: Bool, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 17)).foregroundStyle(.secondary).frame(width: 22)
            content()
        }
        .padding(.horizontal, 16).frame(minHeight: 54)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(invalid ? Color.red.opacity(0.65) : (focused ? Color.accentColor.opacity(0.7) : Color.clear), lineWidth: 1) }
    }

    private var primaryButton: some View {
        Button { Task { await submit() } } label: {
            ZStack {
                if working { ProgressView().tint(.white) } else { Text(registering ? "注册" : "登录").font(.headline) }
            }.frame(maxWidth: .infinity, minHeight: 28)
        }
        .buttonStyle(.glassProminent).controlSize(.large).disabled(!canSubmit)
        .accessibilityIdentifier("signin.submit")
    }

    private var secondaryActions: some View {
        VStack(spacing: 12) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) { registering.toggle(); clearError() }
            } label: {
                Text(registering ? "已有账户？登录" : "还没有账户？注册").font(.subheadline.weight(.medium))
            }.accessibilityIdentifier("signin.toggle")
            if !registering {
                Button("忘记密码？") { if center.capabilities.passwordReset { showRecovery = true } else { recoveryNote = true } }.font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("signin.recover")
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 10) {
            Button("暂不登录，继续使用本机功能") { dismiss() }.font(.subheadline).foregroundStyle(.secondary)
                .accessibilityIdentifier("signin.skip")
            Text("本机模型、对话和记忆保存在这台设备上，无需账户，始终免费。")
                .font(.caption).foregroundStyle(.tertiary).multilineTextAlignment(.center)
        }
    }

    private func notice(_ text: String, icon: String, tint: Color = .secondary) -> some View {
        Label { Text(text).font(.footnote).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: icon) }
            .foregroundStyle(tint).frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func clearError() { error = nil; errorLocation = nil }

    private func submit() async {
        guard canSubmit else { return }
        guard emailValid else { error = "请输入正确的邮箱地址"; errorLocation = .email; focus = .email; return }
        guard !registering || passwordLongEnough else { error = "注册密码至少需要 8 位"; errorLocation = .password; focus = .password; return }
        focus = nil; working = true; clearError()
        do {
            if registering { try await center.signUp(email: email.trimmingCharacters(in: .whitespaces), password: password) }
            else { try await center.signIn(email: email.trimmingCharacters(in: .whitespaces), password: password) }
            dismiss()
        } catch {
            self.error = error.localizedDescription
            if let apiError = error as? CloudAPIError {
                switch apiError.code {
                case "invalid_email", "email_taken": errorLocation = .email
                case "invalid_credentials": errorLocation = .credentials
                case "weak_password": errorLocation = .password
                default: errorLocation = .general
                }
            } else { errorLocation = .general }
        }
        working = false
    }
}

private struct PasswordRecoveryView: View {
    @Environment(AccountCenter.self) private var center
    @Environment(\.dismiss) private var dismiss
    @State private var email: String
    @State private var code = ""
    @State private var password = ""
    @State private var confirm = ""
    @State private var requested = false
    @State private var completed = false
    @State private var busy = false
    @State private var message: String?

    init(initialEmail: String) { _email = State(initialValue: initialEmail) }

    var body: some View {
        Form {
            if completed {
                Section { Text("密码已重置，请使用新密码登录。")
                    Button("返回登录") { dismiss() }
                }
            } else {
                Section {
                    TextField("账户邮箱", text: $email).textContentType(.emailAddress).keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().disabled(requested)
                    if requested {
                        TextField("邮箱验证码", text: $code).textContentType(.oneTimeCode)
                            .textInputAutocapitalization(.characters).autocorrectionDisabled()
                        SecureField("新密码，至少 8 位", text: $password).textContentType(.newPassword)
                        SecureField("确认新密码", text: $confirm).textContentType(.newPassword)
                        if !confirm.isEmpty && password != confirm { Text("两次输入的密码不一致。").font(.footnote).foregroundStyle(.red) }
                        Button("重置密码") { Task { await reset() } }.disabled(busy || code.isEmpty || password.count < 8 || password != confirm)
                        Button("更换邮箱") { requested = false; code = ""; password = ""; confirm = ""; message = nil }
                    } else {
                        Button("发送验证码") { Task { await send() } }.disabled(busy || email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } footer: { Text("重置密码后，所有已登录设备都需要重新登录。") }
                if let message { Section { Text(message).font(.footnote).foregroundStyle(.secondary) } }
            }
        }.navigationTitle("找回密码").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
    }

    private func send() async {
        busy = true; defer { busy = false }
        do {
            try await center.requestPasswordReset(email: email.trimmingCharacters(in: .whitespacesAndNewlines))
            requested = true; message = "如果该邮箱可以接收重置邮件，验证码将发送到邮箱。"
        } catch { message = error.localizedDescription }
    }
    private func reset() async {
        busy = true; defer { busy = false }
        do {
            try await center.confirmPasswordReset(email: email.trimmingCharacters(in: .whitespacesAndNewlines), code: code, newPassword: password)
            code = ""; password = ""; confirm = ""; completed = true
        } catch { message = error.localizedDescription }
    }
}
