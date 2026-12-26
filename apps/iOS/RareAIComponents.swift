import AssistantCore
import AgentRuntime
import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

// MARK: - Rare UI Design Tokens (Adaptive Light / Dark)

enum RareUIStyle {
    /// Cool slate ink (#868593) used for status glyphs, secondary labels, and shimmer base.
    static let slateInk = Color(red: 134.0 / 255.0, green: 133.0 / 255.0, blue: 147.0 / 255.0)
    // IT-1224-TEXT (AssistantCore/Conversation.swift). Neutral metadata adapts
    // to the actual foreground in both light and dark appearances.
    static let processInk = Color.primary.opacity(0.62)
    /// Signature Rare UI pill & card fill: #F4F4F9 in light mode, #1C1C1C in dark mode.
    #if os(iOS)
    static let pillFill = Color(uiColor: UIColor {
        $0.userInterfaceStyle == .dark
            ? UIColor(red: 28.0 / 255.0, green: 28.0 / 255.0, blue: 28.0 / 255.0, alpha: 1)
            : UIColor(red: 244.0 / 255.0, green: 244.0 / 255.0, blue: 249.0 / 255.0, alpha: 1)
    })
    static let cardStroke = Color(uiColor: UIColor {
        $0.userInterfaceStyle == .dark
            ? UIColor(white: 1, alpha: 0.08)
            : UIColor(white: 0, alpha: 0.06)
    })
    #else
    static let pillFill = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 28/255, green: 28/255, blue: 28/255, alpha: 1)
            : NSColor(srgbRed: 244/255, green: 244/255, blue: 249/255, alpha: 1)
    })
    static let cardStroke = Color.primary.opacity(0.07)
    #endif
    #if os(iOS)
    static let badgeBackground = Color(uiColor: .systemBackground)
    #else
    static let badgeBackground = Color(nsColor: .textBackgroundColor)
    #endif
    static let errorRed = Color(red: 1.0, green: 59.0 / 255.0, blue: 48.0 / 255.0)
}

// Tool results are solid surfaces, not sheets of translucent glass.
// Keep the values explicit: grouped system backgrounds can resolve to white
// over the white chat canvas. The card must remain visible in either appearance.
#if os(iOS)
enum ToolCardStyle {
    static let surface = Color(uiColor: UIColor {
        $0.userInterfaceStyle == .dark ? UIColor(red: 0.125, green: 0.129, blue: 0.145, alpha: 1)
            : UIColor(red: 0.949, green: 0.957, blue: 0.973, alpha: 1)
    })
    static let inset = Color(uiColor: UIColor {
        $0.userInterfaceStyle == .dark ? UIColor(red: 0.17, green: 0.175, blue: 0.195, alpha: 1)
            : UIColor(white: 1, alpha: 1)
    })
    static let stroke = Color(uiColor: UIColor {
        $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.12)
            : UIColor(red: 0.82, green: 0.84, blue: 0.88, alpha: 1)
    })
    static let label = Color(uiColor: UIColor {
        $0.userInterfaceStyle == .dark ? UIColor(white: 0.72, alpha: 1)
            : UIColor(red: 0.32, green: 0.36, blue: 0.42, alpha: 1)
    })

    static func tint(_ color: UIColor) -> Color {
        Color(uiColor: UIColor { traits in
            let resolved = color.resolvedColor(with: traits)
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            guard resolved.getRed(&r, green: &g, blue: &b, alpha: &a) else { return resolved }
            let factor: CGFloat = traits.userInterfaceStyle == .dark ? 0.74 : 0.13
            return UIColor(red: r * 0.26 + factor, green: g * 0.26 + factor, blue: b * 0.26 + factor, alpha: 1)
        })
    }
}

#endif

// MARK: - Rare UI AIStatus (Hook-Driven Model State Indicator)

enum RareAIStatusKind: String, Equatable, Hashable {
    case thinking
    case researching
    case analyzing
    case writing
    case waiting
    case done
    case error

    var isActive: Bool {
        switch self {
        case .thinking, .researching, .analyzing, .writing: true
        case .waiting, .done, .error: false
        }
    }
}

