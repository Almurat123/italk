import SwiftUI
import AssistantCore
import AgentRuntime

// IT-1224-RUN (AssistantCore/Conversation.swift). The two clients share
// RuntimeActivityView. All calls and provider notes remain in chronological order.
struct AgentTraceView: View, Equatable {
    let trace: AgentTrace
    let turnId: UUID
    var isWritingAnswer: Bool = false
    var hasReply: Bool = false
    var placed: Set<ReplyAttachment> = []
    @Environment(RemoteDeviceCenter.self) private var remoteCenter: RemoteDeviceCenter?
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.trace == rhs.trace && lhs.turnId == rhs.turnId && lhs.isWritingAnswer == rhs.isWritingAnswer
            && lhs.hasReply == rhs.hasReply && lhs.placed == rhs.placed
    }
    private func needsAttention(_ remoteTasks: [RemoteTaskInfo]) -> Bool {
        (trace.requiresAction && (trace.isActive || Date.now.timeIntervalSince(trace.finishedAt ?? .now) < 600))
            // IT-1224-TRACE (RareAIComponents.swift). Only live tasks or a real
            // permission recovery require an open history after a remote failure.
            || remoteTasks.contains { task in
                task.state == .awaitingApproval || task.state == .lost || task.pendingApproval != nil ||
                (!task.state.isFinished && (!trace.isActive || remoteCenter?.transcript(for: task.id)?.permissionBlock != nil)) ||
                task.isForegroundDeferred || task.isInputOutcomeUnknown ||
                // IT-1225-FLOW (RareAIComponents.swift). A timed-out check has no pending grant.
                // Keep its retry inside the receipt, without pinning the whole finished turn.
                (task.state == .failed && remoteCenter?.computerFailureCode(for: task.id) != "computer_permission_check_unavailable"
                    && remoteCenter?.systemPermissionFailure(for: task.id) != nil)
            }
    }

    /// Succeeded tool steps that have dedicated native iOS app widget cards (Weather, Maps, Calendar, Health, Clock).
    /// Shown directly beneath the collapsed trace header once finished so rich widgets are never hidden away.
    private func promotedNativeCardSteps(_ remoteTasks: [RemoteTaskInfo]) -> [AgentStep] {
        let remoteCalls = Set(remoteTasks.compactMap { remoteCenter?.chatTaskCallIDs[$0.id] })
        let musicID = trace.latestMusicCardStepID
        let answered = hasReply || trace.isPublishingAnswer
        return trace.steps.filter { step in
            !placed.contains(.init(kind: .card, id: step.id)) &&
            !remoteCalls.contains(step.id) &&
            (!step.facts.contains { $0.label == "__card" && $0.value == "music" } || step.id == musicID)
                && !step.belongsInHistoryOnly(hasReply: answered)
                && NativeToolResultCard.supportsNativeCard(symbol: step.symbol, summary: step.summary, facts: step.facts)
        }
    }

    var body: some View {
        // IT1225-TRACE (RareAIComponents.swift). chatTasks sorts every device's
        // tasks. Read one snapshot for the header, the timeline and all cards.
        let remoteTasks = remoteCenter?.chatTasks(for: turnId) ?? []
        RuntimeActivityView(trace: trace, writing: isWritingAnswer, needsAttention: needsAttention(remoteTasks)) { scope, openCalls in
            TraceTimeline(trace: trace, remoteTasks: remoteTasks, remoteCenter: remoteCenter, scope: scope, openCalls: openCalls)
        } results: {
            let cards = promotedNativeCardSteps(remoteTasks)
            if !cards.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(cards) { step in
                        NativeToolResultCard(title: step.displayTitle, symbol: step.symbol, summary: step.summary, facts: step.facts)
                    }
                }.padding(.top, 4)
            }
        }
        .id(turnId)
        .accessibilityElement(children: .contain).accessibilityIdentifier("agent.trace")
    }
}

// IT-1224-TEXT (AssistantCore/Conversation.swift). Preserve task identity and
// keep pending computer approvals outside any group of completed calls.
struct TraceTimeline: View {
    let trace: AgentTrace
    var remoteTasks: [RemoteTaskInfo] = []
    var remoteCenter: RemoteDeviceCenter? = nil
    var scope: AgentTrace.ActivityScope = .all
    @Binding var openCalls: Set<String>

