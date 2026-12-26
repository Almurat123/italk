import SwiftUI
import AppKit
import AssistantCore
import AgentRuntime

// The Mac uses the same Rare UI primitives as iOS. Only action routing is platform-specific.
struct DesktopRuntimeTimeline:View {
    let trace:AgentTrace
    let message:DesktopMessage
    @ObservedObject var store:DesktopStore
    var placed: Set<ReplyAttachment> = []
    // IT-1224-RUN (AssistantCore/Conversation.swift). Never render a provisional
    // tool note as a second chat reply, including mirrored phone conversations.
    private var pending: Bool {
        (trace.requiresAction && (trace.isActive || Date.now.timeIntervalSince(trace.finishedAt ?? .now) < 600))
            || store.approvals.contains { message.presentation?.taskLinks?.values.contains($0.taskID) ?? false }
    }
    var body: some View {
        RuntimeActivityView(trace: trace,
                            writing: trace.presentsAnswer(hasReply: !message.text.isEmpty, completed: message.state == "completed"),
                            needsAttention: pending) { scope, openCalls in
            // IT-1224-TEXT (AssistantCore/Conversation.swift). Live host
            // approvals always render directly even if the mirror is stale.
            let protectedIDs = Set(trace.steps.compactMap { step in stepApprovals(step).isEmpty ? nil : step.id })
            let musicID = trace.latestMusicCardStepID
            RuntimeTimeline(trace: trace, protectedIDs: protectedIDs, scope: scope, openCalls: openCalls) { item in
                let step = item.step
                DesktopTraceStep(step: step, ordinal: item.ordinal, live: trace.isActive, approvals: stepApprovals(step), store: store,
                                 showMusicCard: musicID == nil || step.id == musicID)
            }
        } results: {
            ForEach(trace.steps.filter { step in
                !placed.contains(.init(kind: .card, id: step.id))
                && !step.belongsInHistoryOnly(hasReply: !message.text.isEmpty || trace.isPublishingAnswer)
                && NativeToolResultCard.supportsNativeCard(symbol: step.symbol, summary: step.summary, facts: step.facts)
                && (!step.facts.contains { $0.label == "__card" && $0.value == "music" } || step.id == trace.latestMusicCardStepID)
            }) { step in DesktopStepResult(step: step).padding(.top, 4) }
        }
        .id(message.id)
        .accessibilityIdentifier("desktop.runtime.timeline")
    }
    private func stepApprovals(_ step:AgentStep)->[AgentApproval]{
        guard let task=step.hostJobID ?? message.presentation?.taskLinks?[step.id] else{return []}
        return store.approvals.filter{$0.taskID==task}
    }
}

private struct DesktopTraceStep:View{
    let step:AgentStep
    let ordinal:Int
    let live:Bool
    let approvals:[AgentApproval]
    @ObservedObject var store:DesktopStore
    let showMusicCard:Bool
    private var visibleStep: AgentStep {
        var copy = step
        copy.sources = step.sources.filter { MainlandNetworkPolicy.allows($0.url) }
        return copy
    }


    var body:some View{
        VStack(alignment:.leading,spacing:8){
            if step.state == .awaitingApproval || step.state == .needsPermission || !approvals.isEmpty{
                    VStack(alignment:.leading,spacing:10){
                        Text(step.state == .needsPermission ? "需要权限" : (step.isHostJobPending ? "等待原电脑任务确认" : "需要你确认")).font(.caption.weight(.semibold)).foregroundStyle(step.state == .needsPermission ? Color.orange:Color.accentColor)
                        Text(step.displayTitle).font(.body.weight(.semibold))
                        if !step.displayDetail.isEmpty{Text(step.displayDetail).font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled)}
                        if !step.summary.isEmpty{Text(step.summary).font(.subheadline).foregroundStyle(.secondary)}
                        ForEach(approvals){a in
                            if !a.summary.isEmpty{Text(a.summary).font(.subheadline).textSelection(.enabled)}
                            if !a.detail.isEmpty{DisclosureGroup("操作详情"){Text(a.detail).font(.caption.monospaced()).textSelection(.enabled)}}
                            HStack(spacing:8){
                                Button("允许一次"){Task{await store.resolve(a,allow:true)}}.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                                Button("不允许"){Task{await store.resolve(a,allow:false)}}.buttonStyle(.bordered).buttonBorderShape(.capsule)
                            }.controlSize(.regular)
                        }
                    }.padding(14).frame(maxWidth:.infinity,alignment:.leading)
                        .background(ToolCardStyle.surface,in:RoundedRectangle(cornerRadius:14))
                        .overlay{RoundedRectangle(cornerRadius:14).strokeBorder((step.state == .needsPermission ? Color.orange:Color.accentColor).opacity(0.45),lineWidth:0.75)}
            }else{
                // IT-1224-TRACE (RareAIComponents.swift). Share the iOS receipt layout.
                RuntimeToolResult(step: visibleStep, showMusicCard: showMusicCard, ordinal: ordinal, live: live)
            }
        }.accessibilityIdentifier("agent.step.\(step.id)")
    }
}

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
                    .background(Color(nsColor: .textBackgroundColor).opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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


struct DesktopStepResult:View{
    let step:AgentStep
    var body:some View{
        let facts=step.facts.filter{!$0.label.hasPrefix("__")}
        VStack(alignment:.leading,spacing:10){
            if step.state == .succeeded && step.kind != .skill && (!facts.isEmpty || NativeToolResultCard.supportsNativeCard(symbol:step.symbol,summary:step.summary,facts:step.facts)){
                NativeToolResultCard(title:step.displayTitle,symbol:step.symbol,summary:step.summary,facts:step.facts)
            }else{
                if !step.summary.isEmpty{Text(step.summary).font(.subheadline).foregroundStyle(step.state == .failed && step.recoveredBy == nil && !step.isForegroundDeferred ? Color.orange:.secondary).textSelection(.enabled)}
                if !facts.isEmpty{ResultFactsCard(title:step.displayTitle,symbol:step.symbol,facts:facts)}
            }
            if !step.sources.isEmpty{SourceList(sources:step.sources)}
        }
    }
}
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
        Button { if let url, MainlandNetworkPolicy.allows(url) { NSWorkspace.shared.open(url) } } label: {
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


struct DesktopSourcesPill:View{
    let sources:[AgentStep.Source]
    @State private var showing=false
    private var unique:[AgentStep.Source]{
        var seen=Set<String>()
        return sources.filter{MainlandNetworkPolicy.allows($0.url) && seen.insert($0.url).inserted}.sorted{$0.n<$1.n}
    }
    var body:some View{
        if !unique.isEmpty{
            Button{showing=true}label:{
                HStack(spacing:6){
                    RareFaviconStack(sources:unique,maxCount:3,size:17)
                    Text("来源 · \(unique.count)").font(.footnote.weight(.semibold)).foregroundStyle(RareUIStyle.slateInk)
                }.padding(.leading,6).padding(.trailing,11).frame(height:30)
                    .background(RareUIStyle.pillFill,in:Capsule()).overlay(Capsule().strokeBorder(RareUIStyle.cardStroke,lineWidth:0.5))
            }.buttonStyle(.plain).accessibilityIdentifier("answer.sources")
                .popover(isPresented:$showing){ScrollView{SourceList(sources:unique).padding(16)}.frame(width:420,height:400)}
        }
    }
}
