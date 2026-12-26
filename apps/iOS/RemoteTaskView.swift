import SwiftUI
import AgentRuntime
import AssistantCore
import RemoteAgent
import UIKit

/// Remote screenshots use the exact same hero source and viewer as chat photos.
/// The task identifier is stable across remote refreshes and does not depend
/// on image bytes or the current position of the card in the timeline.
struct RemoteScreenshotThumbnail: View {
    let image: UIImage
    let taskID: String
    var sourceNamespace = "chat"
    private var viewerID: String { "remote.screenshot.\(sourceNamespace).\(taskID)" }

    private func openViewer() {
        ImageViewerPresenter.shared.open(ImageViewerItem(id: viewerID, image: image, cornerRadius: 18))
    }

    var body: some View {
        Button(action: openViewer) {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .imageHeroSource(id: viewerID)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("查看 Mac 截图")
        .accessibilityIdentifier("remote.screenshot.\(taskID)")
        .contextMenu {
            Button("全屏查看", systemImage: "arrow.up.left.and.arrow.down.right") { openViewer() }
            Button("复制图片", systemImage: "doc.on.doc") { UIPasteboard.general.image = image }
        }
    }
}


/// Wait for the completed attachment, including a state transition that
/// arrives after hasScreenshot. Cancellation must not become a stale error.
struct RemoteScreenshotAttachment: View {
    let task: RemoteTaskInfo
    let sourceNamespace: String
    let load: @MainActor (RemoteTaskInfo) async throws -> Data
    @State private var screenshot: UIImage?
    @State private var screenshotError: String?
    @State private var retry = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let screenshot {
                RemoteScreenshotThumbnail(image: screenshot, taskID: task.id, sourceNamespace: sourceNamespace)
                Text("Mac 截图 · 点击查看原图").font(.caption).foregroundStyle(.secondary)
            } else if let screenshotError {
                Text(screenshotError).font(.caption).foregroundStyle(.orange)
                Button("重新接收图片") { retry += 1 }.buttonStyle(.bordered)
            } else {
                ProgressView("正在接收截图")
            }
        }
        .task(id: "\(task.id):\(task.state.rawValue):\(task.hasScreenshot == true):\(retry)") {
            guard task.hasScreenshot == true, task.state == .completed, screenshot == nil else { return }
            screenshotError = nil
            do {
                let bytes = try await load(task)
                try Task.checkCancellation()
                let started = ProcessInfo.processInfo.systemUptime
                guard let image = UIImage(data: bytes) else { throw RemoteError.malformedResponse }
                screenshot = image
                RuntimeLogStore.shared.log(.info, category: "computer-use", "screenshot_preview_ready", detail: "task=\(task.id) decodeMs=\(Int((ProcessInfo.processInfo.systemUptime-started)*1000))")
            } catch is CancellationError {} catch {
                guard !Task.isCancelled else { return }
                screenshotError = "截图已生成，但接收失败：\(error.localizedDescription)"
            }
        }
    }
}

struct RemoteReplyResults: View {
    let turnId: UUID
    var placed: Set<ReplyAttachment> = []
    var inlineID: String? = nil
    @Environment(RemoteDeviceCenter.self) private var center: RemoteDeviceCenter?

    var body: some View {
        production
    }

    @ViewBuilder private var production: some View {
        if let center {
            content(tasks: center.chatTasks(for: turnId), load: center.loadScreenshot)
        } else if inlineID != nil {
            unavailable
        }
    }

    private var unavailable: some View {
        Label("此设备暂无这张 Mac 截图", systemImage: "photo").font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private func content(tasks: [RemoteTaskInfo], load: @escaping @MainActor (RemoteTaskInfo) async throws -> Data) -> some View {
        if let inlineID {
            if let task = tasks.first(where: { $0.id == inlineID && $0.state == .completed && $0.hasScreenshot == true }) {
                RemoteScreenshotAttachment(task: task, sourceNamespace: "reply-\(turnId)", load: load)
                    .id(task.id)
            } else { unavailable }
        } else {
            RemoteReplyContent(turnId: turnId, tasks: tasks.filter {
                !placed.contains(.init(kind: .screenshot, id: $0.id)) || $0.isForegroundDeferred
            }, load: load)
        }
    }
}


private struct RemoteReplyContent: View {
    let turnId: UUID
    let tasks: [RemoteTaskInfo]
    let load: @MainActor (RemoteTaskInfo) async throws -> Data

