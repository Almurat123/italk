import SwiftUI
import AppKit
import WebKit
import AgentRuntime
import Observation

indirect enum MarkdownBlock: Equatable, Sendable {
    case heading(Int, String)
    case paragraph(String)
    case list(ordered: Bool, start: Int, items: [ListItem])
    case code(language: String, text: String, closed: Bool)
    case table(header: [String], alignments: [TableAlignment], rows: [[String]])
    case quote([MarkdownBlock])
    case math(String, closed: Bool)
    case rule
    case image(alt: String, url: URL)
    /// Model-generated interface (```italk-ui fence), rendered natively; see GenerativeUI.swift.
    case generatedUI(String, closed: Bool)
    /// Model-generated image (```italk-image fence), rendered with progressive blur reveal, lightbox, save & editor.
    case generatedImage(String, closed: Bool)
    /// Model-generated video (```italk-video fence), rendered with poster frame, native player, save & share.
    case generatedVideo(String, closed: Bool)
    /// Model-generated runnable web frontend or SVG artifact (```italk-html / ```italk-svg).
    case webArtifact(source: String, kind: WebArtifactKind, closed: Bool)

    enum WebArtifactKind: String, Equatable, Sendable { case web, svg }

    struct ListItem: Equatable, Sendable { var checked: Bool?; var blocks: [MarkdownBlock] }
    enum TableAlignment: Equatable, Sendable { case leading, center, trailing }

    var isGeneratedInterface: Bool {
        switch self {
        case .generatedUI, .generatedImage, .generatedVideo, .webArtifact: true
        default: false
        }
    }

    private final class Cached { let blocks: [MarkdownBlock]; init(_ b: [MarkdownBlock]) { blocks = b } }
    nonisolated(unsafe) private static let cache: NSCache<NSString, Cached> = { let c = NSCache<NSString, Cached>(); c.countLimit = 120; return c }()   // NSCache is thread-safe

    static func parse(_ source: String, cacheResult: Bool = true) -> [MarkdownBlock] {
        if let hit = cache.object(forKey: source as NSString) { return hit.blocks }
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n").map(expandTabs)
        let blocks = parseLines(lines, streaming: !cacheResult)
        // Partial token prefixes are rarely reused and used to evict completed
        // history from the cache every few seconds of streaming.
        if cacheResult { cache.setObject(Cached(blocks), forKey: source as NSString) }
        return blocks
    }

    private static func expandTabs(_ line: String) -> String {
        guard line.hasPrefix("\t") else { return line }
        let tabs = line.prefix { $0 == "\t" }.count
        return String(repeating: " ", count: tabs * 4) + line.dropFirst(tabs)
    }
    private static func indent(_ line: String) -> Int { line.prefix { $0 == " " }.count }
    private static func dedent(_ line: String, _ n: Int) -> String { String(line.dropFirst(min(n, indent(line)))) }

    static func parseLines(_ lines: [String], streaming: Bool = false) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var i = 0
        func flush() {
            let text = paragraph.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { blocks.append(.paragraph(text)) }
            paragraph = []
        }
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let lead = indent(line)

            // Fenced code (``` or ~~~), indented under its fence.
            if lead < 4, let fence = fenceMarker(trimmed) {
                flush()
                // The opening language may be split across token packets. Do not
                // mount a code view for `italk-u` only to replace it with GenUI.
                if streaming, i == lines.count - 1 { break }
                let language = String(trimmed.dropFirst(fence.count)).trimmingCharacters(in: .whitespaces).components(separatedBy: " ").first ?? ""
                var body: [String] = []; i += 1
                var closed = false
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    if t.hasPrefix(fence), t.allSatisfy({ $0 == fence.first }) { closed = true; i += 1; break }
                    body.append(dedent(lines[i], lead)); i += 1
                }
                if ["italk-ui", "italkui", "genui", "ui-json"].contains(language.lowercased()) {
                    blocks.append(.generatedUI(body.joined(separator: "\n"), closed: closed)); continue
                }
                if ["italk-image", "italkimage"].contains(language.lowercased()) {
                    blocks.append(.generatedImage(body.joined(separator: "\n"), closed: closed)); continue
                }
                if ["italk-video", "italkvideo"].contains(language.lowercased()) {
                    blocks.append(.generatedVideo(body.joined(separator: "\n"), closed: closed)); continue
                }
                if ["italk-html", "italk-web", "html-preview", "web-artifact", "artifact-html"].contains(language.lowercased()) {
                    blocks.append(.webArtifact(source: body.joined(separator: "\n"), kind: .web, closed: closed)); continue
                }
                // A whole HTML document is a runnable artifact even when a
                // model uses the standard html fence instead of italk-html.
                // Small HTML snippets remain ordinary source code.
                if ["html", "htm"].contains(language.lowercased()) {
                    let source = body.joined(separator: "\n")
                    if WebArtifactIntegrity.isFullHTMLDocument(source: source) {
                        blocks.append(.webArtifact(source: source, kind: .web, closed: closed)); continue
                    }
                }
                if ["italk-svg"].contains(language.lowercased()) {
                    blocks.append(.webArtifact(source: body.joined(separator: "\n"), kind: .svg, closed: closed)); continue
                }
                blocks.append(.code(language: language, text: body.joined(separator: "\n"), closed: closed)); continue
            }
            // Display math.
            if trimmed.hasPrefix("$$") || trimmed.hasPrefix("\\[") || trimmed.hasPrefix("\\begin{") {
                if let (math, closed, next) = displayMath(lines, from: i) {
                    flush(); blocks.append(.math(math, closed: closed)); i = next; continue
                }
            }
            if trimmed.isEmpty { flush(); i += 1; continue }
            // Setext headings.
            if !paragraph.isEmpty, lead < 4, !trimmed.isEmpty, trimmed.allSatisfy({ $0 == "=" }) || (trimmed.count >= 2 && trimmed.allSatisfy({ $0 == "-" })) {
                let text = paragraph.joined(separator: " ").trimmingCharacters(in: .whitespaces)
                paragraph = []
                blocks.append(.heading(trimmed.first == "=" ? 1 : 2, text)); i += 1; continue
            }
            if let heading = heading(trimmed), lead < 4 { flush(); blocks.append(heading); i += 1; continue }
            if isRule(trimmed), lead < 4 { flush(); blocks.append(.rule); i += 1; continue }
            if let image = image(trimmed) { flush(); blocks.append(image); i += 1; continue }
            // GFM table: a row with pipes followed by a delimiter row.
            if trimmed.contains("|"), i + 1 < lines.count, let alignments = tableRule(lines[i + 1]) {
                flush()
                let header = cells(trimmed)
                var rows: [[String]] = []; i += 2
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    guard !t.isEmpty, t.contains("|") else { break }
                    var row = cells(t)
                    if row.count < header.count { row += Array(repeating: "", count: header.count - row.count) }
                    rows.append(Array(row.prefix(max(header.count, 1)))); i += 1
                }
                let aligned = header.indices.map { $0 < alignments.count ? alignments[$0] : .leading }
                blocks.append(.table(header: header, alignments: aligned, rows: rows)); continue
            }
            // Blockquote (recursive).
            if trimmed.hasPrefix(">"), lead < 4 {
                flush()
                var quoted: [String] = []
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    if t.hasPrefix(">") {
                        var rest = String(t.dropFirst())
                        if rest.hasPrefix(" ") { rest.removeFirst() }
                        quoted.append(rest); i += 1
                    } else if !t.isEmpty, let last = quoted.last, !last.trimmingCharacters(in: .whitespaces).isEmpty, listMarker(lines[i]) == nil {
                        quoted.append(t); i += 1          // lazy continuation
                    } else { break }
                }
                blocks.append(.quote(parseLines(quoted, streaming: streaming))); continue
            }
            // Lists (recursive items).
            if let first = listMarker(line), lead < 4 {
                flush()
                var items: [ListItem] = []
                var current: [String] = [first.text]
                var contentIndent = first.contentIndent
                i += 1
                func finishItem() {
                    var itemLines = current
                    var checked: Bool?
                    if let head = itemLines.first {
                        if head.hasPrefix("[ ] ") || head == "[ ]" { checked = false; itemLines[0] = String(head.dropFirst(min(4, head.count))) }
                        else if head.lowercased().hasPrefix("[x] ") || head.lowercased() == "[x]" { checked = true; itemLines[0] = String(head.dropFirst(min(4, head.count))) }
                    }
                    items.append(ListItem(checked: checked, blocks: parseLines(itemLines, streaming: streaming)))
                }
                while i < lines.count {
                    let l = lines[i], t = l.trimmingCharacters(in: .whitespaces)
                    if t.isEmpty {
                        // A blank line continues the list only if the next content line is indented into the item or is a sibling.
                        var j = i + 1
                        while j < lines.count, lines[j].trimmingCharacters(in: .whitespaces).isEmpty { j += 1 }
                        guard j < lines.count else { i = j; break }
                        if indent(lines[j]) >= contentIndent { current.append(""); i += 1; continue }
                        if let m = listMarker(lines[j]), m.indent == first.indent, m.ordered == first.ordered { i += 1; continue }
                        break
                    }
                    if let m = listMarker(l), m.indent <= first.indent + 1, m.indent < contentIndent {
                        guard m.ordered == first.ordered else { break }
                        finishItem(); current = [m.text]; contentIndent = m.contentIndent; i += 1; continue
                    }
                    if indent(l) >= contentIndent || (listMarker(l) != nil && indent(l) > first.indent) {
                        current.append(dedent(l, contentIndent)); i += 1; continue
                    }
                    if let last = current.last, !last.trimmingCharacters(in: .whitespaces).isEmpty, !startsBlock(t) {
                        current.append(t); i += 1; continue          // lazy continuation of the item's paragraph
                    }
                    break
                }
                finishItem()
                blocks.append(.list(ordered: first.ordered, start: first.number, items: items)); continue
            }
            paragraph.append(line); i += 1
        }
        flush()
        return blocks
    }

    private static func startsBlock(_ t: String) -> Bool {
        fenceMarker(t) != nil || heading(t) != nil || t.hasPrefix(">") || t.hasPrefix("$$") || isRule(t)
    }

    private static func fenceMarker(_ t: String) -> String? {
        for f in ["```", "~~~"] where t.hasPrefix(f) { return String(t.prefix { $0 == f.first }) }
        return nil
    }

    private static func displayMath(_ lines: [String], from start: Int) -> (String, Bool, Int)? {
        let first = lines[start].trimmingCharacters(in: .whitespaces)
        let open: String, close: String
        if first.hasPrefix("$$") { open = "$$"; close = "$$" }
        else if first.hasPrefix("\\[") { open = "\\["; close = "\\]" }
        else if first.hasPrefix("\\begin{"), let end = first.range(of: "}") {
            let env = String(first[first.index(first.startIndex, offsetBy: 7)..<end.lowerBound])
            guard ["equation", "equation*", "align", "align*", "aligned", "gather", "gather*", "matrix", "pmatrix", "bmatrix", "cases", "split"].contains(env) else { return nil }
            var body: [String] = [], i = start
            while i < lines.count {
                body.append(lines[i])
                if lines[i].contains("\\end{\(env)}") { return (body.joined(separator: "\n"), true, i + 1) }
                i += 1
            }
            return (body.joined(separator: "\n"), false, i)
        } else { return nil }
        var rest = String(first.dropFirst(open.count))
        if let r = rest.range(of: close) {
            let tail = rest[r.upperBound...].trimmingCharacters(in: .whitespaces)
            guard tail.isEmpty else { return nil }          // "$$a$$ and more" stays a paragraph with inline math
            rest = String(rest[..<r.lowerBound])
            return (rest.trimmingCharacters(in: .whitespacesAndNewlines), true, start + 1)
        }
        var body = [rest], i = start + 1
        while i < lines.count {
            if let r = lines[i].range(of: close) {
                body.append(String(lines[i][..<r.lowerBound]))
                return (body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), true, i + 1)
            }
            body.append(lines[i]); i += 1
        }
        return (body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), false, i)
    }

    private static func image(_ line: String) -> MarkdownBlock? {
        guard line.hasPrefix("!["), line.hasSuffix(")"), let close = line.range(of: "]("),
              let url = URL(string: String(line[close.upperBound...].dropLast()).components(separatedBy: " ").first ?? ""),
              url.scheme == "https" else { return nil }
        return .image(alt: String(line[line.index(line.startIndex, offsetBy: 2)..<close.lowerBound]), url: url)
    }
    private static func heading(_ line: String) -> MarkdownBlock? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " || line.count == hashes else { return nil }
        var text = String(line.dropFirst(hashes)).trimmingCharacters(in: .whitespaces)
        while text.hasSuffix("#") { text.removeLast() }
        return .heading(hashes, text.trimmingCharacters(in: .whitespaces))
    }
    private static func isRule(_ t: String) -> Bool {
        let compact = t.replacingOccurrences(of: " ", with: "")
        guard compact.count >= 3, let c = compact.first, "-*_".contains(c) else { return false }
        return compact.allSatisfy { $0 == c }
    }
    private static func tableRule(_ line: String) -> [TableAlignment]? {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.contains("-"), t.allSatisfy({ "|-: ".contains($0) }), t.contains("|") || t.contains("---") else { return nil }
        let parts = cells(t)
        guard !parts.isEmpty, parts.allSatisfy({ $0.contains("-") }) else { return nil }
        return parts.map { p in
            let l = p.hasPrefix(":"), r = p.hasSuffix(":")
            return l && r ? .center : r ? .trailing : .leading
        }
    }
    private static func cells(_ line: String) -> [String] {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|") && !t.hasSuffix("\\|") { t.removeLast() }
        var out: [String] = [], cell = "", inCode = false, previous: Character = " "
        for c in t {
            if c == "`" { inCode.toggle() }
            if c == "|", !inCode, previous != "\\" { out.append(cell.trimmingCharacters(in: .whitespaces)); cell = "" }
            else { cell.append(c) }
            previous = c
        }
        out.append(cell.trimmingCharacters(in: .whitespaces))
        return out.map { $0.replacingOccurrences(of: "\\|", with: "|") }
    }

    struct Marker { var indent: Int; var ordered: Bool; var number: Int; var contentIndent: Int; var text: String }
    static func listMarker(_ line: String) -> Marker? {
        let lead = indent(line)
        let t = String(line.dropFirst(lead))
        if let first = t.first, "-*+•".contains(first) {
            let rest = t.dropFirst()
            guard rest.first == " " || rest.isEmpty else { return nil }
            if first != "•", isRule(t) { return nil }
            let spaces = rest.prefix { $0 == " " }.count
            return Marker(indent: lead, ordered: false, number: 1, contentIndent: lead + 1 + max(1, min(spaces, 4)), text: String(rest.dropFirst(spaces)))
        }
        let digits = t.prefix { $0.isNumber }
        guard !digits.isEmpty, digits.count < 10 else { return nil }
        let after = t.dropFirst(digits.count)
        guard let delim = after.first, delim == "." || delim == ")", after.dropFirst().first == " " || after.count == 1 else { return nil }
        let rest = after.dropFirst()
        let spaces = rest.prefix { $0 == " " }.count
        return Marker(indent: lead, ordered: true, number: Int(digits) ?? 1, contentIndent: lead + digits.count + 1 + max(1, min(spaces, 4)), text: String(rest.dropFirst(spaces)))
    }

    /// True when the text needs the block renderer; plain prose keeps the native selectable text view.
    static func needsBlocks(_ source: String) -> Bool {
        let signals = ["```", "~~~", "![", "](", "`", "**", "__", "$", "\\(", "\\[", "\\begin{", "\n#", "\n- ", "\n* ", "\n+ ", "\n> ", "|",
                       "\n1. ", "\n1) ", "\n---", "\n==="]
        if signals.contains(where: { source.contains($0) }) { return true }
        return ["#", "- ", "* ", "+ ", "> ", "1. "].contains { source.hasPrefix($0) }
    }

    // IT-1224-ORDER (ReplyLayout.swift). Copy and speech skip actual
    // attachments and native documents while preserving code examples.
    static func stripImageFences(_ source: String) -> String { ReplyLayout.prose(source) }
}

