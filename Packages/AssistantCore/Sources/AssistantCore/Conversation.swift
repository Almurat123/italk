import Foundation

public struct ImageAttachment: Identifiable, Sendable {
    public let id: UUID
    public let data: Data
    public init(id: UUID = UUID(), data: Data) { self.id = id; self.data = data }
}

/// A committed camera frame and optional preliminary device-side recognition of
/// exactly that frame. No video stream is sent to the reasoning provider.
public struct LiveVisualFrame: Sendable {
    public let image: ImageAttachment
    public let observation: String?
    public let observationReadyAt: TimeInterval?
    /// True only when the local VLM completed a reusable scene caption.
    /// Lightweight OCR/labels alone never substitute for native vision.
    public let semanticCached: Bool
    public let cameraGeneration: UUID?
    public let sceneSignature: [UInt8]
    public let capturedAt: TimeInterval?
    public let answeredQuestion: String?
    public init(image: ImageAttachment, observation: String?, observationReadyAt: TimeInterval? = nil, semanticCached: Bool = false, cameraGeneration: UUID? = nil, sceneSignature: [UInt8] = [], capturedAt: TimeInterval? = nil, answeredQuestion: String? = nil) {
        self.image = image; self.observation = observation; self.observationReadyAt = observationReadyAt
        self.semanticCached = semanticCached
        self.cameraGeneration = cameraGeneration; self.sceneSignature = sceneSignature; self.capturedAt = capturedAt; self.answeredQuestion = answeredQuestion
    }
}

public enum LiveVisualReusePolicy {
    /// Detail-sensitive requests should use the committed frame, not an
    /// older semantic summary. The model can also request that frame via
    /// its normal vision tool whenever the summary is insufficient.
    public static func asksAboutScene(_ question: String) -> Bool {
        let q = question.lowercased()
        return ["看到", "看见", "看一下", "看看", "看得到", "看清", "看不清", "看得清", "看出来", "看得出来", "能看出", "认出来", "是什么东西", "是什么物品", "画面", "镜头", "摄像头", "眼前", "手里", "我拿", "我穿", "你看", "我在干什么", "我在做什么", "我现在在干嘛", "我在干嘛", "我在干吗", "在干嘛", "在干吗", "在做啥", "在做什么", "在干什么", "在看什么", "现在干嘛", "屏幕上", "电脑上", "屏幕", "笔记本", "这是什么", "那是什么", "这是什么牌子", "什么牌子", "什么品牌", "哪个牌子", "你觉得这是", "这个东西", "这个瓶子", "瓶子", "字母", "上面写", "能认出", "认得", "这是啥", "这个是什么", "这个是", "这里是什么", "what is this", "what do you see", "can you see", "camera", "in the image", "look at", "what am i holding", "what am i doing", "what color", "how many", "describe this"].contains { q.contains($0) }
            || needsFreshDetail(q) && ["这", "那", "我", "画", "屏", "this", "that", "my "].contains { q.contains($0) }
    }

    // Only explicitly deictic follow-ups after a visual question. Avoid
    // treating ordinary chat or broad "why" questions as image requests.
    public static func isVisualFollowUp(_ question: String, previousQuestion: String?) -> Bool {
        isVisualFollowUp(question, recentQuestions: previousQuestion.map { [$0] } ?? [])
    }

    /// A chain of short visual references can inherit intent from the
    /// preceding visual question, but an intervening ordinary question
    /// ends the chain. The caller still needs a fresh committed camera frame.
    public static func isVisualFollowUp(_ question: String, recentQuestions: [String]) -> Bool {
        var visual = false
        for previous in recentQuestions.suffix(4) {
            visual = asksAboutScene(previous) || (visual && isDeicticVisualQuestion(previous))
        }
        return visual && isDeicticVisualQuestion(question)
    }

    private static func isDeicticVisualQuestion(_ question: String) -> Bool {
        let q = questionKey(question)
        return ["这呢", "那呢", "它呢", "这个呢", "那这个呢", "那这个", "那个呢", "那这个是什么", "现在呢", "那现在呢", "这样呢", "这又是什么", "还有什么", "还有呢", "那它呢", "这个怎么样", "那是什么颜色", "那是什么牌子", "那这是什么", "是什么", "是啥", "什么颜色", "什么色", "什么牌子", "什么品牌", "什么型号", "多少个", "几个", "什么字", "哪个颜色", "whataboutthis", "whataboutthat", "whatcolorisit", "whatcolor", "howmany"].contains(q)
    }