    var body: some View {
        ForEach(tasks.filter { $0.state == .completed && $0.hasScreenshot == true }) { task in
            RemoteScreenshotAttachment(task: task, sourceNamespace: "reply-\(turnId)", load: load)
        }
        if let deferred = tasks.last(where: \.isForegroundDeferred) {
            Label(deferred.summary, systemImage: "pause.circle")
                .font(.subheadline).foregroundStyle(.secondary)
                .accessibilityIdentifier("remote.reply.deferred.\(turnId)")
        }
    }
}

/// Render the same host-owned approval in the originating chat. Nothing in
/// this card grants permissions locally; both clients resolve the same ID.
struct RemoteChatTasksView: View {
    let turnId: UUID
    @Environment(RemoteDeviceCenter.self) private var center: RemoteDeviceCenter?

    var body: some View {
        if let center {
            ForEach(center.chatTasks(for: turnId)) { task in
                RemoteChatTaskCard(task: task, center: center)
            }
        }
    }
}


private struct MacPermissionNotice: View {
    let task:RemoteTaskInfo
    let center:RemoteDeviceCenter
    let block:RemoteTranscript.PermissionBlock?
    let failure:String?
    @State private var guide=false
    @State private var checking=false
    private var title:String {
        switch block?.permission {
        case "screen_recording":"屏幕录制权限"
        case "accessibility":"辅助功能权限"
        case "event_synthesizing":"键鼠操作权限"
        default:"Mac 系统授权"
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:9){
            let unavailable = block == nil && center.computerFailureCode(for:task.id) == "computer_permission_check_unavailable"
            Label(unavailable ? "暂时无法检测" : (block == nil ? "操作未完成":title),systemImage:unavailable ? "desktopcomputer":"lock.shield")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.orange).lineLimit(1)
            Text(failure ?? "请在 Mac 的系统设置中完成授权。当前操作尚未执行；权限恢复后将重新验证并继续。")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if let block { Text("等待截止：\(block.deadline.formatted(date:.omitted,time:.shortened))").font(.caption).foregroundStyle(.secondary) }
            HStack {
                if !unavailable { Button("授权指南"){guide=true}.buttonStyle(.bordered) }
                Button(checking ? "检测中…":"重新检测"){
                    checking=true;Task{await center.loadCapabilities(deviceId:task.deviceId);checking=false}
                }.buttonStyle(.bordered).disabled(checking)
                if block != nil {Button("取消任务",role:.destructive){Task{await center.cancelTask(task.id)}}.buttonStyle(.borderless)}
            }.font(.footnote)
        }.accessibilityIdentifier("remote.systemPermission.\(task.id)")
            .alert("在 Mac 完成授权",isPresented:$guide){Button("好",role:.cancel){}} message:{
                Text("在 Mac 打开系统设置 → 隐私与安全性 → "+title+"，检查 iTalk Desktop。若系统要求确认、重新启动或输入密码，请在电脑本机完成。手机不能代替系统授权。")
            }
    }
}

struct RemoteChatTaskCard: View {
    let task: RemoteTaskInfo
    let center: RemoteDeviceCenter
    var step: AgentStep? = nil
    var ordinal = 1
    @State private var busy = false
    @State private var error: String?
    @State private var showDetails = false
    @State private var elapsedDeadline: Date?

    private var stateText: String {
        if center.transcript(for:task.id)?.permissionBlock != nil && !task.state.isFinished { return "等待 Mac 系统授权" }
        if task.isInputOutcomeUnknown { return "输入结果未知 · 先观察，不要重试" }
        if task.errorCode == "computer_cancelled_before_dispatch" { return "已取消 · 输入未派发" }
        if task.errorCode == "computer_observation_failed" { return "未能读取目标界面" }
        if task.errorCode == "computer_input_not_dispatched" { return "输入未派发" }
        if task.isForegroundDeferred { return "等待你继续 · 输入未派发" }
        return switch task.state {
        case .queued: "电脑已接收，等待开始"
        case .awaitingApproval: "等待你确认"
        case .running: "电脑正在执行"
        case .completed: "操作已返回结果"
        case .failed: "电脑操作失败"
        case .cancelled: "电脑操作已取消"
        case .lost: "电脑暂时离线，结果未确认"
        }
    }

    // IT1225-TRACE (RareAIComponents.swift). The host's direct call is bound
    // to this task. Do not guess a command from its output or a neighboring task.
    private var command: String? {
        guard let direct = center.transcript(for: task.id)?.steps["direct"],
              direct.name == "run_command", direct.summary.hasPrefix("Run: ") else { return nil }
        return String(direct.summary.dropFirst(5))
    }