enum MarkdownInline {
    enum Segment: Equatable { case text(String), math(String) }

    /// Splits prose into text and inline math ($…$ or \(…\)). `$5 and $10` stays text: an opening $ must be followed, and a closing
    /// $ preceded, by non-space, and a closing $ must not be followed by a digit. Code spans are never scanned for math.
    static func segments(_ s: String) -> [Segment] {
        let chars = Array(s)
        var out: [Segment] = [], text = "", i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "`" {
                var j = i + 1
                while j < chars.count, chars[j] != "`" { j += 1 }
                text.append(contentsOf: chars[i...min(j, chars.count - 1)]); i = j + 1; continue
            }
            if c == "\\", i + 1 < chars.count, chars[i + 1] == "(" {
                if let end = find(chars, "\\)", from: i + 2) {
                    flush(&out, &text); out.append(.math(String(chars[(i + 2)..<end]))); i = end + 2; continue
                }
            }
            if c == "$", i + 1 < chars.count, chars[i + 1] != "$", chars[i + 1] != " ", (i == 0 || chars[i - 1] != "\\") {
                var j = i + 1
                while j < chars.count, chars[j] != "$", chars[j] != "\n" { j += 1 }
                if j < chars.count, chars[j] == "$", chars[j - 1] != " ", j > i + 1, !(j + 1 < chars.count && chars[j + 1].isNumber) {
                    flush(&out, &text); out.append(.math(String(chars[(i + 1)..<j]))); i = j + 1; continue
                }
            }
            if c == "$", i + 1 < chars.count, chars[i + 1] == "$", let end = find(chars, "$$", from: i + 2) {
                flush(&out, &text); out.append(.math(String(chars[(i + 2)..<end]))); i = end + 2; continue
            }
            text.append(c); i += 1
        }
        flush(&out, &text)
        return out
    }
    private static func flush(_ out: inout [Segment], _ text: inout String) { if !text.isEmpty { out.append(.text(text)); text = "" } }
    private static func find(_ chars: [Character], _ needle: String, from: Int) -> Int? {
        let n = Array(needle)
        var i = from
        while i + n.count <= chars.count {
            if Array(chars[i..<(i + n.count)]) == n { return i }
            i += 1
        }
        return nil
    }

    private final class Cached { let value: AttributedString; init(_ v: AttributedString) { value = v } }
    nonisolated(unsafe) private static let cache: NSCache<NSString, Cached> = { let c = NSCache<NSString, Cached>(); c.countLimit = 600; return c }()   // NSCache is thread-safe

    /// Only a complete standalone URL/link is promoted; keep mixed prose and code selectable.
    static func standaloneLink(_ source: String) -> (String, URL)? {
        let raw = source.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = GenUIWebLink.destination(raw) { return (url.host ?? raw, url) }
        guard let parsed = try? AttributedString(markdown: raw, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)),
              !parsed.characters.isEmpty, let first = parsed.runs.first?.link,
              parsed.runs.allSatisfy({ $0.link == first }),
              let url = GenUIWebLink.destination(first.absoluteString) else { return nil }
        return (String(parsed.characters), url)
    }

    /// Inline Markdown (emphasis, links, code, strikethrough) styled with the shared tokens.
    static func attributed(_ source: String, baseSize: CGFloat) -> AttributedString {
        let key = "\(baseSize)|\(source)" as NSString
        if let hit = cache.object(forKey: key) { return hit.value }
        let value = makeAttributed(source, baseSize: baseSize)
        cache.setObject(Cached(value), forKey: key)
        return value
    }

    private static func makeAttributed(_ source: String, baseSize: CGFloat) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        var result = (try? AttributedString(markdown: source, options: options)) ?? AttributedString(source)
        for run in result.runs {
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.code) {
                    result[run.range].font = .system(size: baseSize * 0.88, design: .monospaced)
                    result[run.range].backgroundColor = MarkdownStyle.inlineCode
                }
                if intent.contains(.stronglyEmphasized) { result[run.range].font = .system(size: baseSize, weight: .semibold) }
            }
            if let link = run.link {
                if MainlandNetworkPolicy.allows(link) {
                    result[run.range].foregroundColor = MarkdownStyle.link
                    result[run.range].underlineStyle = nil
                } else {
                    result[run.range].link = nil
                }
            }
        }
        return result
    }

    /// Prose with inline math typeset as images that sit on the text baseline, so wrapping and selection stay native.
    @MainActor static func text(_ source: String, baseSize: CGFloat, color: NSColor) -> Text {
        let parts = segments(source)
        if parts.count == 1, case .text(let t) = parts[0] { return Text(attributed(t, baseSize: baseSize)) }
        var result = Text("")
        for part in parts {
            switch part {
            case .text(let t): result = result + Text(attributed(t, baseSize: baseSize))
            case .math(let m):
                if let rendered = MathRenderer.render(m, display: false, fontSize: baseSize, color: color) {
                    result = result + Text(Image(nsImage: rendered.image)).baselineOffset(-rendered.descent)
                } else {
                    result = result + Text(m).font(.system(size: baseSize * 0.88, design: .monospaced)).foregroundColor(.secondary)
                }
            }
        }
        return result
    }
}