    private func task(for step: AgentStep) -> RemoteTaskInfo? {
        remoteTasks.first { remoteCenter?.chatTaskCallIDs[$0.id] == step.id }
    }
    private var unmatchedTasks: [RemoteTaskInfo] {
        let stepIDs = Set(trace.steps.map(\.id))
        return remoteTasks.filter { row in
            guard let id = remoteCenter?.chatTaskCallIDs[row.id] else { return true }
            return !stepIDs.contains(id)
        }
    }

    var body: some View {
        let protectedIDs = Set(remoteTasks.compactMap { task -> String? in
            guard task.state.isFinished, task.pendingApproval == nil, !task.isInputOutcomeUnknown,
                  !task.isForegroundDeferred, remoteCenter?.systemPermissionFailure(for: task.id) == nil else {
                return remoteCenter?.chatTaskCallIDs[task.id]
            }
            return nil
        })
        let musicID = trace.latestMusicCardStepID
        VStack(alignment: .leading, spacing: 8) {
            RuntimeTimeline(trace: trace, protectedIDs: protectedIDs, scope: scope, openCalls: $openCalls) { item in
                let step = item.step
                if let center = remoteCenter, let remote = task(for: step) {
                    RemoteChatTaskCard(task: remote, center: center, step: step, ordinal: item.ordinal)
                } else {
                    AgentStepRow(step: step, showMusicCard: musicID == nil || step.id == musicID,
                                 ordinal: item.ordinal, live: trace.isActive)
                }
            }
            // Old chats have no call-id association; preserve their original
            // submission order without inventing a mapping to an unrelated step.
            if let center = remoteCenter {
                ForEach(unmatchedTasks) { task in
                    RemoteChatTaskCard(task: task, center: center)
                }
            }
        }
    }
}



/// One tool, skill, web, approval or permission step.
struct AgentStepRow: View {
    let step: AgentStep
    var showMusicCard: Bool = true
    var ordinal = 1
    var live = true
    @State private var platform = AgentPlatform.shared
    @State private var failure: String?
    @State private var busy = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if step.isHostJobPending && step.state == .awaitingApproval {
                Text("等待电脑端确认").font(.subheadline.weight(.medium))
                RuntimeReceiptText(text: step.summary.isEmpty ? "请查看原电脑任务；不会重复提交。" : step.summary)
            } else if step.state == .awaitingApproval || step.state == .needsPermission {
                ActionCard(step: step, tint: step.state == .awaitingApproval ? .accentColor : .orange) { actions }
            } else {
                RuntimeToolResult(step: step, showMusicCard: showMusicCard, ordinal: ordinal, live: live)
                if step.recovery != .none, step.state != .succeeded || step.recovery == .enableInITalk || step.recovery == .openSystemSettings {
                    actions
                }
            }
            if let failure { Text(failure).font(.footnote).foregroundStyle(.red) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain).accessibilityIdentifier("agent.step.\(step.id)")
    }

    @ViewBuilder private var actions: some View {
        switch step.state {
        case .awaitingApproval:
            HStack(spacing: 8) {
                Button { decide(true) } label: { Text("允许一次").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).disabled(busy)
                    .accessibilityIdentifier("agent.approve.\(step.id)")
                if case let wider = platform.approvalScopes(forCall: step.id).filter({ $0 != .once }), !wider.isEmpty {
                    Menu {
                        Section("允许范围") { ForEach(wider, id: \.self) { scope in Button(scope.title) { decide(scope: scope) } } }
                    } label: { Text("范围").font(.subheadline) }
                        .buttonStyle(.bordered).buttonBorderShape(.capsule).disabled(busy).accessibilityLabel("更多允许方式")
                }
                Button { decide(false) } label: { Text("不允许").font(.subheadline).frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered).buttonBorderShape(.capsule).disabled(busy)
                    .accessibilityIdentifier("agent.decline.\(step.id)")
            }
            .controlSize(.regular)
        default:
            switch step.recovery {
            case .openSystemSettings:
                Button { openURL(URL(string: UIApplication.openSettingsURLString)!) } label: {
                    recoveryButton("前往系统设置")
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("agent.openSettings")
            case .enableInITalk:
                Button { platform.enableCapability(named: step.permission ?? "") } label: {
                    recoveryButton("在 iTalk 中开启「\(step.permission ?? "")」")
                }
                .buttonStyle(.plain)
            default: EmptyView()
            }
        }
    }

    private func recoveryButton(_ title: String) -> some View {
        Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.tint)
            .frame(minHeight: 44).contentShape(Rectangle())
    }

    private func decide(scope: ApprovalScope) {
        busy = true
        Task { failure = await platform.respond(toApproval: step.id, scope: scope); busy = false }
    }

    private func decide(_ approve: Bool) {
        busy = true
        Task {
            failure = await platform.respond(toApproval: step.id, approve: approve)
            busy = false
        }
    }
}