    private var resultText: String {
        // taskInfo may fall back to the tool_call summary before or after
        // completion. Only a matching completed call can supply actual output.
        if task.errorCode == "computer_bridge_offline" { return "控制服务离线" }
        if task.state == .completed {
            if let step, step.state == .succeeded, !step.summary.isEmpty { return step.summary }
            if let direct = center.transcript(for: task.id)?.steps["direct"],
               direct.state == .succeeded, let output = direct.preview, !output.isEmpty { return output }
        }
        if let command, task.summary == "Run: " + command { return "" }
        return task.summary
    }

    private var compactStatus: String {
        if task.isInputNotDispatched { return "输入未派发" }
        switch task.state {
        case .queued: return "排队中"
        case .running: return "执行中"
        case .completed: return "已返回"
        case .cancelled: return "已取消"
        case .failed: return step?.recoveredBy == nil ? "未完成" : "已恢复"
        case .awaitingApproval, .lost: return stateText
        }
    }

    var body: some View {
        Group {
            if task.state != .lost, task.state != .awaitingApproval, task.pendingApproval == nil,
               !task.isInputOutcomeUnknown, !task.isForegroundDeferred,
               task.state.isFinished || center.transcript(for: task.id)?.permissionBlock == nil,
               center.systemPermissionFailure(for: task.id) == nil {
                let hint = step?.runtimeHint ?? ""
                RuntimeCallDisclosure(id: step?.id ?? task.id, title: step?.runtimeTitle ?? "电脑任务",
                                      ordinal: ordinal, hint: hint.isEmpty ? ToolActivity.commandHint(command ?? "") : hint,
                                      status: compactStatus, active: task.state == .running) {
                    if let command { RuntimeReceiptText(text: command, monospaced: true) }
                    RuntimeReceiptText(text: stateText)
                    let detail = resultText
                    if !detail.isEmpty, detail != stateText {
                        RuntimeReceiptText(text: detail, monospaced: command != nil || detail.contains("\n"))
                    }
                    if let duration = step?.runtimeDuration {
                        Text("用时 \(duration)").font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else if let approval = task.pendingApproval, task.state == .awaitingApproval || task.state == .lost {
                // IT1225-TRACE (RareAIComponents.swift). Keep the details button outside
                // a stopped timeline. The one-shot expiry only updates the label and actions.
                let deadline = approval.expiresAt
                attentionCard(expired: elapsedDeadline == deadline || deadline <= Date.now)
                    .task(id: deadline) {
                        guard deadline > Date.now else { return }
                        while deadline > Date.now {
                            do { try await Task.sleep(for: .seconds(min(3600, max(0, deadline.timeIntervalSinceNow)))) }
                            catch { return }
                        }
                        if !Task.isCancelled { elapsedDeadline = deadline }
                    }
            } else {
                attentionCard(expired: false)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("remote.chat.task.\(task.id)")
    }

    private func attentionCard(expired: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            // IT-1224-TEXT (AssistantCore/Conversation.swift). The state text
            // includes any dispatch uncertainty and needs no extra status badge.
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(expired && task.state == .awaitingApproval ? "本次确认已过期" : stateText)
                    .font(.subheadline.weight(.semibold))
                if let approval = task.pendingApproval, task.state == .awaitingApproval {
                    Spacer(minLength: 0)
                    Text(approval.risk == .sensitive ? "敏感操作 · 仅限本次" : "仅限本次")
                        .font(.caption).foregroundStyle(approval.risk == .sensitive ? Color.orange : .secondary)
                }
            }
            if let block=center.transcript(for:task.id)?.permissionBlock,!task.state.isFinished {
                MacPermissionNotice(task:task,center:center,block:block,failure:nil)
            } else if let failure=center.systemPermissionFailure(for:task.id),task.state == .failed {
                MacPermissionNotice(task:task,center:center,block:nil,failure:failure)
            } else if let approval = task.pendingApproval, task.state == .awaitingApproval || task.state == .lost {
                // IT1225-TRACE. The host summary clips commands at 200 characters.
                // Review the actual command before authorizing, retaining all other details.
                if let command = approval.detail?["command"]?.string, !command.isEmpty, approval.summary.hasPrefix("Run: ") {
                    Text("在电脑上运行命令").font(.footnote).foregroundStyle(.secondary)
                    ApprovalText(text: command, monospaced: true)
                } else {
                    ApprovalText(text: approval.summary)
                }
                if let detail = approval.detail {
                    RuntimeDisclosure(expanded: $showDetails, identifier: "remote.approval.detail.\(approval.id)") {
                        Text("查看操作详情").font(.footnote)
                    } details: {
                        ApprovalText(text: detail.compactString, monospaced: true)
                    }
                }
                if expired && task.state == .lost {
                    Text("本次确认已过期").font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 10) {
                    Button { decide(approval.id, true) } label: {
                        Text("允许一次").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).accessibilityIdentifier("remote.approve.\(approval.id)")
                    Button(role: .destructive) { decide(approval.id, false) } label: {
                        Text("不允许").font(.subheadline).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered).accessibilityIdentifier("remote.decline.\(approval.id)")
                }
                .buttonBorderShape(.capsule).controlSize(.regular)
                .disabled(busy || task.state == .lost || expired)
            } else if !task.summary.isEmpty {
                Text(task.summary).font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.orange) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: MarkdownStyle.corner))
        .overlay { RoundedRectangle(cornerRadius: MarkdownStyle.corner).strokeBorder(ToolCardStyle.stroke, lineWidth: 0.5) }
        .onChange(of: task.pendingApproval?.id) { _, _ in showDetails = false; error = nil }
    }

    private func decide(_ id: String, _ allow: Bool) {
        guard !busy, task.state == .awaitingApproval, let approval = task.pendingApproval,
              approval.id == id, approval.expiresAt > Date.now else { return }
        busy = true; error = nil
        Task { @MainActor in
            defer { busy = false }
            do { try await center.respondToApproval(taskId: task.id, approve: allow, forRestOfTask: false, approvalId: id) }
            catch { self.error = error.localizedDescription }
        }
    }
}


struct RemoteTaskView: View {
    let taskId: String
    let deviceId: String
    @Environment(RemoteDeviceCenter.self) private var center
    @Environment(\.dismiss) private var dismiss
    @State private var followUp = ""
    @State private var answerText = ""
    @State private var failure: String?
    @State private var confirmDelete = false
    @State private var sentGeneratedFollowup = false

    private var info: RemoteTaskInfo? { center.device(deviceId)?.tasks.first { $0.id == taskId } }
    private var transcript: RemoteTranscript { center.transcript(for: taskId) ?? RemoteTranscript() }

    var body: some View {
        List {
            if let info {
                Section { header(info) }
                if let block=transcript.permissionBlock,!info.state.isFinished {
                    Section { MacPermissionNotice(task:info,center:center,block:block,failure:nil) }
                } else if let failure=center.systemPermissionFailure(for:info.id),info.state == .failed {
                    Section { MacPermissionNotice(task:info,center:center,block:nil,failure:failure) }
                }
            }
            if !transcript.plan.isEmpty { Section("计划") { ForEach(Array(transcript.plan.enumerated()), id: \.offset) { _, item in planRow(item) } } }
            Section("过程") {
                if transcript.items.isEmpty { HStack { ProgressView().controlSize(.small); Text("等待电脑开始…").foregroundStyle(.secondary) } }
                ForEach(Array(transcript.items.enumerated()), id: \.offset) { _, item in row(item) }
            }
            if let message = failure { Section { Text(message).font(.footnote).foregroundStyle(.orange) } }
            if transcript.isFinished { finishedSection }
        }
        .navigationTitle(info?.title ?? "任务").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if let info, !info.state.isFinished { Button("停止", role: .destructive) { Task { await center.cancelTask(taskId) } }.accessibilityIdentifier("remote.task.stop") }
                else { Button(role: .destructive) { confirmDelete = true } label: { Image(systemName: "trash") }.accessibilityLabel("删除这个任务") }
            }
        }
        .confirmationDialog("删除后，电脑上这个任务的记录也会被清除。", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除", role: .destructive) { Task { await center.deleteTask(taskId); dismiss() } }
        }
        .task { await center.openTask(taskId) }
    }