@MainActor final class ChatLayoutCommitGate {
    private(set) var isScrolling = false
    private var pending: [UUID: @MainActor () -> Void] = [:]
    private var order: [UUID] = []

    func publish(owner: UUID, _ commit: @escaping @MainActor () -> Void) {
        guard isScrolling else { commit(); return }
        if pending[owner] == nil { order.append(owner) }
        pending[owner] = commit
    }

    func setScrolling(_ scrolling: Bool) {
        guard scrolling != isScrolling else { return }
        isScrolling = scrolling
        guard !scrolling else { return }
        let commits = order.compactMap { pending[$0] }
        pending.removeAll(); order.removeAll()
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { commits.forEach { $0() } }
    }

    func cancel(owner: UUID) { pending[owner] = nil; order.removeAll { $0 == owner } }
    func reset() { pending.removeAll(); order.removeAll(); isScrolling = false }
}

private struct ChatLayoutCommitGateKey: EnvironmentKey {
    static let defaultValue: ChatLayoutCommitGate? = nil
}
extension EnvironmentValues {
    var chatLayoutCommitGate: ChatLayoutCommitGate? {
        get { self[ChatLayoutCommitGateKey.self] }
        set { self[ChatLayoutCommitGateKey.self] = newValue }
    }
}

private struct MarkdownRenderRequest: Equatable, Sendable {
    let text: String
    let streaming: Bool
}