    /// Broad scene descriptions can use a matched generic caption.
    /// A focused question (e.g. identifying an object) should get a
    /// question-specific observation instead of relying on the cloud
    /// model to decide whether the caption covers the requested fact.
    public static func canAnswerFromGenericCaption(_ question: String) -> Bool {
        let key = questionKey(question)
        return ["你看到了什么", "你看到什么", "你能看到什么", "你能看见什么", "看到了什么", "看到什么", "画面里有什么", "画面中有什么", "描述一下画面", "描述画面", "描述一下场景", "whatdoyousee", "describethescene"].contains(key)
    }

    public static func needsFreshDetail(_ question: String) -> Bool {
        let normalized = question.lowercased()
        return ["文字", "字母", "牌子", "品牌", "读出", "写着", "识别字", "数字", "多少个", "几个", "颜色", "手势", "动作", "我在干嘛", "我在干吗", "在干嘛", "在做啥", "在做什么", "在干什么", "在看什么", "我在干什么", "我在做什么", "我现在在干嘛", "变化", "刚才", "移动", "位置", "左边", "右边", "上面", "下面", "清楚", "细节", "读一下", "读一读", "read ", "text", "number", "count", "color", "colour", "gesture", "what am i doing", "how many", "motion", "moving", "change", "position", "left", "right", "detail"].contains {
            normalized.contains($0)
        }
    }

    public static func questionKey(_ text: String) -> String {
        MandarinCompletion.words(text.lowercased())
    }

    // Only a small set of single-purpose object/color questions is
    // interchangeable. Never collapse questions about count, brands, text,
    // specific locations, or actions.
    public static func sameVisionQuestion(_ a: String, _ b: String) -> Bool {
        let aa = questionKey(a), bb = questionKey(b)
        if aa == bb { return true }
        let identity: Set<String> = ["这是什么", "这是啥", "这个是什么", "这个是啥", "这是什么东西", "这个是什么东西", "这是什么物体", "这是什么物品", "whatisthis"]
        let color: Set<String> = ["这是什么颜色", "这个是什么颜色", "什么颜色", "它是什么颜色", "它的颜色是什么", "这个物体是什么颜色", "whatcoloristhis", "whatcolorisit"]
        return (identity.contains(aa) && identity.contains(bb)) || (color.contains(aa) && color.contains(bb))
    }

    // A one-cell shift tolerates small handheld camera motion for general
    // descriptions, not exact reading/counting/position questions.
    public static func sameGeneralScene(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        if sameStableScene(a, b) { return true }
        guard a.count == 768, b.count == 768 else { return false }
        for dy in -1...1 {
            for dx in -1...1 {
                var sum = 0, changed = 0, count = 0
                for y in 1..<15 {
                    for x in 1..<15 {
                        for c in 0..<3 {
                            let d = abs(Int(a[(y * 16 + x) * 3 + c]) - Int(b[((y + dy) * 16 + x + dx) * 3 + c]))
                            sum += d; if d > 36 { changed += 1 }; count += 1
                        }
                    }
                }
                if Double(sum) / Double(count) <= 12 && Double(changed) / Double(count) <= 0.10 { return true }
            }
        }
        return false
    }

    /// More conservative scene match for a speculative semantic description:
    /// compare color samples, not only average brightness, and reject local changes.
    public static func sameStableScene(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard !a.isEmpty, a.count == b.count else { return false }
        let differences = zip(a, b).map { abs(Int($0.0) - Int($0.1)) }
        return Double(differences.reduce(0, +)) / Double(a.count) <= 9
            && Double(differences.filter { $0 > 30 }.count) / Double(a.count) <= 0.04
    }

    public static func canUseSemantic(capturedAt: TimeInterval, latestAt: TimeInterval, now: TimeInterval,
                                      signature: [UInt8], latestSignature: [UInt8]) -> Bool {
        // IT-1222 (SearchEvidence.swift): use the same limits for the preview
        // and the final frame. A slow caption must not answer a later scene.
        now >= latestAt && latestAt >= capturedAt && now - latestAt <= 0.75
            && now - capturedAt <= 5 && sameStableScene(signature, latestSignature)
    }