    // MARK: Pieces

    @ViewBuilder private func header(_ info: RemoteTaskInfo) -> some View {
        HStack(spacing: 8) {
            Image(systemName: (info.isForegroundDeferred || info.isInputNotDispatched) ? "pause.circle" : (info.isInputOutcomeUnknown ? "questionmark.circle" : Self.symbol(info.state))).foregroundStyle((info.isForegroundDeferred || info.isInputNotDispatched) ? Color.secondary : (info.isInputOutcomeUnknown ? Color.orange : Self.color(info.state)))
            Text(info.isInputOutcomeUnknown ? "输入结果未知 · 先观察，不要重试" : (info.errorCode == "computer_cancelled_before_dispatch" ? "已取消 · 输入未派发" : (info.isForegroundDeferred ? "等待你继续 · 输入未派发" : Self.stateText(info.state)))).font(.subheadline.weight(.semibold))
            Spacer()
            if !info.state.isFinished { ProgressView().controlSize(.small) }
        }
        if (info.isInputOutcomeUnknown || info.isInputNotDispatched), !info.summary.isEmpty {
            Text(info.summary).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
        }
        if info.state == .lost { Text("电脑暂时联系不上，任务可能仍在电脑上运行。联系上之后会显示最新结果。").font(.footnote).foregroundStyle(.secondary) }
        if let model = info.modelId { Text(model.replacingOccurrences(of: "italk/", with: "iTalk · ").replacingOccurrences(of: "ollama/", with: "电脑本地 · ")).font(.caption).foregroundStyle(.secondary) }
    }