@MainActor @Observable private final class MarkdownRenderState {
    struct Snapshot {
        let request: MarkdownRenderRequest
        let blocks: [MarkdownBlock]
    }
    private(set) var snapshot: Snapshot?
    @ObservationIgnored private var pending: MarkdownRenderRequest?
    @ObservationIgnored private var requested: MarkdownRenderRequest?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private let owner = UUID()

    func enqueue(_ request: MarkdownRenderRequest, gate: ChatLayoutCommitGate?) {
        guard requested != request else { return }
        requested = request; pending = request
        guard worker == nil else { return }
        worker = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled {
                guard let next = self.pending else { self.worker = nil; return }
                self.pending = nil
                let blocks = await Task.detached(priority: .userInitiated) {
                    MarkdownBlock.parse(next.text, cacheResult: !next.streaming)
                }.value
                guard !Task.isCancelled else { return }
                // Do not commit a stale partial result over an already queued final result.
                if self.pending?.streaming != false || !next.streaming {
                    let commit: @MainActor () -> Void = { [weak self] in
                        guard let self else { return }
                        if self.snapshot?.blocks != blocks || self.snapshot?.request.streaming != next.streaming {
                            self.snapshot = Snapshot(request: next, blocks: blocks)
                        }
                    }
                    if let gate { gate.publish(owner: self.owner, commit) } else { commit() }
                }
            }
        }
    }

    func suspend(gate: ChatLayoutCommitGate?) {
        gate?.cancel(owner: owner)
        worker?.cancel(); worker = nil; pending = nil; requested = nil
    }
}