/// IT1225-TRACE (RareAIComponents.swift). Keep every character reviewable
/// without pushing both decision buttons below a long command.
struct ApprovalText: View {
    let text: String
    var monospaced = false
    @ScaledMetric(relativeTo: .footnote) private var limit: CGFloat = 124

    private var content: some View {
        Text(verbatim: text)
            .font(monospaced ? .footnote.monospaced() : .subheadline)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            VStack(alignment: .leading, spacing: 4) {
                ScrollView { content.padding(.trailing, 5) }
                    .scrollBounceBehavior(.basedOnSize)
                Text("上下滑动查看全文").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(maxHeight: limit)
        .padding(10)
        .background(ToolCardStyle.inset, in: RoundedRectangle(cornerRadius: 9))
    }
}

/// Approval and permission requests: the only bordered element in a trace, so the thing that needs the person stands out.
struct ActionCard<Actions: View>: View {
    let step: AgentStep
    let tint: Color
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(step.state == .awaitingApproval ? "需要你确认" : "需要权限").font(.caption.weight(.semibold)).foregroundStyle(tint)
                Text(step.displayTitle).font(.body.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            }
            if !step.displayDetail.isEmpty {
                ApprovalText(text: step.displayDetail)
            }
            if !step.summary.isEmpty {
                Text(step.summary).font(.subheadline).foregroundStyle(step.state == .needsPermission ? Color.orange : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            actions
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ToolCardStyle.surface, in: RoundedRectangle(cornerRadius: MarkdownStyle.corner, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: MarkdownStyle.corner, style: .continuous).strokeBorder(tint.opacity(0.45), lineWidth: 0.75) }
    }
}

// MARK: - Structured results

/// Key figures from a tool (weather, calendar, travel time, health…) with semantic color accents and clear metric tiles.
struct ResultFactsCard: View {
    let title: String
    let symbol: String
    let facts: [AgentStep.Fact]

    private var accent: Color {
        let s = symbol.lowercased()
        if s.contains("calendar") { return .red }
        if s.contains("sun") || s.contains("cloud") || s.contains("thermometer") || s.contains("wind") { return .cyan }
        if s.contains("map") || s.contains("tram") || s.contains("car") || s.contains("location") { return .blue }
        if s.contains("heart") || s.contains("figure") || s.contains("flame") { return .pink }
        if s.contains("clock") || s.contains("timer") || s.contains("alarm") { return .orange }
        if s.contains("checklist") || s.contains("checkmark") { return .green }
        return .accentColor
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(accent.opacity(0.16))
                        .frame(width: 24, height: 24)
                    Image(systemName: symbol)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)
                        .symbolRenderingMode(.hierarchical)
                }
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8, alignment: .leading)], alignment: .leading, spacing: 8) {
                ForEach(Array(facts.enumerated()), id: \.offset) { _, fact in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(fact.label)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text(fact.value)
                            .font(.headline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(uiColor: .systemBackground).opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                colors: [accent.opacity(0.10), MarkdownStyle.surface],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(accent.opacity(0.22), lineWidth: 0.75)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("result.facts")
    }
}

/// Website favicon with deterministic colorful domain-monogram fallback (works offline and in Mainland China).
struct SourceFavicon: View {
    let urlString: String
    var size: CGFloat = 20

    private var host: String {
        URL(string: urlString)?.host()?.replacingOccurrences(of: "www.", with: "") ?? ""
    }

    private var faviconURL: URL? { GenUIWebLink.favicon(urlString) }

    private var badgeColor: Color {
        let palette: [Color] = [.blue, .teal, .indigo, .orange, .green, .purple, .pink]
        let hash = host.utf8.reduce(0) { ($0 &* 31) &+ Int($1) }
        return palette[Int(UInt(bitPattern: hash) % UInt(palette.count))]
    }

    private var monogram: String {
        String(host.prefix(1)).uppercased().isEmpty ? "?" : String(host.prefix(1)).uppercased()
    }

    var body: some View {
        fallbackBadge
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay { Circle().strokeBorder(MarkdownStyle.hairline, lineWidth: 0.5) }
    }

    private var fallbackBadge: some View {
        ZStack {
            Circle().fill(badgeColor.opacity(0.18))
            Text(monogram)
                .font(.system(size: size * 0.52, weight: .bold))
                .foregroundStyle(badgeColor)
        }
    }
}

/// Numbered sources with website favicon, title and host. Opens the page in the browser.
struct SourceList: View {
    let sources: [AgentStep.Source]
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(sources.filter { MainlandNetworkPolicy.allows($0.url) }.enumerated()), id: \.element.id) { index, source in
                if index > 0 { Rectangle().fill(MarkdownStyle.hairline).frame(height: 0.5).padding(.leading, 40) }
                SourceRow(source: source)
            }
        }
        .background(MarkdownStyle.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityIdentifier("result.sources")
    }
}