    private func planRow(_ item: RemoteTranscript.PlanItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: item.status == "completed" ? "checkmark.circle.fill" : item.status == "in_progress" ? "circle.dotted.circle" : item.status == "cancelled" ? "xmark.circle" : "circle")
                .foregroundStyle(item.status == "completed" ? Color.green : item.status == "in_progress" ? Color.accentColor : Color.secondary)
            Text(item.text).strikethrough(item.status == "cancelled").foregroundStyle(item.status == "completed" ? .secondary : .primary)
        }.font(.subheadline)
    }

    @ViewBuilder private func row(_ item: RemoteTranscript.Item) -> some View {
        switch item {
        case .text(let text):
            VStack(alignment: .leading, spacing: 8) {
                MarkdownAnswerView(text: text, streaming: !transcript.isFinished)
                    .environment(\.genUIHandler, GenUIHandler(send: { text, key in
                        await sendGeneratedFollowup(text, key: key)
                    }, canSend: transcript.isFinished && info != nil))
                    .environment(\.genUINamespace, "remote:\(deviceId):\(taskId)")
                if sentGeneratedFollowup && text.localizedCaseInsensitiveContains("```italk-ui") {
                    Text("已发送到电脑，可返回任务列表查看进度。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        case .reasoning(let text): DisclosureGroup("思考过程") { Text(text).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled) }.font(.subheadline)
        case .note(let note): Label(note, systemImage: "info.circle").font(.footnote).foregroundStyle(.secondary)
        case .step(let id): if let step = transcript.steps[id] { stepRow(step) }
        case .approval(let id): if let approval = transcript.approvals[id] { approvalRow(approval) }
        case .question(let id): if let question = transcript.questions[id] { questionRow(question) }
        }
    }

    private func stepRow(_ step: RemoteTranscript.Step) -> some View {
        HStack(alignment: .top, spacing: 10) {
            switch step.state {
            case .running: ProgressView().controlSize(.small).frame(width: 20)
            case .succeeded: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).frame(width: 20)
            case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.orange).frame(width: 20)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(step.summary).font(.subheadline)
                if let preview = step.preview, !preview.isEmpty, step.state != .running { Text(preview).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
            }
        }
    }

    @ViewBuilder private func approvalRow(_ a: RemoteTranscript.Approval) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(a.state == .pending ? "需要你确认" : Self.approvalText(a.state), systemImage: a.state == .pending ? "hand.raised.fill" : (a.state == .approved ? "checkmark.shield" : "xmark.shield"))
                .font(.subheadline.weight(.semibold)).foregroundStyle(a.state == .pending ? Color.orange : Color.secondary)
            Text(a.summary).font(.subheadline)
            if a.tainted { Text("这次操作是在读取网页等外部内容之后提出的，请确认确实是你想要的。").font(.caption).foregroundStyle(.orange) }
            if a.state == .pending {
                HStack {
                    Button("允许") { respond(true, rest: false, approvalId: a.id) }.buttonStyle(.borderedProminent).accessibilityIdentifier("remote.approve")
                    if a.scopes.contains("task") && !a.tainted { Button("本任务内都允许") { respond(true, rest: true, approvalId: a.id) }.buttonStyle(.bordered) }
                    Button("不允许", role: .destructive) { respond(false, rest: false, approvalId: a.id) }.buttonStyle(.bordered).accessibilityIdentifier("remote.decline")
                }.controlSize(.small)
            }
        }.padding(.vertical, 2)
    }

    @ViewBuilder private func questionRow(_ q: RemoteTranscript.Question) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(q.state == .pending ? "助手在问你" : "助手的问题", systemImage: "questionmark.bubble.fill").font(.subheadline.weight(.semibold)).foregroundStyle(q.state == .pending ? Color.accentColor : Color.secondary)
            Text(q.text).font(.subheadline)
            switch q.state {
            case .pending:
                ForEach(q.choices, id: \.self) { choice in Button(choice) { answer(choice) }.buttonStyle(.bordered).controlSize(.small) }
                HStack {
                    TextField("或者自己回答", text: $answerText).textFieldStyle(.roundedBorder).accessibilityIdentifier("remote.answer.field")
                    Button("发送") { answer(answerText) }.disabled(answerText.trimmingCharacters(in: .whitespaces).isEmpty).buttonStyle(.borderedProminent).controlSize(.small)
                }
            case .answered(let text): Label("你的回答：\(text)", systemImage: "checkmark").font(.footnote).foregroundStyle(.secondary)
            case .unanswered(let reason): Label(reason == "expired" ? "没有及时回答" : "任务已结束", systemImage: "clock").font(.footnote).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 2)
    }

    @ViewBuilder private var finishedSection: some View {
        switch transcript.phase {
        case .failed(let code, let message):
            Section { Label(code == "computer_foreground_required" ? RemoteDeviceCenter.failureText(code) : (message ?? RemoteDeviceCenter.failureText(code)), systemImage: code == "computer_foreground_required" ? "pause.circle" : "exclamationmark.triangle.fill").foregroundStyle(code == "computer_foreground_required" ? Color.secondary : Color.orange).font(.subheadline) }
        case .cancelled: Section { Label("任务已停止", systemImage: "stop.circle").foregroundStyle(.secondary).font(.subheadline) }
        default: EmptyView()
        }
        Section("继续追问") {
            HStack {
                TextField("接着说…", text: $followUp, axis: .vertical).lineLimit(1...4).accessibilityIdentifier("remote.followup.field")
                Button { sendFollowUp() } label: { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                    .disabled(followUp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).accessibilityLabel("发送")
            }
        }
    }

    // MARK: Actions

    private func sendGeneratedFollowup(_ text: String, key: String) async -> Bool {
        guard let info, transcript.isFinished else { return false }
        var options = RemoteDeviceCenter.TaskOptions()
        options.continuing = taskId
        options.idempotencyKey = key
        do {
            _ = try await center.submitTask(deviceId: deviceId, prompt: text, modelId: info.modelId, options: options)
            failure = nil; sentGeneratedFollowup = true
            return true
        } catch {
            failure = (error as? LocalizedError)?.errorDescription ?? "没能确认发送，请检查网络和任务列表后重试。"
            return false
        }
    }

    private func respond(_ approve: Bool, rest: Bool, approvalId: String) {
        Task { do { try await center.respondToApproval(taskId: taskId, approve: approve, forRestOfTask: rest, approvalId: approvalId); failure = nil } catch { failure = (error as? LocalizedError)?.errorDescription ?? "没能发送回答，请重试。" } }
    }
    private func answer(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        Task { do { try await center.answerQuestion(taskId: taskId, text: trimmed); answerText = ""; failure = nil } catch { failure = (error as? LocalizedError)?.errorDescription ?? "没能发送回答，请重试。" } }
    }
    private func sendFollowUp() {
        let text = followUp.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let info else { return }
        var options = RemoteDeviceCenter.TaskOptions(); options.continuing = taskId
        Task {
            do { _ = try await center.submitTask(deviceId: deviceId, prompt: text, modelId: info.modelId, options: options); followUp = ""; dismiss() }
            catch { failure = (error as? LocalizedError)?.errorDescription ?? "没能发送，请重试。" }
        }
    }

    // MARK: Vocabulary

    static func stateText(_ s: RemoteTaskState) -> String {
        switch s { case .queued: "排队中"; case .running: "正在执行"; case .awaitingApproval: "等你确认"; case .completed: "已完成"; case .failed: "没有完成"; case .cancelled: "已停止"; case .lost: "联系不上电脑" }
    }
    static func symbol(_ s: RemoteTaskState) -> String {
        switch s { case .queued: "clock"; case .running: "gearshape.2"; case .awaitingApproval: "hand.raised.fill"; case .completed: "checkmark.circle.fill"; case .failed: "exclamationmark.triangle.fill"; case .cancelled: "stop.circle"; case .lost: "wifi.exclamationmark" }
    }
    static func color(_ s: RemoteTaskState) -> Color {
        switch s { case .completed: .green; case .failed, .lost: .orange; case .awaitingApproval: .orange; case .running, .queued: .accentColor; case .cancelled: .secondary }
    }
    static func approvalText(_ s: RemoteTranscript.Approval.State) -> String {
        switch s { case .pending: "需要你确认"; case .approved: "你已允许"; case .declined: "你没有允许"; case .expired: "确认已过期，没有执行"; case .cancelled: "任务结束，没有执行" }
    }
}