    /// Compare cheap luminance signatures as well as age; a new scene must
    /// never inherit the previous scene's observation.
    public static func canReuse(cachedAt: TimeInterval, latestAt: TimeInterval, now: TimeInterval,
                                cachedSignature: [UInt8], latestSignature: [UInt8]) -> Bool {
        guard now >= latestAt, latestAt >= cachedAt, now - cachedAt <= 1.6,
              latestAt - cachedAt <= 0.85, !cachedSignature.isEmpty,
              cachedSignature.count == latestSignature.count else { return false }
        return sameStableScene(cachedSignature, latestSignature)
    }
}

/// One visible step of an agent turn: loading a skill, running a tool, waiting for approval, or a permission problem.
/// Persistent: steps stay attached to their turn after the answer finishes and after relaunch.
public struct AgentStep: Identifiable, Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case skill, tool, approval, web }
    public enum State: String, Codable, Sendable { case running, succeeded, failed, needsPermission, awaitingApproval, declined, cancelled }
    public struct Fact: Codable, Sendable, Equatable { public var label: String; public var value: String
        public init(_ label: String, _ value: String) { self.label = label; self.value = value } }
    public struct Source: Codable, Sendable, Equatable, Identifiable { public var n: Int; public var title: String; public var url: String; public var snippet: String
        public var id: String { url }
        public init(n: Int, title: String, url: String, snippet: String = "") { self.n = n; self.title = title; self.url = url; self.snippet = snippet } }
    /// What the person can do about a failure.
    public enum Recovery: String, Codable, Sendable { case none, openSystemSettings, enableInITalk, retry }
    public var id: String                 // call id (or "skill-…")
    public var kind: Kind
    public var state: State
    public var title: String              // "查询日程", "搜索网页"
    public var detail: String             // what it is doing / the argument summary, one line
    public var summary: String            // result or failure, one line
    public var facts: [Fact]              // key figures for a native visualization (temperature, steps, ETA…)
    public var sources: [Source]
    public var recovery: Recovery
    public var permission: String?        // human label of the missing permission
    public var symbol: String
    public var startedAt: Date
    public var finishedAt: Date?
    public var recoveredBy: String? = nil
    public var foregroundDeferred: Bool? = nil
    public var hostJobID: String? = nil
    public var isHostJobPending: Bool { hostJobID != nil && (state == .running || state == .awaitingApproval) }

    // IT1225-TRACE (apps/iOS/RareAIComponents.swift). Intermediate results
    // stay attached to their call even when the answer has not arrived.
    public func belongsInHistoryOnly(hasReply: Bool) -> Bool {
        if kind == .skill || state != .succeeded { return true }
        let card = facts.first(where: { $0.label == "__card" })?.value
        // IT-1224-ORDER (AgentRuntime/ReplyLayout.swift). The original media
        // is its own deliverable. Dimensions and provider labels stay in history.
        if card == "memory_receipt" || card == "media_receipt" || card == "calculator" || card == "vision" { return true }
        return hasReply && card == "datetime"
    }

    public var isForegroundDeferred: Bool { state == .failed && foregroundDeferred == true && recoveredBy == nil }
    public init(id: String, kind: Kind, state: State, title: String, detail: String = "", summary: String = "", facts: [Fact] = [], sources: [Source] = [],
                recovery: Recovery = .none, permission: String? = nil, symbol: String = "gearshape", startedAt: Date = .now, finishedAt: Date? = nil, foregroundDeferred: Bool? = nil, hostJobID: String? = nil) {
        self.id = id; self.kind = kind; self.state = state; self.title = title; self.detail = detail; self.summary = summary; self.facts = facts
        self.sources = sources; self.recovery = recovery; self.permission = permission; self.symbol = symbol; self.startedAt = startedAt; self.finishedAt = finishedAt; self.foregroundDeferred = foregroundDeferred; self.hostJobID = hostJobID
    }

    /// Historical traces contain raw argument summaries; keep protocol IDs out
    /// of the compact UI without mutating stored execution records.
    private var legacyRemoteStep: Bool {
        title.hasPrefix("直接调用已配对电脑") || title.hasPrefix("直接操作已配对电脑") ||
        title.hasPrefix("查看已配对电脑与在线状态") || title.hasPrefix("查询本对话已提交电脑任务")
    }
    public var displayTitle: String {
        guard legacyRemoteStep else { return title }
        if title.hasPrefix("查看已配对电脑") { return "检查电脑连接" }
        if title.hasPrefix("查询本对话") { return "检查电脑任务进度" }
        if detail.contains("list_tools") || title.contains("list_t") { return "检查电脑可用功能" }
        if detail.contains("computer_screenshot") { return "截取电脑屏幕" }
        if detail.contains("list_directory") { return "查看电脑文件夹" }
        if detail.contains("read_file") { return "读取电脑文件" }
        return title.hasPrefix("直接操作") ? "操作电脑" : "调用电脑功能"
    }
    public var displayDetail: String {
        // Explicit approval descriptions remain available on the approval card.
        legacyRemoteStep && state != .awaitingApproval ? "" : detail
    }

    // IT1225-TRACE (apps/iOS/RareAIComponents.swift). Use the same visible
    // hint for both the label and the count of otherwise identical calls.
    public var runtimeHint: String {
        switch facts.first(where: { $0.label == "__card" })?.value {
        case "calculator": return facts.first(where: { $0.label == "expression" })?.value ?? displayDetail
        case "vision": return ""
        default:
            if kind == .skill || symbol == "eye" { return "" }
            return String(displayDetail.prefix(100).prefix { !$0.isNewline })
        }
    }

}