struct RuntimeDisclosure<Title: View, Details: View>: View {
    @Binding var expanded: Bool
    let identifier: String
    var keepActionsVisible = false
    @ViewBuilder let title: () -> Title
    @ViewBuilder let details: () -> Details
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.24)) { expanded.toggle() }
            } label: {
                HStack(alignment: .center, spacing: 6) {
                    title().multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.primary.opacity(0.48))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        // IT1225-TRACE. ChatPresentedRow suppresses layout animation.
                        // Opt in only the glyph on a disclosure change.
                        .transaction(value: expanded) { transaction in
                            transaction.disablesAnimations = reduceMotion
                            transaction.animation = reduceMotion ? nil : .smooth(duration: 0.22)
                        }
                        .accessibilityHidden(true)
                }
                .font(.subheadline)
                .foregroundStyle(RareUIStyle.processInk)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "已展开" : "已收起")
            .accessibilityHint(expanded ? "收起内容" : "展开内容")
            .accessibilityIdentifier(identifier)
            if expanded || keepActionsVisible {
                VStack(alignment: .leading, spacing: 0) { details() }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: -6)))
            }
        }
        .clipped()
    }
}

struct RuntimeActivityView<History: View, Results: View>: View {
    let trace: AgentTrace
    let writing: Bool
    let needsAttention: Bool
    @ViewBuilder let history: (AgentTrace.ActivityScope, Binding<Set<String>>) -> History
    @ViewBuilder let results: () -> Results
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded: Bool? = nil
    @State private var openCalls: Set<String> = []

    private var working: Bool { trace.isWorking && !writing }
    private func isOpen(hasSteps: Bool) -> Bool {
        if let expanded { return expanded }
        // A reasoning-only trace still requires an explicit tap.
        return working && hasSteps
    }
    private func status(_ steps: [AgentStep]) -> (RareAIStatusKind, String, String?) {
        let count = steps.count
        let detail = count == 0 ? nil : "\(count) 项操作"
        if needsAttention {
            if let step = steps.last(where: { $0.state == .awaitingApproval }) { return (.waiting, "等待你确认", step.displayTitle) }
            if steps.contains(where: { $0.state == .needsPermission }) { return (.waiting, "需要处理权限", nil) }
            if steps.contains(where: \.isForegroundDeferred) { return (.waiting, "等待你继续 · 输入未派发", nil) }
        }
        // IT-1225-PULSE. Publishing text collapses the history, but the run is still live.
        if trace.isActive && writing && !needsAttention { return (.writing, "正在回复", detail) }
        if working {
            if let current = steps.last(where: { $0.state == .running }) {
                return current.kind == .web ? (.researching, "正在联网搜索", detail) : (.analyzing, "正在执行", detail)
            }
            if trace.hasLiveReasoning { return (.thinking, "正在思考", detail) }
            // Freeze elapsed work at the same boundary as the final label.
            // A subsequent tool call starts the activity clock again.
            if trace.isAnswerPhase {
                return (.writing, "正在起草回复", detail)
            }
            return (.analyzing, "正在处理", detail)
        }
        switch trace.state {
        case .failed: return (.error, "执行未完成", detail)
        case .paused: return (.waiting, "已暂停", detail)
        case .cancelled: return (.done, "已停止", detail)
        default: break
        }
        switch trace.goalStatus {
        case "partial": return (.waiting, "任务部分完成", detail)
        case "incomplete": return (.error, "任务未完成", detail)
        case "pending":
            if steps.contains(where: \.isForegroundDeferred) { return (.waiting, "等待你继续 · 输入未派发", nil) }
            if steps.contains(where: { $0.isHostJobPending && $0.state == .awaitingApproval }) { return (.waiting, "等待电脑端确认", nil) }
            return (.waiting, "已提交 · 等待实际结果", nil)
        case "unassessed": return (.waiting, "目标未确认", detail)
        default: break
        }
        if trace.hasUnresolvedFailure { return (.error, "有操作未完成", detail) }
        let duration = TraceDuration.text(trace.workSeconds)
        let label = count == 0 ? trace.summaryTitle : "已执行 \(count) 项操作 · \(duration)"
        return (.done, label, nil)
    }
    // IT-1224-FOLD. Actionable controls stay visible and never inherit
    // the disclosure state of an earlier non-actionable phase.
    private func statusLine(_ steps: [AgentStep]) -> some View {
        let info = status(steps)
        return RareAIStatusView(kind: info.0, label: info.1, detail: info.2,
                                startedAt: working && !trace.isAnswerPhase ? trace.startedAt : nil,
                                elapsed: working ? trace.elapsed : trace.workSeconds)
    }

    private func canFold(_ steps: [AgentStep]) -> Bool {
        if needsAttention && steps.count <= 1 { return false }
        return steps.contains { !needsAttention || !$0.keepsActionVisible }
            || (trace.discardedDraftCount ?? 0) > 0 || trace.hasReasoning
    }