/// Starts a task on a computer: what to do, in which folder, how much it may change on its own, with which of iTalk's models.
struct RemoteNewTaskView: View {
    let deviceId: String
    let started: (String) -> Void
    @Environment(RemoteDeviceCenter.self) private var center
    @Environment(MemoryCenter.self) private var memory
    @Environment(\.dismiss) private var dismiss
    @State private var prompt = ""
    @State private var folder: String?
    @State private var mode = "ask"
    @State private var model: String?
    @State private var submitting = false
    @State private var failure: String?
    @State private var choosingFolder = false
    @State private var choosingMemory = false
    @State private var sharedMemoryIDs: Set<UUID> = []

    private static let examples = [
        ("看看下载文件夹里最大的文件", "看看我的下载文件夹（~/Downloads）里最大的 10 个文件，列出名称和大小，不要改动任何东西。"),
        ("检查这台 Mac 的状态", "检查一下这台 Mac 现在的健康状况：电池、磁盘空间、内存和最占用 CPU 的程序，用几句话告诉我有没有问题。"),
        ("总结最近改过的文档", "找出我桌面和文稿文件夹里最近一周修改过的文档，各用一句话说它们是什么。"),
    ]

    private var device: RemoteDeviceInfo? { center.device(deviceId) }
    private var chosenModel: String? { model ?? device?.models.first(where: { $0.runtime == .local })?.id }
    private var ceiling: String { center.statuses[deviceId]?.limits.maxPermissionMode ?? "ask" }
    private var shareableMemories: [MemoryItem] { memory.isActive ? memory.items.filter { !$0.sensitive } : [] }
    private var selectedMemories: [MemoryItem] { shareableMemories.filter { sharedMemoryIDs.contains($0.id) } }
    private static let modes = ["readOnly", "ask", "acceptEdits", "auto"]
    private func allowed(_ m: String) -> Bool { (Self.modes.firstIndex(of: m) ?? 0) <= (Self.modes.firstIndex(of: ceiling) ?? 1) }