public struct ConversationTurn: Identifiable, Sendable {
    public enum State: Sendable, Equatable { case pending, complete, cancelled, failed }
    public let id: UUID
    public let question: String
    public let images: [ImageAttachment]
    public var answer: String = ""
    public var state: State = .pending
    public var failure: String?
    /// Live and persisted agent activity for this turn (skills, tools, approvals, sources).
    public var steps: [AgentStep] = []
    public let createdAt: Date
    public init(id: UUID, question: String, images: [ImageAttachment] = [], createdAt: Date = .now) {
        self.id = id; self.question = question; self.images = images; self.createdAt = createdAt
    }
}

public struct HoldToTalkInteraction: Sendable {
    public private(set) var active = false
    public private(set) var willCancel = false
    public init() {}
    public mutating func begin() { active = true; willCancel = false }
    public mutating func move(horizontal: Double, vertical: Double) {
        guard active else { return }
        willCancel = horizontal < -70 || vertical < -80
    }
    @discardableResult public mutating func end() -> Bool {
        let accept = active && !willCancel
        active = false; willCancel = false
        return accept
    }
}

public enum CaptureDelivery: Sendable, Equatable { case conversation, dictation }

public struct CaptureIntent: Sendable {
    public let delivery: CaptureDelivery
    public let held: Bool
    public private(set) var finishRequested = false
    public init(delivery: CaptureDelivery = .conversation, held: Bool = false) {
        self.delivery = delivery; self.held = held
    }
    public mutating func release() { finishRequested = true }
}

/// The model's own reasoning for one model step, exactly as streamed. Only exists for models that provide it.
public struct ReasoningBlock: Identifiable, Codable, Sendable, Equatable {
    public var id: String
    public var text: String
    public var finished: Bool
    public init(id: String, text: String, finished: Bool = false) { self.id = id; self.text = text; self.finished = finished }
}

