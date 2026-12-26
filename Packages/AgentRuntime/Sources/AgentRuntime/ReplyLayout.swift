import Foundation

public struct ReplyAttachment: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case image, video, screenshot, card }
    public let kind: Kind
    public let id: String

    public init(kind: Kind, id: String) {
        self.kind = kind
        self.id = id
    }

    static func receipt(_ call: ToolCall, _ output: ToolOutput) -> Self? {
        let fields = output.value
        switch call.name {
        case "generate_image", "edit_image":
            guard let id = fields["image_id"]?.string, !id.isEmpty else { return nil }
            return Self(kind: .image, id: id)
        case "generate_video", "video_job_status":
            guard let id = fields["video_id"]?.string, !id.isEmpty else { return nil }
            return Self(kind: .video, id: id)
        default: break
        }
        if AgentRunner.isComputerInvocation(call) {
            let args = call.arguments["arguments"] ?? call.arguments
            guard args["vision_target"] == nil, call.arguments["vision_target"] == nil,
                  fields["attachment"]?["kind"]?.string == "screenshot" || fields["screenObservation"]?["taskId"]?.string != nil,
                  let id = output.externalId ?? fields["screenObservation"]?["taskId"]?.string ?? fields["jobId"]?.string,
                  !id.isEmpty else { return nil }
            return Self(kind: .screenshot, id: id)
        }
        // IT1225-TRACE (apps/iOS/RareAIComponents.swift). Inspection receipts
        // have a disclosure, not a model-addressable attachment in the reply.
        guard let facts = output.facts, !facts.isEmpty, output.sources?.isEmpty != false,
              !facts.contains(where: { $0.label == "__card" && ["memory_receipt","calculator","datetime","vision"].contains($0.value) })
        else { return nil }
        return Self(kind: .card, id: call.id)
    }

    var fence: String {
        let tag: String
        switch kind {
        case .image: tag = "italk-image"
        case .video: tag = "italk-video"
        case .card, .screenshot: tag = "italk-result"
        }
        let payload = JSONValue.object(["kind": .string(kind.rawValue), "id": .string(id)])
        return "```\(tag)\n\(payload.compactString)\n```"
    }

    static func read(_ block: GenUIFence.Block) -> Self? {
        let tag = block.language.split(whereSeparator: \.isWhitespace).first?.lowercased() ?? ""
        guard block.closed, ["italk-result","italk-image","italkimage","italk-video","italkvideo"].contains(tag),
              let value = JSONValue.parse(block.source), let id = value["id"]?.string, !id.isEmpty else { return nil }
        switch tag {
        case "italk-image","italkimage": return Self(kind: .image, id: id)
        case "italk-video","italkvideo":
            guard value["url"] == nil, value["path"] == nil, value["file"] == nil else { return nil }
            return Self(kind: .video, id: id)
        default:
            guard let kind = Kind(rawValue: value["kind"]?.string ?? ""), kind == .screenshot || kind == .card else { return nil }
            return Self(kind: kind, id: id)
        }
    }
}

/// The order in persisted Markdown is authoritative. Native documents remain
/// in Markdown to keep their existing state, sandbox and streaming semantics.
public struct ReplyLayout: Sendable {
    public enum Part: Sendable, Equatable {
        case markdown(String)
        case attachment(ReplyAttachment, source: String)
    }
    public let parts: [Part]
    public let placed: Set<ReplyAttachment>

    public init(_ answer: String) {
        guard (answer.contains("```") || answer.contains("~~~")) && answer.localizedCaseInsensitiveContains("italk") else {
            parts = answer.isEmpty ? [] : [.markdown(answer)]
            placed = []
            return
        }
        var chunks: [Part] = []
        var used = Set<ReplyAttachment>()
        var start = answer.startIndex
        func emitText(to end: String.Index) {
            let content = answer[start..<end].trimmingCharacters(in: .newlines)
            if !content.isEmpty { chunks.append(.markdown(content)) }
        }
        for block in GenUIFence.blocks(in: answer, includeCode: true) {
            guard let asset = ReplyAttachment.read(block) else { continue }
            emitText(to: block.range.lowerBound)
            if used.insert(asset).inserted { chunks.append(.attachment(asset, source: block.source)) }
            start = block.range.upperBound
        }
        emitText(to: answer.endIndex)
        parts = chunks
        placed = used
    }