    @ViewBuilder private func transcript(open: Bool, hasSteps: Bool) -> some View {
        history(open ? .all : .actions, $openCalls)
        if open, let count = trace.discardedDraftCount, count > 0 {
            Text("已重新检查 \(count) 次")
                .font(.caption).foregroundStyle(RareUIStyle.processInk).padding(.top, 6)
        }
        if open && trace.hasReasoning {
            let notes = trace.reasoning.filter { $0.text.contains { !$0.isWhitespace } }
            if !hasSteps && !needsAttention {
                RuntimeReasoningText(notes: notes)
            } else {
                RuntimeReasoningReader(notes: notes)
            }
        }
    }

    var body: some View {
        let steps = trace.steps
        let open = isOpen(hasSteps: !steps.isEmpty)
        VStack(alignment: .leading, spacing: 0) {
            if canFold(steps) {
                RuntimeDisclosure(expanded: Binding(get: { open }, set: { expanded = $0 }),
                                  identifier: "agent.trace.header", keepActionsVisible: needsAttention) {
                    statusLine(steps)
                } details: {
                    transcript(open: open, hasSteps: !steps.isEmpty)
                }
            } else {
                statusLine(steps).frame(minHeight: 36, alignment: .leading)
                if needsAttention { transcript(open: open, hasSteps: !steps.isEmpty) }
            }
            if !open && !needsAttention && !working { results() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: working) { _, _ in
            expanded = nil
            openCalls.removeAll()
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: working)
    }
}

/// Only confirmed pre-tool text belongs here. Model drafts and reasoning
/// remain separate even when the provider alternates channels every token.
private struct RuntimeParagraph: View {
    let text: String
    var body: some View {
        Text(verbatim: text)
            .font(.body)
            .foregroundStyle(.primary)
            .lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
            .accessibilityIdentifier("agent.trace.narration")
    }
}

private struct RuntimeReasoningText: View {
    let notes: [ReasoningBlock]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(notes) { note in
                Text(verbatim: note.text).lineSpacing(2).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        #if os(macOS)
        .font(.subheadline)
        #else
        .font(.footnote)
        #endif
        .foregroundStyle(RareUIStyle.processInk)
        .padding(12)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.bottom, 6)
    }
}

/// IT-1224-FOLD. One optional block for the whole turn, with no modal or per-step controls.
struct RuntimeReasoningReader: View {
    let notes: [ReasoningBlock]
    @State private var expanded = false

    var body: some View {
        RuntimeDisclosure(expanded: $expanded, identifier: "agent.reasoning") {
            Text("思考记录")
        } details: {
            RuntimeReasoningText(notes: notes).padding(.bottom, 8)
        }
    }
}

private extension AgentStep {
    var keepsActionVisible: Bool {
        state == .awaitingApproval || state == .needsPermission || isForegroundDeferred
    }
}

private extension EnvironmentValues {
    @Entry var traceCallExpansion: Binding<Bool>? = nil
}

struct RuntimeTimeline<Row: View>: View {
    let trace: AgentTrace
    let protectedIDs: Set<String>
    let scope: AgentTrace.ActivityScope
    @Binding var openCalls: Set<String>
    @ViewBuilder let row: (AgentTrace.ActivityRow) -> Row