/// Everything the agent did for one turn, in order: real model reasoning (when the model provides it) interleaved with execution
/// steps (skills, tools, confirmations, sources). While running it is shown live; when finished it collapses to one compact item
/// ("思考与执行 · 2分35秒") that expands to the full history. Persistent across relaunch.
public struct AgentTrace: Codable, Sendable, Equatable {
    public enum Item: Codable, Sendable, Equatable, Identifiable {
        case reasoning(ReasoningBlock)
        case step(AgentStep)
        public var id: String { switch self { case .reasoning(let r): "r-" + r.id; case .step(let s): "s-" + s.id } }
    }
    public enum State: String, Codable, Sendable { case running, paused, finished, cancelled, failed }
    public var items: [Item] = []
    /// Provisional response prose, separate from the model's actual reasoning and the final answer.
    public var draftText: String?
    /// First visible answer token of the current generation phase. Optional for historical traces.
    public var answerStartedAt: Date?
    /// Provisional narration belonging to the actual following tool call.
    /// Keep it at that position rather than moving it to the live text tail.
    public var toolNarrations: [String: String]?
    public var discardedDraftCount: Int?
    /// Independent of generation lifecycle; a finished response may explain an unfinished goal.
    public var goalStatus: String?
    public var state: State = .running
    public var startedAt: Date
    public var finishedAt: Date?
    /// Seconds of work so far (kept across relaunch so a resumed task does not count the time the app was gone).
    public var elapsed: TimeInterval = 0
    public init(startedAt: Date = .now) { self.startedAt = startedAt }

    public var reasoning: [ReasoningBlock] { items.compactMap { if case .reasoning(let r) = $0 { r } else { nil } } }
    public var steps: [AgentStep] { items.compactMap { if case .step(let s) = $0 { s } else { nil } } }
    /// Player is one live system entity per turn. Keep every receipt, render only the latest player.
    public var latestMusicCardStepID: String? {
        steps.last(where: { $0.state == .succeeded && $0.facts.contains { $0.label == "__card" && $0.value == "music" } })?.id
    }
    public var hasReasoning: Bool { reasoning.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }
    public var hasActivityHistory: Bool { !items.isEmpty || (discardedDraftCount ?? 0) > 0 }
    public var isEmpty: Bool { !hasActivityHistory && (draftText ?? "").isEmpty }
    public var isActive: Bool { state == .running }
    /// Content and reasoning are independent channels, even while a candidate is awaiting acceptance.
    public var hasLiveReasoning: Bool { isActive && reasoning.contains { !$0.finished } }
    public var isAnswerPhase: Bool { isActive && !hasLiveReasoning && (answerStartedAt != nil || !(draftText ?? "").isEmpty) }
    public var isPublishingAnswer: Bool {
        isAnswerPhase && draftText == nil
    }
    public var isWorking: Bool { isActive && !isPublishingAnswer }
    /// IT-1224-RUN. A mirrored final message may precede its last trace.
    /// A draft is never a committed reply, even when the draft has text.
    public func presentsAnswer(hasReply: Bool, completed: Bool) -> Bool {
        isPublishingAnswer || (hasReply && (completed || (isActive && !hasLiveReasoning && !steps.contains { $0.state == .running })))
    }
    public var activityItems: [Item] {
        items.filter {
            if case .reasoning(let r) = $0 { return r.text.contains { !$0.isWhitespace } }
            return true
        }
    }
    public struct ActivityRow: Identifiable, Sendable, Equatable {
        public var id: String { step.id }
        public let narration: String?
        public let step: AgentStep
        public let ordinal: Int
    }

    public enum ActivityScope: Sendable { case all, actions }

    public func activityRows(_ scope: ActivityScope = .all, protectedIDs: Set<String> = []) -> [ActivityRow] {
        struct Label: Hashable { let title: String; let hint: String }
        var rows: [ActivityRow] = []
        var counts: [Label: Int] = [:]
        for case .step(let step) in items {
            let label = Label(title: step.displayTitle, hint: step.runtimeHint)
            let ordinal = counts[label, default: 0] + 1
            counts[label] = ordinal
            let action = protectedIDs.contains(step.id) || step.state == .awaitingApproval
                || step.state == .needsPermission || step.isForegroundDeferred
            if scope == .actions && !action { continue }
            let text = toolNarrations?[step.id]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let narration = scope != .actions && text?.isEmpty == false ? text : nil
            rows.append(.init(narration: narration, step: step, ordinal: ordinal))
        }
        return rows
    }