    // IT1225-GENUI (Packages/AssistantCore/Sources/AssistantCore/Conversation.swift, IT1225-STEPS).
    // Match the outer transport before a single call. Otherwise progress after
    // a batch is either lost or resumed inside private call arguments.
    private static let streamDelimiters = [
        ("[[ui:", "]]"), ("[[saved:", "]]"), ("[[result:", "]]"),
        ("<tool_calls", "</tool_calls>"), ("<tool_call", "</tool_call>"),
        ("<function_calls", "</function_calls>"), ("<function_call", "</function_call>"),
        ("<think>", "</think>"), ("<thinking>", "</thinking>"),
        ("<reasoning>", "</reasoning>"), ("<analysis>", "</analysis>"),
        ("<|tool_calls_section_begin|>", "<|tool_calls_section_end|>"), ("<|tool", "<|tool_call_end|>")
    ]
    private static let longestDelimiter = streamDelimiters.map { $0.0.count }.max() ?? 0
    private static let hiddenLanguages: Set<String> = [
        "italk-result", "italk-image", "italkimage", "italk-video", "italkvideo",
        "tool_call", "tool_calls", "function_call", "function_calls", "think", "thinking", "analysis", "reasoning"
    ]

    public static func preview(_ text: String) -> String? { filteredDraft(text, inlineLayout: false) }

    // IT1225-ModelUI (apps/iOS/GenerativeUISkill.swift). Only the isolated
    // chat renderer can consume draft UI. Narration and speech stay text-only.
    public static func interfaceDraft(_ text: String) -> String? { filteredDraft(text, inlineLayout: true) }

    private static func filteredDraft(_ text: String, inlineLayout: Bool) -> String? {
        // IT1225-TRACE (apps/iOS/RareAIComponents.swift). Ordinary code can
        // stream. Omit control payloads, including split delimiters, then resume
        // as soon as prose follows them. Never resolve an attachment here.
        guard text.contains(where: { "[`~<".contains($0) }) else { return text }
        let source = text.replacingOccurrences(of: "\r\n", with: "\n")
        let blocks = source.contains("```") || source.contains("~~~")
            ? GenUIFence.blocks(in: source, includeCode: true) : []
        var visible = ""
        var cursor = source.startIndex
        var blockIndex = 0
        while cursor < source.endIndex {
            while blockIndex < blocks.count && blocks[blockIndex].range.lowerBound < cursor {
                blockIndex += 1
            }
            let block = blockIndex < blocks.count ? blocks[blockIndex] : nil
            if let block, block.range.lowerBound == cursor {
                let language = block.language.split(whereSeparator: \.isWhitespace).first?.lowercased() ?? ""
                if inlineLayout, block.kind != .code, source[block.range].contains("\n") {
                    visible += source[block.range]
                } else if block.kind == .code, !hiddenLanguages.contains(language),
                   block.closed || source[block.range].contains("\n") {
                    visible += source[block.range]
                }
                cursor = block.range.upperBound
                continue
            }
            let end = block?.range.lowerBound ?? source.endIndex
            let marker = source[cursor..<end].firstIndex { $0 == "[" || $0 == "<" } ?? end
            visible += source[cursor..<marker]
            cursor = marker
            guard cursor < end else { continue }
            let prefix = source[cursor...].prefix(longestDelimiter).lowercased()
            if let (open, close) = streamDelimiters.first(where: { prefix.hasPrefix($0.0) }) {
                let start = source.index(cursor, offsetBy: open.count)
                guard let finish = source.range(of: close, options: .caseInsensitive, range: start..<source.endIndex) else { break }
                cursor = finish.upperBound
            } else if streamDelimiters.contains(where: { $0.0.hasPrefix(prefix) }) {
                break
            } else {
                visible.append(source[cursor])
                cursor = source.index(after: cursor)
            }
        }
        if visible.hasSuffix("`") || visible.hasSuffix("~") {
            let lineStart = visible.lastIndex(of: "\n").map { visible.index(after: $0) } ?? visible.startIndex
            if ["`", "``", "~", "~~"].contains(visible[lineStart...].trimmingCharacters(in: .whitespaces)) {
                visible.removeSubrange(lineStart...)
            }
        }
        if visible == source { return text }
        while visible.last?.isWhitespace == true { visible.removeLast() }
        return visible.isEmpty ? nil : visible
    }