    var body: some View {
        Form {
            if let device, !device.state.isOnline {
                Section { Label(RemoteStatusText.connection(device.state), systemImage: "wifi.exclamationmark").foregroundStyle(.orange) }
                footer: { Text("电脑联系上之后才能开始任务；已经在电脑上跑的任务不受影响。") }
            }
            Section("想让电脑做什么") {
                TextField("例如：整理下载文件夹里的 PDF", text: $prompt, axis: .vertical).lineLimit(3...8).accessibilityIdentifier("remote.newtask.prompt")
                ForEach(Self.examples, id: \.0) { title, text in Button { prompt = text } label: { Label(title, systemImage: "text.badge.plus").font(.subheadline) } }
            }
            Section {
                Button { choosingFolder = true } label: { LabeledContent("工作文件夹", value: folder.map { ($0 as NSString).lastPathComponent } ?? "不指定") }.foregroundStyle(.primary)
                Picker("权限", selection: $mode) {
                    Text("只读：只看不改").tag("readOnly")
                    Text("逐项确认（推荐）").tag("ask")
                    if allowed("acceptEdits") { Text("自动修改工作文件夹内的文件").tag("acceptEdits") }
                }
                if let models = device?.models, !models.isEmpty {
                    Picker("模型", selection: Binding(get: { model ?? models.first(where: { $0.runtime == .local })?.id ?? "" }, set: { model = $0.isEmpty ? nil : $0 })) {
                        Text("请选择模型").tag("")
                        ForEach(models) { Text($0.name + ($0.supportsTools ? "" : " · 仅对话")).tag($0.id) }
                    }
                }
                Button { choosingMemory = true } label: {
                    LabeledContent("本次共享记忆", value: selectedMemories.isEmpty ? "未共享" : "已选择 \(selectedMemories.count) 条")
                }.disabled(shareableMemories.isEmpty)
                if !memory.isActive { Text("记忆已关闭，不能发送给电脑。").font(.caption).foregroundStyle(.secondary) }
                else if shareableMemories.isEmpty { Text("没有可共享的非敏感记忆。").font(.caption).foregroundStyle(.secondary) }
            } header: { Text("设置") } footer: { Text("改动文件或运行命令前，默认会在手机上问你。电脑的主人可以限制最高权限（现在最高：\(Self.modeName(ceiling))）。") }
            if let failure { Section { Text(failure).font(.footnote).foregroundStyle(.orange) } }
            Section {
                Button { submit() } label: { HStack { if submitting { ProgressView().controlSize(.small) }; Text("开始任务").bold() }.frame(maxWidth: .infinity) }
                    .disabled(submitting || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || device?.state.isOnline != true || !((device?.models ?? []).contains { $0.id == chosenModel })).accessibilityIdentifier("remote.newtask.start")
            }
        }
        .navigationTitle("新任务").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $choosingFolder) { NavigationStack { RemoteFolderPicker(deviceId: deviceId, chosen: $folder) } }
        .sheet(isPresented: $choosingMemory) {
            NavigationStack {
                List {
                    Section {
                        ForEach(shareableMemories) { item in
                            Button {
                                if sharedMemoryIDs.contains(item.id) { sharedMemoryIDs.remove(item.id) }
                                else if selectedMemories.count < 10 { sharedMemoryIDs.insert(item.id) }
                            } label: {
                                HStack(alignment: .top) {
                                    Text(item.text).foregroundStyle(.primary)
                                    Spacer()
                                    if sharedMemoryIDs.contains(item.id) { Image(systemName: "checkmark").foregroundStyle(.tint) }
                                }
                            }
                        }
                    } footer: {
                        Text("最多选择 10 条。仅本次任务主动发送到这台电脑；后续对话可能引用本次结果。若选择云端模型，内容还会发送给云端模型服务。电脑可能按任务保留期限保存这些内容。敏感记忆不会在这里显示。")
                    }
                }
                .navigationTitle("选择本次共享的记忆")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { choosingMemory = false } } }
            }
        }
    }

    private func submit() {
        submitting = true; failure = nil
        var options = RemoteDeviceCenter.TaskOptions(); options.workingFolder = folder; options.permissionMode = allowed(mode) ? mode : "ask"
        options.sharedMemory = selectedMemories.prefix(10).map(\.text)
        let chosen = chosenModel
        Task {
            do { let task = try await center.submitTask(deviceId: deviceId, prompt: prompt, modelId: chosen, options: options); started(task.id) }
            catch { failure = (error as? LocalizedError)?.errorDescription ?? "没能开始任务，请重试。" }
            submitting = false
        }
    }

    static func modeName(_ mode: String) -> String {
        switch mode { case "readOnly": "只读"; case "ask": "逐项确认"; case "acceptEdits": "自动修改工作文件夹"; case "auto": "自动"; default: mode }
    }
}