    // IT-1224-TEXT. Older builds appended a tool description and an identical
    // outage to this exact two-call fallback. Match the entire persisted format,
    // never strip part of a free-form answer or rewrite a saved trace.
    public func legacyConnectionDisplay(for answer: String) -> (trace: AgentTrace, answer: String)? {
        let ending = "没有足够的真实执行凭证确认其余操作已完成。"
        guard state == .finished, answer.hasSuffix(ending) else { return nil }
        let calls = steps
        guard calls.count == 2, calls[0].state == .succeeded, calls[0].displayTitle == "检查电脑连接",
              calls[0].summary.hasPrefix("已配对电脑 "), calls[1].state == .failed,
              calls[1].recoveredBy == nil, !calls[1].isForegroundDeferred else { return nil }
        let reason = "Mac 原生控制服务未连接。打开 Mac 上的 iTalk Desktop（不要退出整个应用）。"
        guard answer == "\(reason)\n\n\(calls[0].summary)\n设备 ID 来自 remote_：\(reason)\n\n\(ending)" else { return nil }
        var display = self
        if goalStatus == "partial" { display.goalStatus = "incomplete" }
        if let index = items.lastIndex(where: { $0.id == Item.step(calls[1]).id }),
           calls[1].summary == reason {
            var failed = calls[1]
            failed.summary = "控制服务离线"
            display.items[index] = .step(failed)
        }
        return (display, reason)
    }

    public var requiresAction: Bool {
        steps.contains { step in
            step.state == .awaitingApproval || step.state == .needsPermission || step.isForegroundDeferred
        }
    }
    public var hasUnresolvedFailure: Bool {
        steps.contains { $0.state == .failed && $0.recoveredBy == nil && !$0.isForegroundDeferred }
    }
    /// IT1225-TRACE. A new prose stream may follow reasoning or a completed
    /// call. It remains provisional until the accepted answer replaces it.
    public var chatPreview: String? {
        // IT1225-STEPS. Public text can arrive while an earlier background job
        // remains open. Its receipt and the new prose have independent lifetimes.
        guard isAnswerPhase, !requiresAction else { return nil }
        return previewAnswer
    }
    public mutating func beginToolActivity(_ callID: String) {
        finishReasoning()
        beginWork()
        guard !steps.contains(where: { $0.id == callID }), let draft = draftText else { return }
        draftText = nil
        guard draft.contains(where: { !$0.isWhitespace }) else { return }
        if toolNarrations == nil { toolNarrations = [:] }
        toolNarrations?[callID] = draft
    }

    public var previewAnswer: String? {
        guard isActive, let draftText, !draftText.isEmpty else { return nil }
        return draftText
    }
    public mutating func finishReasoning() {
        for i in items.indices {
            if case .reasoning(var block) = items[i], !block.finished {
                block.finished = true; items[i] = .reasoning(block)
            }
        }
    }
    public mutating func beginAnswer(at time: Date) {
        finishReasoning()
        if answerStartedAt == nil { answerStartedAt = time }
    }
    public mutating func appendDraft(_ delta: String, at time: Date) {
        guard !delta.isEmpty else { return }
        beginAnswer(at: time)
        draftText = (draftText ?? "") + delta
    }
    public mutating func acceptAnswer(at time: Date) {
        beginAnswer(at: time)
        draftText = nil
    }
    public mutating func beginWork() { answerStartedAt = nil }
    public mutating func discardDraft() {
        if let draftText, !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            discardedDraftCount = (discardedDraftCount ?? 0) + 1
        }
        draftText = nil
        beginWork()
    }
    public var seconds: TimeInterval { finishedAt.map { max($0.timeIntervalSince(startedAt), elapsed) } ?? elapsed }

    /// Freeze the reasoning/execution duration when the answer starts; generation time is not thinking time.
    public var workSeconds: TimeInterval {
        answerStartedAt.map { max(0, $0.timeIntervalSince(startedAt)) } ?? seconds
    }

    /// "思考与执行 · 2分35秒": names only what really happened (reasoning only if the model provided it).
    public var summaryTitle: String {
        let what = hasReasoning ? (steps.contains { $0.kind != .skill } || !steps.isEmpty ? "思考与执行" : "思考") : "执行"
        return "\(what) · \(TraceDuration.text(workSeconds))"
    }
}

public enum TraceDuration {
    public static func text(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded())
        if s < 1 { return "不到1秒" }
        if s < 60 { return "\(s)秒" }
        return s % 60 == 0 ? "\(s / 60)分钟" : "\(s / 60)分\(s % 60)秒"
    }
}