struct DesktopMarkdownAnswer:View,Equatable {
    let text:String
    let streaming:Bool
    var secondary=false
    var renderGeneratedUI=true
    var provisional=false
    @State private var renderer=MarkdownRenderState()
    @Environment(\.chatLayoutCommitGate) private var layoutGate
    @Environment(\.openURL) private var openURL
    nonisolated static func ==(a:Self,b:Self)->Bool{a.text==b.text && a.streaming==b.streaming && a.secondary==b.secondary && a.renderGeneratedUI==b.renderGeneratedUI && a.provisional==b.provisional}
    private var request:MarkdownRenderRequest{.init(text:text,streaming:streaming)}
    static func safeInline(_ source:String)->String{
        var s=source
        if s.filter({$0 == "`"}).count % 2 == 1{s += "`"}
        if (s.components(separatedBy:"**").count-1)%2==1 && !s.hasSuffix("*"){s += "**"}
        return s
    }
    var body:some View {
        let snapshot=renderer.snapshot
        let blocks=snapshot?.blocks ?? (streaming ? [] : MarkdownBlock.parse(text))
        let live=snapshot?.request.streaming ?? streaming
        VStack(alignment:.leading,spacing:MarkdownStyle.blockSpacing){
            ForEach(Array(blocks.enumerated()),id:\.offset){i,b in
                DesktopMarkdownBlock(block:b,secondary:secondary,streaming:live && i==blocks.count-1,isFirst:i==0,renderGeneratedUI:renderGeneratedUI,provisional:provisional).equatable()
                    .modifier(RareStreamingBlockEntrance(active:live && i==blocks.count-1 && !b.isGeneratedInterface))
            }
            if live && !secondary && !blocks.isEmpty{RareStreamingCaret().padding(.top,-6).transition(.opacity.combined(with:.scale(scale:0.6)))}
        }.frame(maxWidth:.infinity,alignment:.leading)
        .allowsHitTesting(!provisional)
        .environment(\.openURL,provisional ? OpenURLAction{_ in .discarded}:openURL)
        .onAppear{renderer.enqueue(request,gate:layoutGate)}
        .onChange(of:request){_,next in renderer.enqueue(next,gate:layoutGate)}
        .onDisappear{renderer.suspend(gate:layoutGate)}
    }
}
private struct DesktopMarkdownBlock:View,Equatable{
    nonisolated static func ==(a:Self,b:Self)->Bool{a.block==b.block && a.secondary==b.secondary && a.streaming==b.streaming && a.isFirst==b.isFirst && a.renderGeneratedUI==b.renderGeneratedUI && a.provisional==b.provisional && a.depth==b.depth}
    let block:MarkdownBlock
    var secondary=false
    var streaming=false
    var isFirst=false
    var renderGeneratedUI=true
    var provisional=false
    var depth=0
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.genUINamespace) private var namespace
    private let bodySize:CGFloat=17
    private var textColor:NSColor{colorScheme == .dark ? (secondary ? NSColor(white:0.68,alpha:1):.white):(secondary ? NSColor(white:0.36,alpha:1):.black)}
    private func inline(_ s:String,size:CGFloat=17)->Text{
        let value=streaming ? DesktopMarkdownAnswer.safeInline(s):s
        return MarkdownInline.text(value,baseSize:size,color:textColor).font(.system(size:size))
    }
    @ViewBuilder var body:some View{
        switch block{
        case .heading(let level,let s):
            inline(s,size:bodySize*(level==1 ? 1.35:level==2 ? 1.2:level==3 ? 1.08:1)).fontWeight(.semibold)
                .foregroundStyle(secondary ? .secondary:.primary).lineSpacing(3).fixedSize(horizontal:false,vertical:true).padding(.top,isFirst ? 0:level<=2 ? 10:4).accessibilityAddTraits(.isHeader).textSelection(.enabled)
        case .paragraph(let s):
            inline(s).foregroundStyle(secondary ? .secondary:.primary).lineSpacing(MarkdownStyle.lineSpacing).fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled)
        case .list(let ordered,let start,let items):
            VStack(alignment:.leading,spacing:MarkdownStyle.listSpacing+2){ForEach(Array(items.enumerated()),id:\.offset){i,item in
                HStack(alignment:.firstTextBaseline,spacing:6){
                    if let checked=item.checked{
                        Image(systemName:checked ? "checkmark.square.fill":"square").font(.system(size:bodySize*0.9)).foregroundStyle(checked ? Color.accentColor:.secondary).frame(width:22,alignment:.leading)
                    }else if ordered{Text("\(i+start).").font(.system(size:bodySize).monospacedDigit()).foregroundStyle(.secondary).frame(minWidth:22,alignment:.trailing)}
                    else{Text(depth==0 ? "•":depth==1 ? "◦":"▪").font(.system(size:bodySize,weight:.bold)).foregroundStyle(.secondary).frame(width:16,alignment:.center)}
                    VStack(alignment:.leading,spacing:8){ForEach(Array(item.blocks.enumerated()),id:\.offset){_,b in DesktopMarkdownBlock(block:b,secondary:secondary || item.checked==true,streaming:streaming,isFirst:true,renderGeneratedUI:renderGeneratedUI,provisional:provisional,depth:depth+1).equatable()}}
                }
            }}
        case .code(let lang,let s,let closed):DesktopCodeCard(language:lang,code:s,closed:closed,streaming:streaming)
        case .table(let header,let alignments,let rows):
            TableBlockView(header:header,alignments:alignments,rows:rows,bodySize:bodySize,color:secondary ? .secondaryLabelColor:.labelColor)
        case .quote(let b):
            VStack(alignment:.leading,spacing:10){ForEach(Array(b.enumerated()),id:\.offset){_,v in DesktopMarkdownBlock(block:v,secondary:true,streaming:streaming,isFirst:true,renderGeneratedUI:renderGeneratedUI,provisional:provisional,depth:depth+1).equatable()}}
                .padding(.leading,14).overlay(alignment:.leading){Rectangle().fill(Color.secondary.opacity(0.28)).frame(width:2)}
        case .math(let s,let closed):MathBlockView(latex:s,closed:closed)
        case .rule:Rectangle().fill(MarkdownStyle.hairline).frame(height:0.5).padding(.vertical,8)
        case .image(let alt,let url):
            if provisional{deferredArtifact("图片")}else if renderGeneratedUI{AnswerImage(alt:alt,url:url)}else{Text(alt.isEmpty ? url.absoluteString:alt).foregroundStyle(.secondary)}
        case .generatedUI(let source,let closed):
            if provisional{deferredArtifact("交互界面")}else if renderGeneratedUI{GenUIBlockView(source:source,closed:closed || !streaming)}
            else{DesktopCodeCard(language:"italk-ui",code:source,closed:closed,streaming:streaming)}
        case .generatedImage(let source,let closed):
            if provisional{deferredArtifact("图片")}else{DesktopCodeCard(language:"italk-image",code:source,closed:closed,streaming:streaming)}
        case .generatedVideo(let source,let closed):
            if provisional{deferredArtifact("视频")}else{DesktopCodeCard(language:"italk-video",code:source,closed:closed,streaming:streaming)}
        case .webArtifact(let source,let kind,let closed):
            if provisional || (renderGeneratedUI && streaming && !closed) {
                deferredArtifact("交互界面")
            } else if renderGeneratedUI && closed {
                DesktopInlineDocument(source: source, kind: kind)
                    .id(source).id(kind.rawValue).id(namespace)
            } else {
                DesktopCodeCard(language:kind == .svg ? "svg":"html",code:source,closed:closed,streaming:streaming)
            }
        }
    }
    private func deferredArtifact(_ label:String)->some View{
        HStack(spacing:8){ProgressView().controlSize(.small);Text("正在准备"+label+"…").font(.subheadline).foregroundStyle(.secondary)}
            .frame(maxWidth:.infinity,minHeight:32,alignment:.leading)
    }
}