    public static func prose(_ source: String) -> String {
        var result = source
        if source.contains("```") || source.contains("~~~") {
            for block in GenUIFence.blocks(in: source, includeCode: true).reversed() {
                let tag = block.language.split(whereSeparator: \.isWhitespace).first?.lowercased() ?? ""
                if block.kind != .code || ["italk-result","italk-image","italkimage","italk-video","italkvideo"].contains(tag) {
                    result.removeSubrange(block.range)
                }
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static let uiInstruction = "按讲解顺序穿插文字和界面。可在正文需要展示的地方单独一行写 [[ui:1]]、[[ui:2]]，依次对应本次同时提交的第 1、2 个 present_ui。也可直接在相应段落间写 italk-ui、italk-html 或 italk-svg 围栏。"

    static func slots(_ run: RunSnapshot) -> [(String, ReplyAttachment)] {
        var seen = Set<ReplyAttachment>()
        return (run.taskProgress?.evidence ?? []).compactMap { item in
            guard item.succeeded, let asset = item.replyAttachment, seen.insert(asset).inserted else { return nil }
            return (item.tool, asset)
        }
    }

    static func instruction(_ run: RunSnapshot) -> String {
        let entries = slots(run).enumerated().map { index, pair in
            "[[result:\(index+1)]] \(pair.0) \(pair.1.kind.rawValue)"
        } + (run.pendingPresentations ?? []).indices.map { "[[saved:\($0+1)]] 已准备好的界面" }
        guard !entries.isEmpty else { return "" }
        return "\n本次实际结果按取得顺序如下。把要展示的图片、视频、截图或卡片标记原样单独放在对应讲解旁，按叙述顺序排列，每项一次。不要包在代码块里，不要输出 ID、路径或重复的媒体代码。仅按工具证据描述内容。\n" + entries.joined(separator: "\n")
    }

    /// Substitute complete standalone lines only. Never rescan a tool payload,
    /// source example, block quote, or a fenced document for more directives.
    public static func compose(_ answer: String, interfaces: [String] = [], saved: [String] = [],
                        results: [ReplyAttachment] = [], final: Bool = true) -> String {
        guard !interfaces.isEmpty || !saved.isEmpty || answer.contains("[[") || answer.localizedCaseInsensitiveContains("italk-result") else { return answer }
        let text = answer.replacingOccurrences(of: "\r\n", with: "\n")
        let blocks = GenUIFence.blocks(in: text, includeCode: true)
        let groups = ["ui": interfaces, "saved": saved, "result": results.map(\.fence)]
        // IT1225-GENUI. An explicit slot locates the document. A matching
        // inline fence is a mirror only once per proposal, never a reason to
        // merge independent interactive instances or revisions by ID.
        var output = [String]()
        var authored: [(Int, String)] = []
        var located = [String: Int]()
        var positions = Set<String>()
        func expand(_ fragment: Substring) -> String {
            guard fragment.contains("[[") else { return String(fragment) }
            return fragment.split(separator: "\n", omittingEmptySubsequences: false).map { line in
                let token = line.trimmingCharacters(in: .whitespaces)
                guard line.prefix(while: { $0 == " " }).count < 4, !line.hasPrefix("\t"),
                      token.hasPrefix("[["), token.hasSuffix("]]") else { return String(line) }
                let fields = token.dropFirst(2).dropLast(2).split(separator: ":", omittingEmptySubsequences: false)
                guard fields.count == 2, let candidates = groups[String(fields[0])], final || fields[0] == "ui",
                      fields[1].allSatisfy(\.isNumber) else { return String(line) }
                guard let n = Int(fields[1]), n > 0, n <= candidates.count else { return "" }
                guard positions.insert("\(fields[0]):\(n)").inserted else { return "" }
                let fence = candidates[n-1]
                if fields[0] != "result" { located[fence, default: 0] += 1 }
                return "\n" + fence + "\n"
            }.joined(separator: "\n")
        }
        var cursor = text.startIndex
        for block in blocks {
            output.append(expand(text[cursor..<block.range.lowerBound]))
            // A model cannot mint an internal screen or tool binding by writing JSON.
            if !final || block.language.split(whereSeparator: \.isWhitespace).first?.lowercased() != "italk-result" {
                if (!interfaces.isEmpty || !saved.isEmpty), block.kind == .card, block.closed,
                   let value = JSONValue.parse(block.source), let doc = GenUIWireProtocol.canonical(value) {
                    authored.append((output.count, GenUIWireProtocol.fence(doc)))
                } else if (!interfaces.isEmpty || !saved.isEmpty), block.closed,
                          block.kind == .web || block.kind == .svg,
                          let web = AuthoredWebDocument(source: block.source, svg: block.kind == .svg) {
                    authored.append((output.count, web.fence))
                }
                output.append(String(text[block.range]))
            }
            cursor = block.range.upperBound
        }
        output.append(expand(text[cursor...]))
        var unclaimed = [String: Int]()
        for (index, fence) in authored {
            if located[fence, default: 0] > 0 {
                located[fence, default: 0] -= 1
                output[index] = ""
            } else {
                unclaimed[fence, default: 0] += 1
            }
        }
        var trailing = ""
        for (name, documents) in [("saved", saved), ("ui", interfaces)] {
            for (index, fence) in documents.enumerated() where !positions.contains("\(name):\(index + 1)") {
                if unclaimed[fence, default: 0] > 0 {
                    unclaimed[fence, default: 0] -= 1
                } else {
                    trailing += "\n\n" + fence
                }
            }
        }
        let resolved = (output.joined() + trailing).trimmingCharacters(in: .newlines)
        if final, resolved.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "这条回复引用的内容暂时无法显示。"
        }
        return resolved
    }
}