    var body: some View {
        // IT1225-TRACE. A paired receipt can replace the local row mid-call.
        // Keep its disclosure by ID, including when newer calls arrive.
        VStack(alignment: .leading, spacing: 0) {
            ForEach(trace.activityRows(scope, protectedIDs: protectedIDs)) { item in
                if let narration = item.narration, let prose = ReplyLayout.preview(narration) {
                    RuntimeParagraph(text: prose)
                }
                row(item)
                    .environment(\.traceCallExpansion, Binding(
                        get: { openCalls.contains(item.id) },
                        set: { open in
                            if open { openCalls.insert(item.id) } else { openCalls.remove(item.id) }
                        }))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// IT1225-TRACE. Keep long output, source links and native results out of
/// the label. Status has a reserved slot even on narrow displays.
struct RuntimeCallDisclosure<Details: View>: View {
    let id: String
    let title: String
    var ordinal = 1
    var hint = ""
    let status: String
    var active = false
    @ViewBuilder let details: () -> Details
    @State private var expanded = false
    @Environment(\.traceCallExpansion) private var traceExpansion

    var body: some View {
        let name = ordinal > 1 ? "\(title) \(ordinal)" : title
        RuntimeDisclosure(expanded: traceExpansion ?? $expanded, identifier: "agent.call.\(id)") {
            HStack(spacing: 8) {
                // IT1225-TIMELINE. Lead with the safe command hint, keeping
                // the full action name for VoiceOver and unknown commands.
                if title == "执行电脑命令", !hint.isEmpty {
                    Text(verbatim: ordinal > 1 ? "\(hint) · \(ordinal)" : hint)
                        .font(.subheadline.monospaced())
                        .truncationMode(.middle).layoutPriority(1)
                } else {
                    Text(verbatim: name).layoutPriority(1)
                    if !hint.isEmpty && hint != title {
                        Text(verbatim: hint).font(.footnote)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 0)
                ActivityText(text: status, active: active)
                    .font(.footnote).layoutPriority(2)
            }
            .lineLimit(1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: [name, hint, status].filter { !$0.isEmpty }.joined(separator: "，")))
        } details: {
            VStack(alignment: .leading, spacing: 8) { details() }
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 10)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("agent.call.detail.\(id)")
        }
    }
}

/// Used for text returned by a tool or a paired host. Preserve line breaks
/// without interpreting host output as Markdown, hyperlinks or interface code.
struct RuntimeReceiptText: View {
    let text: String
    var monospaced = false

    var body: some View {
        Text(verbatim: text)
            .font(monospaced ? .footnote.monospaced() : .footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }
}

extension AgentStep {
    var runtimeTitle: String {
        if kind == .skill {
            return displayTitle.replacingOccurrences(of: "已加载技能：", with: "使用技能 · ")
                .replacingOccurrences(of: "查看技能：", with: "查看技能 · ")
        }
        return displayTitle
    }

    func runtimeStatus(live: Bool) -> String {
        if isForegroundDeferred { return "输入未派发" }
        if recoveredBy != nil { return "已恢复" }
        switch state {
        case .running: return isHostJobPending ? "等待结果" : (live ? "执行中" : "结果未确认")
        case .succeeded: return kind == .web && !sources.isEmpty ? "\(sources.count) 个来源" : "已完成"
        case .awaitingApproval: return "待确认"
        case .needsPermission: return "需要权限"
        case .declined: return "已拒绝"
        case .cancelled: return "已停止"
        case .failed: return "未完成"
        }
    }

    var runtimeDuration: String? {
        guard let end = finishedAt, state == .succeeded || state == .failed else { return nil }
        let seconds = end.timeIntervalSince(startedAt)
        return seconds >= 1 ? TraceDuration.text(seconds) : nil
    }
}

struct RuntimeToolResult: View {
    let step: AgentStep
    let showMusicCard: Bool
    let ordinal: Int
    let live: Bool

    private var hasCard: Bool {
        guard step.state == .succeeded, step.kind != .skill,
              showMusicCard || !step.facts.contains(where: { $0.label == "__card" && $0.value == "music" })
        else { return false }
        return step.facts.contains(where: { !$0.label.hasPrefix("__") })
            || NativeToolResultCard.supportsNativeCard(symbol: step.symbol, summary: step.summary, facts: step.facts)
    }

    var body: some View {
        let status = step.runtimeStatus(live: live)
        RuntimeCallDisclosure(id: step.id, title: step.runtimeTitle, ordinal: ordinal,
                              hint: step.runtimeHint, status: status, active: live && step.state == .running) {
            if !step.displayDetail.isEmpty && step.displayDetail != step.summary {
                RuntimeReceiptText(text: step.displayDetail)
            }
            if hasCard {
                NativeToolResultCard(title: step.displayTitle, symbol: step.symbol, summary: step.summary, facts: step.facts)
            } else if !step.summary.isEmpty {
                RuntimeReceiptText(text: step.summary, monospaced: step.summary.contains("\n"))
            } else if step.sources.isEmpty {
                RuntimeReceiptText(text: step.isHostJobPending ? "已提交到电脑，等待原任务返回结果。" : "\(step.runtimeTitle) · \(status)")
            }
            if !step.sources.isEmpty { RuntimeSources(sources: step.sources) }
            if let duration = step.runtimeDuration {
                Text("用时 \(duration)").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct ActivityText: View {
    let text: String
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.scenePhase) private var scene

    var body: some View {
        let label = Text(verbatim: text)
        if !active || reduced || scene != .active || contrast == .increased {
            label
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 24)) { tick in
                let progress = tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.65) / 2.65
                let x = progress * 1.96 - 0.48
                let breath = 0.5 - 0.5 * cos(progress * .pi * 2)
                // White only defines the alpha mask. Both passes inherit the same
                // foreground, including any dimming applied by the parent view.
                let sweep = LinearGradient(colors: [.clear, .white, .clear],
                    startPoint: UnitPoint(x: x - 0.42, y: 0.5), endPoint: UnitPoint(x: x + 0.42, y: 0.5))
                label.opacity(0.94 - 0.10 * breath)
                    .overlay {
                        label.mask(sweep)
                            .shadow(color: .primary.opacity(0.24 * breath), radius: 3)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
            }
            // Expose the whole sweep as one stable label, including during a timeline redraw.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: text))
            .accessibilityAddTraits(.isStaticText)
        }
    }
}

/// Shared by traced turns and the first tokens before a trace exists.
struct RareAIStatusView: View {
    let kind: RareAIStatusKind
    let label: String
    var detail: String? = nil
    var startedAt: Date? = nil
    var elapsed: TimeInterval? = nil

    @ViewBuilder private func statusText(_ seconds: Int? = nil) -> some View {
        let metadata = [detail, seconds.map { "\($0) 秒" }].compactMap { $0 }.joined(separator: " · ")
        if !kind.isActive || metadata.isEmpty {
            ActivityText(text: metadata.isEmpty ? label : label + " · " + metadata, active: kind.isActive)
        } else {
            // A ticking duration must neither move the highlight nor compete with the action.
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                ActivityText(text: label, active: true).layoutPriority(1)
                Text(verbatim: " · " + metadata)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: label + " · " + metadata))
        }
    }

    var body: some View {
        Group {
            if kind.isActive, let startedAt {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    statusText(max(0, Int(max(elapsed ?? 0, ctx.date.timeIntervalSince(startedAt)))))
                }
            } else {
                statusText()
            }
        }
        .font(.subheadline.monospacedDigit())
        .multilineTextAlignment(.leading)
        .foregroundStyle(RareUIStyle.processInk)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Source attribution on the final answer, outside the activity transcript.
struct RareFaviconStack: View {
    let sources: [AgentStep.Source]
    var maxCount: Int = 4
    var size: CGFloat = 18

    var body: some View {
        if !sources.isEmpty {
            HStack(spacing: -5) {
                ForEach(Array(sources.prefix(maxCount).enumerated()), id: \.element.id) { idx, src in
                    SourceFavicon(urlString: src.url, size: size)
                        .zIndex(Double(maxCount - idx))
                }
            }
        }
    }
}

/// The parent call is the only disclosure. Links remain actionable inside it.
private struct RuntimeSources: View {
    let sources: [AgentStep.Source]
    @State private var showAll = false

    var body: some View {
        let shown = showAll ? sources : Array(sources.prefix(4))
        ForEach(Array(shown.enumerated()), id: \.offset) { index, source in
            RuntimeSourceRow(source: source, index: index + 1)
        }
        if shown.count < sources.count {
            Button("查看其余 \(sources.count - shown.count) 个来源") { showAll = true }
                .font(.footnote).frame(minHeight: 44)
        }
    }
}

private struct RuntimeSourceRow: View {
    let source: AgentStep.Source
    let index: Int
    @Environment(\.openURL) private var openURL
    var body: some View {
        let url = URL(string: source.url)
        let host = url?.host()?.replacingOccurrences(of: "www.", with: "") ?? source.url
        Button {
            if let url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") { openURL(url) }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: "\(index). \(source.title.isEmpty ? host : source.title)")
                    .font(.subheadline)
                if !source.title.isEmpty {
                    Text(verbatim: host).font(.footnote).foregroundStyle(RareUIStyle.processInk)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("打开来源")
    }
}

// MARK: - Rare UI Streaming Caret & Block Sharpen Modifier

/// Breathing circular ink dot rendered at the live streaming frontier (matches Rare UI `StreamingResponse` caret).
struct RareStreamingCaret: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var breathing = false

    var body: some View {
        Circle()
            .fill(Color.primary.opacity(breathing ? 0.85 : 0.35))
            .frame(width: 7, height: 7)
            .scaleEffect(breathing ? 1.0 : 0.78)
            .onAppear {
                guard !reduceMotion else { breathing = true; return }
                withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) {
                    breathing = true
                }
            }
    }
}

/// Subtle blur-to-sharp entrance when a new streaming block mounts (matches Rare UI `Word` develop curve).
struct RareStreamingBlockEntrance: ViewModifier {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var developed = false

    func body(content: Content) -> some View {
        content
            .opacity(!active || developed || reduceMotion ? 1.0 : 0.0)
            .blur(radius: !active || developed || reduceMotion ? 0.0 : 3.5)
            .offset(y: !active || developed || reduceMotion ? 0 : 2)
            .onAppear {
                guard active && !reduceMotion else { developed = true; return }
                withAnimation(.timingCurve(0.2, 0.7, 0.3, 1.0, duration: 0.34)) {
                    developed = true
                }
            }
    }
}