struct RemoteFolderPicker: View {
    let deviceId: String
    @Binding var chosen: String?
    @Environment(RemoteDeviceCenter.self) private var center
    @Environment(\.dismiss) private var dismiss
    @State private var listing: RemoteFolders?
    @State private var failure: String?

    var body: some View {
        List {
            if let listing {
                Section { Button { chosen = listing.path; dismiss() } label: { Label("使用这个文件夹：\((listing.path as NSString).lastPathComponent)", systemImage: "checkmark.circle") } }
                if let parent = listing.parent { Button { Task { await load(parent) } } label: { Label("上一级", systemImage: "arrow.up") } }
                ForEach(listing.folders, id: \.self) { name in Button { Task { await load((listing.path as NSString).appendingPathComponent(name)) } } label: { Label(name, systemImage: "folder") }.foregroundStyle(.primary) }
            } else if let failure { Text(failure).foregroundStyle(.orange) } else { ProgressView() }
            Section { Button("不指定文件夹") { chosen = nil; dismiss() } }
        }
        .navigationTitle("选择文件夹").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarLeading) { Button("取消") { dismiss() } } }
        .task { await load(chosen ?? "~") }
    }

    private func load(_ path: String) async {
        do { listing = try await center.folders(deviceId: deviceId, path: path); failure = nil }
        catch { failure = (error as? LocalizedError)?.errorDescription ?? "读取不到这台电脑上的文件夹。" }
    }
}