// IT1225-ModelUI (apps/iOS/GenerativeUISkill.swift). Only a committed document
// owns an embed. Its local interactions survive surrounding text updates and
// inspecting the source. Mirroring never grants access to Mac files or tools.
private struct DesktopInlineDocument: View {
    let source: String
    let kind: MarkdownBlock.WebArtifactKind
    @State private var height: CGFloat = 120
    @State private var problem: String?
    @State private var inspecting = false
    @State private var visible: Bool?
    @State private var mounted = false
    @State private var snapshot = DesktopDocumentSnapshot()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let problem {
                HStack {
                    Text(problem).foregroundStyle(.secondary)
                    Button("查看源码") { inspecting = true }.buttonStyle(.link)
                }.font(.callout)
            } else if mounted {
                DesktopDocumentBrowser(source: source, svg: kind == .svg, height: $height, problem: $problem, snapshot: snapshot) {
                    inspecting = true
                }
                .frame(maxWidth: .infinity).frame(height: height)
                .help("右键查看源码")
                .accessibilityAction(named: "查看源码") { inspecting = true }
            } else {
                Color.clear.frame(height: height).accessibilityHidden(true)
            }
        }
        // One long message can contain many independent browsers. Keep their
        // measured space and explicit state, but release idle WebKit processes.
        .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
        .task(id: visible) {
            if visible == nil { try? await Task.sleep(for: .milliseconds(120)) }
            if visible == false && mounted { try? await Task.sleep(for: .seconds(3)) }
            if !Task.isCancelled { mounted = visible != false }
        }
        .onDisappear { visible = nil; mounted = false }
        .sheet(isPresented: $inspecting) {
            VStack(alignment: .trailing) {
                Button("关闭") { inspecting = false }.keyboardShortcut(.cancelAction)
                ScrollView {
                    DesktopCodeCard(language: kind == .svg ? "svg" : "html", code: source, closed: true, streaming: false)
                }
            }.padding().frame(minWidth: 420, idealWidth: 720, minHeight: 320, idealHeight: 520)
        }
    }
}