struct SourceRow: View {
    let source: AgentStep.Source
    var body: some View {
        let url = URL(string: source.url)
        let host = url?.host()?.replacingOccurrences(of: "www.", with: "") ?? source.url
        Button { if let url { UIApplication.shared.open(url) } } label: {
            HStack(alignment: .top, spacing: 10) {
                SourceFavicon(urlString: source.url, size: 22)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(source.title.isEmpty ? host : source.title).font(.subheadline.weight(.medium)).foregroundStyle(.primary).lineLimit(2)
                    HStack(spacing: 4) {
                        Text("\(source.n)").font(.caption2.weight(.bold).monospacedDigit()).foregroundStyle(.tertiary)
                        Text("·").font(.caption2).foregroundStyle(.tertiary)
                        Text(host).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if !source.snippet.isEmpty { Text(source.snippet).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                }
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary).padding(.top, 3)
            }
            .padding(.horizontal, 10).padding(.vertical, 9).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(url == nil)
        .accessibilityLabel("\(source.n). \(source.title)，\(host)")
    }
}

/// "来源 · 3" pill under an answer; Rare UI capsule with overlapping favicon stack.
struct SourcesPill: View {
    let sources: [AgentStep.Source]
    @State private var showing = false
    var body: some View {
        Button { showing = true } label: {
            HStack(spacing: 6) {
                RareFaviconStack(sources: sources, maxCount: 3, size: 17)
                Text("来源 · \(sources.count)").font(.footnote.weight(.semibold)).foregroundStyle(RareUIStyle.slateInk)
            }
            .padding(.leading, 6).padding(.trailing, 11).frame(height: 30)
            .background(RareUIStyle.pillFill, in: Capsule())
            .overlay(Capsule().strokeBorder(RareUIStyle.cardStroke, lineWidth: 0.5))
        }
        .buttonStyle(.plain).accessibilityIdentifier("answer.sources")
        .sheet(isPresented: $showing) {
            NavigationStack {
                ScrollView { SourceList(sources: sources).padding(16) }
                    .navigationTitle("来源").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showing = false } } }
            }
            .presentationDetents([.medium, .large])
        }
    }
}

/// Text with a moving highlight for live work, as in Codex's "Thinking". Static under Reduce Motion.
struct ShimmerText: View {
    let text: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
            let phase = reduceMotion ? 0.5 : (context.date.timeIntervalSinceReferenceDate / 2.2).truncatingRemainder(dividingBy: 1)
            Text(text).font(.subheadline.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
                .overlay {
                    GeometryReader { geometry in
                        LinearGradient(colors: [.clear, .primary.opacity(0.8), .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: max(40, geometry.size.width * 0.5))
                            .offset(x: (geometry.size.width + 80) * phase - 60)
                    }
                    .mask { Text(text).font(.subheadline.weight(.medium)).lineLimit(1) }
                }
        }
    }
}