// Bound to one mounted message and source. No transcript reads, persistence
// or SwiftUI invalidations as a control changes its value.
private final class DesktopDocumentSnapshot {
    var json = ""
}

private struct DesktopDocumentBrowser: NSViewRepresentable {
    let source: String
    let svg: Bool
    @Binding var height: CGFloat
    @Binding var problem: String?
    let snapshot: DesktopDocumentSnapshot
    let inspect: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.chatLayoutCommitGate) private var layoutGate

    final class Browser: WKWebView {
        var inspect: (() -> Void)?

        override func rightMouseDown(with event: NSEvent) {
            let menu = NSMenu()
            menu.addItem(withTitle: "查看源码", action: #selector(showSource), keyEquivalent: "").target = self
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        }

        @objc private func showSource() { inspect?() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> Browser {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.allowsAirPlayForMediaPlayback = false
        config.defaultWebpagePreferences.allowsContentJavaScript = !svg
        let controller = config.userContentController
        let bridge = WebArtifactSurface.bridge(nonce: context.coordinator.nonce, state: snapshot.json)
        controller.addUserScript(WKUserScript(source: bridge, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        // The page may save local JSON, but never send prompts or write the
        // clipboard. The layout observer lives in a separate content world.
        controller.add(context.coordinator, contentWorld: .page, name: "italkState")
        controller.add(context.coordinator, contentWorld: .defaultClient, name: "italkHeight")
        controller.addUserScript(WKUserScript(source: WebArtifactSurface.heightScript, injectionTime: .atDocumentEnd,
                                             forMainFrameOnly: true, in: .defaultClient))
        let browser = Browser(frame: .zero, configuration: config)
        browser.inspect = inspect
        browser.navigationDelegate = context.coordinator
        browser.uiDelegate = context.coordinator
        browser.underPageBackgroundColor = .clear
        browser.allowsLinkPreview = false
        context.coordinator.load(browser)
        return browser
    }

    func updateNSView(_ browser: Browser, context: Context) {
        context.coordinator.parent = self
        browser.inspect = inspect
    }

    static func dismantleNSView(_ browser: Browser, coordinator: Coordinator) {
        coordinator.cancel()
        browser.navigationDelegate = nil
        browser.uiDelegate = nil
        browser.inspect = nil
        browser.configuration.userContentController.removeAllScriptMessageHandlers()
        browser.configuration.userContentController.removeAllUserScripts()
        browser.pauseAllMediaPlayback()
        browser.stopLoading()
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        var parent: DesktopDocumentBrowser
        let nonce = UUID().uuidString
        private let layoutOwner = UUID()
        private var loading: Task<Void, Never>?
        private var active = true

        init(parent: DesktopDocumentBrowser) { self.parent = parent }

        func cancel() {
            active = false
            loading?.cancel()
            parent.layoutGate?.cancel(owner: layoutOwner)
        }

        func load(_ browser: Browser) {
            let source = parent.source, svg = parent.svg, dark = parent.colorScheme == .dark
            loading = Task { [weak self, weak browser] in
                do {
                    let rules = try await WebArtifactSurface.offlineRules()
                    try Task.checkCancellation()
                    let html = try await Task.detached(priority: .userInitiated) {
                        guard WebArtifactIntegrity.issue(source: source, svg: svg) == nil,
                              !source.contains("italk-asset://"),
                              !svg || MainlandNetworkPolicy.isOfflineSVG(source) else { throw URLError(.cannotDecodeContentData) }
                        let page = WebArtifactSurface.wrapHTML(source: source, svg: svg, dark: dark)
                        if page.contains("iTalk3D") { return try CreativeRuntime.prepareHTML(page, mainlandOnly: true) }
                        return MainlandNetworkPolicy.offlineHTML(page)
                    }.value
                    guard !Task.isCancelled, let browser else { return }
                    browser.configuration.userContentController.add(rules)
                    browser.loadHTMLString(html, baseURL: nil)
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.parent.problem = source.contains("italk-asset://") ? "请在原设备查看包含本地素材的作品。" : "无法离线显示此界面。"
                }
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard active, action.targetFrame?.isMainFrame == true,
                  let target = action.request.url?.absoluteString,
                  target == "about:blank" || target.hasPrefix("about:blank#") else { return .cancel }
            return .allow
        }

        func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                     initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision { .deny }

        @available(macOS 27.0, *)
        func webView(_ webView: WKWebView, requestGeolocationPermissionFor origin: WKSecurityOrigin,
                     initiatedBy frame: WKFrameInfo) async -> WKPermissionDecision { .deny }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            if active { parent.problem = "交互界面已停止运行。" }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if active && (error as NSError).code != NSURLErrorCancelled { parent.problem = "无法载入此界面。" }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if active && (error as NSError).code != NSURLErrorCancelled { parent.problem = "无法载入此界面。" }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard active, message.frameInfo.isMainFrame else { return }
            if message.name == "italkState" {
                guard let body = message.body as? [String: Any], body["key"] as? String == nonce,
                      let json = body["value"] as? String, json.utf8.count <= 16_384,
                      (try? JSONSerialization.jsonObject(with: Data(json.utf8))) is [String: Any] else { return }
                parent.snapshot.json = json
                return
            }
            guard message.name == "italkHeight",
                  let raw = (message.body as? NSNumber)?.doubleValue, raw.isFinite, raw > 0 else { return }
            let height = min(2400, max(24, CGFloat(raw.rounded(.up))))
            let commit: @MainActor () -> Void = { [weak self] in
                guard let self, self.active, self.parent.height != height else { return }
                self.parent.height = height
            }
            if let gate = parent.layoutGate { gate.publish(owner: layoutOwner, commit) } else { commit() }
        }
    }
}

private struct DesktopCodeCard:View{
    let language:String
    let code:String
    let closed:Bool
    let streaming:Bool
    @State private var copied=false
    @Environment(\.colorScheme) private var colorScheme
    var body:some View{
        VStack(alignment:.leading,spacing:0){
            HStack(spacing:8){
                Text(language.isEmpty ? "代码":CodeHighlighter.language(language).label).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                if !closed && streaming{ProgressView().controlSize(.mini)}
                else if !closed{Label("生成未完整",systemImage:"exclamationmark.circle").font(.caption2).foregroundStyle(.secondary)}
                Spacer(minLength:4)
                Button{NSPasteboard.general.clearContents();NSPasteboard.general.setString(code,forType:.string);copied=true;Task{try? await Task.sleep(for:.seconds(1.5));copied=false}}label:{Label(copied ? "已复制":"复制",systemImage:copied ? "checkmark":"doc.on.doc").font(.caption)}
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityIdentifier("code.copy")
            }.padding(.horizontal,12).frame(height:36).background(MarkdownStyle.codeBanner)
            ScrollView(.horizontal){CodeTextView(code:code,language:language,dark:colorScheme == .dark).padding(.horizontal,12).padding(.vertical,11)}
                .scrollIndicators(.visible).scrollBounceBehavior(.basedOnSize,axes:.horizontal)
        }.background(MarkdownStyle.codeBackground).clipShape(RoundedRectangle(cornerRadius:MarkdownStyle.corner,style:.continuous)).accessibilityIdentifier("markdown.code")
    }
}
struct DesktopNativeCard:View {
    let component:UIComponent
    let messageID:UUID
    @ObservedObject var store:DesktopStore
    var mirrored=false
    var body:some View{
        VStack(alignment:.leading,spacing:9){
            switch component.content{
            case .information(let t,let b):Text(t).bold();Text(b)
            case .progress(let t,let f,let d):Text(t).bold();if let f{ProgressView(value:f)}else{ProgressView()};Text(d)
            case .toolActivity(let n,let status,let summary):Text(n+" · "+status).bold();Text(summary)
            case .searchResult(let q,let hits):Text(q).bold();hitsView(hits)
            case .citations(let hits):Text("来源").bold();hitsView(hits)
            case .choice(let prompt,let options):
                Text(prompt).bold()
                ForEach(options,id:\.id){o in
                    Button(o.label){if let action=component.actions.first(where:{$0.kind == .select}){Task{await store.nativeAction(messageID:messageID,component:component,action:action,payload:.object(["optionId":.string(o.id)]))}}}
                    if let d=o.detail{Text(d).foregroundStyle(.secondary)}
                }
            case .confirmation(let s,_,_):Text(s).bold()
            case .approval(let n,let s,_):Label(n,systemImage:"shield").bold();Text(s)
            case .healthSummary(let m,let v,let u,_,let c,let n):Text(m).bold();Text(v+" "+u).font(.title2);Text(c+" "+n)
            case .taskProgress(let t,let steps):Text(t).bold();ForEach(Array(steps.enumerated()),id:\.offset){_,s in Text(s.label+" · "+s.state)}
            case .followUp(let suggestions):ForEach(suggestions,id:\.self){s in Button(s){store.draft=s}}
            case .errorRecovery(let m,_):Text(m)
            case .permissionRecovery(_,_,let m,_):Text(m)
            case .dateTimePicker(let p,_,_):Text(p);Text("请通过文字输入日期").foregroundStyle(.secondary)
            case .form(let t,let fields):Text(t);ForEach(fields,id:\.id){f in Text(f.label)}
            }
            HStack{
                ForEach(component.actions.filter{ $0.kind != .select && $0.requires <= .userTap }){action in
                    Button(action.label){Task{await store.nativeAction(messageID:messageID,component:component,action:action)}}.disabled(action.kind == .submit)
                }
            }
            if mirrored,!component.actions.isEmpty{Text("操作由发起设备处理").font(.caption).foregroundStyle(.secondary)}
        }.font(.system(size:13)).padding(12).frame(maxWidth:.infinity,alignment:.leading).background(Color.primary.opacity(0.04),in:RoundedRectangle(cornerRadius:12))
        .disabled(mirrored)
    }
    @ViewBuilder private func hitsView(_ hits:[UIComponent.SearchHit])->some View{
        ForEach(Array(hits.enumerated()),id:\.offset){_,h in
            if let url=URL(string:h.url),["http","https"].contains(url.scheme ?? ""){Link(h.title,destination:url)}
            Text(h.snippet).font(.caption).foregroundStyle(.secondary)
        }
    }
}
