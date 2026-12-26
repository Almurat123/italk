import Foundation

// MARK: - JSON value

public enum UIValue: Codable, Equatable, Sendable {
    case null, bool(Bool), number(Double), string(String), array([UIValue]), object([String: UIValue])

    public init(any: Any?) {
        switch any {
        case let n as NSNumber: self = CFGetTypeID(n) == CFBooleanGetTypeID() ? .bool(n.boolValue) : .number(n.doubleValue)
        case let s as String: self = .string(s)
        case let a as [Any]: self = .array(a.map { UIValue(any: $0) })
        case let o as [String: Any]: self = .object(o.mapValues { UIValue(any: $0) })
        default: self = .null
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([UIValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: UIValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    public var string: String {
        switch self {
        case .null: ""
        case .bool(let b): b ? "true" : "false"
        case .number(let n): Self.format(n)
        case .string(let s): s
        case .array(let a): a.map(\.string).joined(separator: ", ")
        case .object: ""
        }
    }

    public var number: Double? {
        switch self {
        case .number(let n): n
        case .bool(let b): b ? 1 : 0
        case .string(let s): Double(s.trimmingCharacters(in: .whitespaces))
        default: nil
        }
    }

    public var truthy: Bool {
        switch self {
        case .null: false
        case .bool(let b): b
        case .number(let n): n != 0
        case .string(let s): !s.isEmpty && s != "false"
        case .array(let a): !a.isEmpty
        case .object: true
        }
    }

    public subscript(_ key: String) -> UIValue? { if case .object(let o) = self { o[key] } else { nil } }
    public var array: [UIValue]? { if case .array(let a) = self { a } else { nil } }

    public static func format(_ n: Double) -> String {
        if n.isNaN || n.isInfinite { return "—" }
        if n == n.rounded(), abs(n) < 1e15 { return String(Int64(n)) }
        return String(format: "%.4g", n)
    }
}

// MARK: - Partial JSON

public enum PartialJSON {
    /// Repairs half-streamed or mildly malformed LLM JSON: closes open strings/containers,
    /// fixes swapped `}`/`]` closers (common with small local models), strips trailing commas,
    /// and drops a dangling key or separator so the interface still renders cleanly.
    public static func repair(_ text: String) -> String? {
        var stack: [Character] = [], inString = false, escaped = false
        var out = ""
        out.reserveCapacity(text.count + 8)

        func stripTrailingComma() {
            while let last = out.last, last.isWhitespace { out.removeLast() }
            if out.last == "," { out.removeLast() }
        }

        for c in text {
            if inString {
                out.append(c)
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { inString = false }
                continue
            }
            switch c {
            case "\"":
                inString = true
                out.append(c)
            case "{", "[":
                stack.append(c)
                out.append(c)
            case "}", "]":
                guard let open = stack.popLast() else { continue }
                stripTrailingComma()
                out.append(open == "{" ? "}" : "]")
            default:
                out.append(c)
            }
        }
        if inString { out += "\"" }
        // Trim a trailing `,` / `"key":` / `"key"` that cannot stand alone.
        var trimmed = out.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = trimmed.last, last == "," || last == ":" { trimmed.removeLast(); trimmed = trimmed.trimmingCharacters(in: .whitespaces) }
        if trimmed.hasSuffix("\""), stack.last == "{" {
            if let comma = trimmed.lastIndex(where: { $0 == "," || $0 == "{" }), trimmed[comma...].contains(":") == false {
                trimmed = String(trimmed[..<comma]) + (trimmed[comma] == "{" ? "{" : "")
            }
        }
        // Recount the stack on the trimmed text and close any remaining open containers.
        stack = []; inString = false; escaped = false
        for c in trimmed {
            if inString { if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { inString = false }; continue }
            if c == "\"" { inString = true } else if c == "{" || c == "[" { stack.append(c) } else if c == "}" || c == "]" { if !stack.isEmpty { stack.removeLast() } }
        }
        if inString { trimmed += "\"" }
        for open in stack.reversed() { trimmed += open == "{" ? "}" : "]" }
        return trimmed.isEmpty ? nil : trimmed
    }

    static func splitTopLevelObjects(_ text: String) -> [String] {
        var chunks: [String] = []
        var current = ""
        var stack: [Character] = []
        var inString = false
        var escaped = false

        for c in text {
            if stack.isEmpty {
                if c == "{" {
                    stack.append(c)
                    current = "{"
                    inString = false
                    escaped = false
                }
                continue
            }
            current.append(c)
            if inString {
                if escaped { escaped = false }
                else if c == "\\" { escaped = true }
                else if c == "\"" { inString = false }
                continue
            }
            switch c {
            case "\"":
                inString = true
            case "{", "[":
                stack.append(c)
            case "}", "]":
                if !stack.isEmpty { stack.removeLast() }
                if stack.isEmpty {
                    chunks.append(current)
                    current = ""
                }
            default:
                break
            }
        }
        if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            chunks.append(current)
        }
        return chunks
    }

    /// Bounded grammar recovery for complete model JSON. Only structural
    /// punctuation may be inserted, deleted or replaced; string/number/boolean
    /// tokens are never changed. Every candidate must pass strict decoding.
    private enum StructureRecovery {
        enum State {
            case rootValue, end, keyOrEnd, key, colon, objectValue, objectEnd, arrayValueOrEnd, arrayValue, arrayEnd
            var punctuation: [String] {
                switch self {
                case .keyOrEnd: ["}"]
                case .colon: [":"]
                case .objectEnd: [",", "}"]
                case .arrayValueOrEnd: ["]"]
                case .arrayEnd: [",", "]"]
                default: []
                }
            }
        }
        struct Fault {
            let index: Int
            let state: State
        }
        static let punctuation: Set<Character> = ["{", "}", "[", "]", ",", ":"]
        static let removable: Set<String> = ["}", "]", ",", ":"]
        static let closers: Set<String> = ["}", "]"]

        static func lex(_ text: String) -> [String]? {
            guard text.utf8.count <= 200_000 else { return nil }
            let chars = Array(text)
            var tokens: [String] = []
            var i = 0
            while i < chars.count {
                if chars[i].isWhitespace { i += 1; continue }
                let start = i
                if chars[i] == "\"" {
                    i += 1
                    var closed = false
                    while i < chars.count {
                        if chars[i] == "\\" { i += 2; continue }
                        if chars[i] == "\"" { i += 1; closed = true; break }
                        i += 1
                    }
                    guard closed else { return nil }
                } else if punctuation.contains(chars[i]) {
                    i += 1
                } else {
                    while i < chars.count, !chars[i].isWhitespace, !punctuation.contains(chars[i]), chars[i] != "\"" { i += 1 }
                }
                tokens.append(String(chars[start..<i]))
                guard tokens.count <= 16_000 else { return nil }
            }
            return tokens
        }

        static func fault(_ tokens: [String]) -> Fault? {
            var stack: [State] = [.rootValue]
            for (i, token) in tokens.enumerated() {
                guard let state = stack.last else { return Fault(index: i, state: .end) }
                func replace(_ value: State) { stack[stack.count - 1] = value }
                func consumeValue(then next: State) -> Bool {
                    if token == "{" { replace(next); stack.append(.keyOrEnd); return true }
                    if token == "[" { replace(next); stack.append(.arrayValueOrEnd); return true }
                    if token.hasPrefix("\"") || token == "true" || token == "false" || token == "null" || Double(token) != nil {
                        replace(next); return true
                    }
                    return false
                }
                let ok: Bool
                switch state {
                case .rootValue: ok = consumeValue(then: .end)
                case .end: ok = false
                case .keyOrEnd:
                    if token == "}" { stack.removeLast(); ok = true }
                    else if token.hasPrefix("\"") { replace(.colon); ok = true }
                    else { ok = false }
                case .key:
                    ok = token.hasPrefix("\"")
                    if ok { replace(.colon) }
                case .colon:
                    ok = token == ":"
                    if ok { replace(.objectValue) }
                case .objectValue: ok = consumeValue(then: .objectEnd)
                case .objectEnd:
                    if token == "}" { stack.removeLast(); ok = true }
                    else if token == "," { replace(.key); ok = true }
                    else { ok = false }
                case .arrayValueOrEnd:
                    if token == "]" { stack.removeLast(); ok = true }
                    else { ok = consumeValue(then: .arrayEnd) }
                case .arrayValue: ok = consumeValue(then: .arrayEnd)
                case .arrayEnd:
                    if token == "]" { stack.removeLast(); ok = true }
                    else if token == "," { replace(.arrayValue); ok = true }
                    else { ok = false }
                }
                if !ok || stack.count > 64 { return Fault(index: i, state: state) }
            }
            return stack.count == 1 && stack.last == .end ? nil : Fault(index: tokens.count, state: stack.last ?? .end)
        }

        static func decode(_ text: String) -> UIValue? {
            guard let any = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed]) else { return nil }
            return UIValue(any: any)
        }

        static func recover(_ text: String) -> UIValue? {
            guard let original = lex(text), !original.isEmpty else { return nil }
            struct Candidate {
                let tokens: [String]
                let edits: Int
            }
            var queue = [Candidate(tokens: original, edits: 0)]
            var visited: Set<[String]> = [original]
            var cursor = 0
            // Search by edit cost, bounded independently of input complexity.
            while cursor < queue.count, cursor < 96 {
                let candidate = queue[cursor]
                cursor += 1
                let tokens = candidate.tokens
                guard let issue = fault(tokens) else {
                    if let value = decode(tokens.joined()) { return value }
                    continue
                }
                guard candidate.edits < 6 else { continue }
                let i = issue.index
                let actual = i < tokens.count ? tokens[i] : ""
                func offer(_ range: Range<Int>, _ replacement: [String], cost: Int = 1) {
                    guard candidate.edits + cost <= 6, queue.count < 192 else { return }
                    var next = tokens
                    next.replaceSubrange(range, with: replacement)
                    if visited.insert(next).inserted { queue.append(Candidate(tokens: next, edits: candidate.edits + cost)) }
                }
                // An anonymous child after a premature array/component close.
                // Reopen only consecutive closers preceding the separator.
                if (actual == "{" || actual == "["), i >= 2, tokens[i-1] == "," {
                    var k = i - 2
                    while k >= 0, closers.contains(tokens[k]), i - 1 - k <= 4 {
                        offer(k..<(i-1), [], cost: i - 1 - k)
                        k -= 1
                    }
                }
                // Extra closer, trailing comma, missing separator or swapped closer.
                if removable.contains(actual) { offer(i..<(i+1), []) }
                if i > 0, tokens[i-1] == ",", closers.contains(actual) { offer((i-1)..<i, []) }
                for expected in issue.state.punctuation {
                    if closers.contains(actual), closers.contains(expected), actual != expected {
                        offer(i..<(i+1), [expected])
                    }
                    offer(i..<i, [expected])
                }
                // A backtrack can cost two edits; keep the search cost ordered.
                if cursor < queue.count {
                    let remainder = queue[cursor...].enumerated().sorted {
                        if $0.element.edits != $1.element.edits { return $0.element.edits < $1.element.edits }
                        return $0.offset < $1.offset
                    }.map(\.element)
                    queue.replaceSubrange(cursor..., with: remainder)
                }
            }
            return nil
        }
    }

    private static func parseSingle(_ text: String, complete: Bool) -> UIValue? {
        if complete, let data = text.data(using: .utf8),
           let any = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
            return UIValue(any: any)
        }
        if complete, let recovered = StructureRecovery.recover(text) { return recovered }
        guard let repaired = repair(text),
              let data = repaired.data(using: .utf8),
              let any = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        return UIValue(any: any)
    }

    private static func mergeObjects(_ objects: [UIValue]) -> UIValue? {
        let valid = objects.filter { if case .object = $0 { return true }; return false }
        guard let first = valid.first else { return nil }
        if valid.count == 1 { return first }

        guard case .object(var doc) = first else { return first }
        let rootKey = doc["root"] != nil ? "root" : (doc["view"] != nil ? "view" : (doc["body"] != nil ? "body" : nil))
        let extras: [UIValue] = valid.dropFirst().compactMap { item in
            guard case .object(let o) = item else { return nil }
            if o["type"] != nil { return item }
            return o["root"] ?? o["view"] ?? o["body"]
        }

        if let rootKey, let existingRoot = doc[rootKey] {
            if case .object(var rootObj) = existingRoot, case .array(var children)? = rootObj["children"] {
                children.append(contentsOf: extras)
                rootObj["children"] = .array(children)
                doc[rootKey] = .object(rootObj)
                return .object(doc)
            }
            let combined: [UIValue] = [existingRoot] + extras
            doc[rootKey] = .object([
                "type": .string("stack"),
                "spacing": .number(12),
                "children": .array(combined),
            ])
            return .object(doc)
        }

        return .object([
            "type": .string("stack"),
            "spacing": .number(12),
            "children": .array(valid),
        ])
    }

    public static func parse(_ text: String, complete: Bool) -> UIValue? {
        if let single = parseSingle(text, complete: complete) {
            return single
        }
        let chunks = splitTopLevelObjects(text)
        guard chunks.count > 1 else { return nil }
        let parsed = chunks.enumerated().compactMap { idx, chunk in
            let chunkComplete = complete || idx < chunks.count - 1
            return parseSingle(chunk, complete: chunkComplete)
        }
        if complete, parsed.count != chunks.count { return nil }
        return mergeObjects(parsed)
    }

    /// Display-only recovery for an irreparable completed document. Extract
    /// fully decoded known component objects without inventing any values.
    /// Callers must never enable actions on this incomplete view.
    public static func readOnlyPreview(_ text: String) -> UIValue? {
        guard text.utf8.count <= 200_000 else { return nil }
        let chars = Array(text)
        var stack: [Int] = []
        var spans: [(start: Int, end: Int, node: UIValue)] = []
        var inString = false, escaped = false
        var examined = 0
        for i in chars.indices {
            let c = chars[i]
            if inString {
                if escaped { escaped = false }
                else if c == "\\" { escaped = true }
                else if c == "\"" { inString = false }
                continue
            }
            if c == "\"" { inString = true }
            else if c == "{" { stack.append(i) }
            else if c == "}", let start = stack.popLast(), examined < 600 {
                examined += 1
                let raw = String(chars[start...i])
                guard let value = StructureRecovery.decode(raw),
                      let kind = value["type"]?.string,
                      GenUINormalizer.canonicalTypes.contains(GenUINormalizer.canonicalType(kind)) else { continue }
                spans.append((start, i, value))
            }
        }
        spans.sort { $0.start == $1.start ? $0.end > $1.end : $0.start < $1.start }
        var lastEnd = -1
        var nodes: [UIValue] = []
        for span in spans where span.start > lastEnd {
            nodes.append(span.node); lastEnd = span.end
            if nodes.count >= 60 { break }
        }
        guard !nodes.isEmpty else { return nil }
        return .object(["type": .string("stack"), "children": .array(nodes)])
    }
}

// MARK: - Expressions

/// `{{ … }}` bindings: numbers, strings, state keys (a.b for nested), + − × ÷ % ^, comparisons, && || !, ternary,
/// and pure functions. No assignments, no loops, no access to anything outside the interface's state.
public struct UIExpression {
    public enum Token: Equatable { case num(Double), str(String), ident(String), op(String), lparen, rparen, lbracket, rbracket, dot, comma, question, colon }
    let tokens: [Token]
    var i = 0
    let state: [String: UIValue]

    public static let knownFunctions: Set<String> = [
        "min", "max", "abs", "sqrt", "floor", "ceil", "sin", "cos", "tan", "log", "ln", "log10", "exp", "pow",
        "round", "fixed", "percent", "len", "count", "sum", "avg", "mean", "contains", "includes", "if",
        "number", "isnumber",
        "clamp", "default", "coalesce", "safediv", "payment", "allocate", "random",
        "range", "append", "remove", "removeat", "toggleitem", "filter", "sort", "take", "first", "last",
        "unique", "reverse", "pluck", "join", "format", "plural", "upper", "lower", "trim", "replace", "duration"
    ]

    public static func evaluate(_ source: String, state: [String: UIValue]) -> UIValue {
        guard let tokens = tokenize(source) else { return .null }
        return evaluate(tokens: tokens, state: state)
    }

    /// Reuse lexical analysis when a chart evaluates the same expression at
    /// many sample positions. The evaluator still gets fresh state each time.
    public static func evaluate(tokens: [Token], state: [String: UIValue]) -> UIValue {
        var e = UIExpression(tokens: tokens, state: state)
        guard let v = e.ternary(), e.i == tokens.count else { return .null }
        return v
    }

    /// Extracts function call names from an expression string (for validation / benchmarking).
    public static func calledFunctions(in source: String) -> [String] {
        guard let tokens = tokenize(source) else { return [] }
        var names: [String] = []
        for idx in 0..<(max(0, tokens.count - 1)) {
            if case .ident(let name) = tokens[idx], tokens[idx + 1] == .lparen {
                names.append(name.lowercased())
            }
        }
        return names
    }

    /// Replaces every `{{expr}}`; a string that is exactly one binding keeps the value's type.
    public static func resolve(_ value: UIValue, state: [String: UIValue]) -> UIValue {
        guard case .string(let s) = value, s.contains("{{") else { return value }
        let trimmed = s.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("{{"), trimmed.hasSuffix("}}"), trimmed.components(separatedBy: "{{").count == 2 {
            return evaluate(String(trimmed.dropFirst(2).dropLast(2)), state: state)
        }
        var out = "", rest = Substring(s)
        while let open = rest.range(of: "{{") {
            out += rest[..<open.lowerBound]
            guard let close = rest[open.upperBound...].range(of: "}}") else { out += rest[open.lowerBound...]; rest = ""; break }
            out += evaluate(String(rest[open.upperBound..<close.lowerBound]), state: state).string
            rest = rest[close.upperBound...]
        }
        return .string(out + rest)
    }

    /// Recursively resolves `{{expr}}` inside strings, arrays, and nested objects (for `set`/`append` payloads).
    public static func resolveDeep(_ value: UIValue, state: [String: UIValue], depth: Int = 0) -> UIValue {
        guard depth < 8 else { return value }
        switch value {
        case .string: return resolve(value, state: state)
        case .array(let arr): return .array(arr.map { resolveDeep($0, state: state, depth: depth + 1) })
        case .object(let obj): return .object(obj.mapValues { resolveDeep($0, state: state, depth: depth + 1) })
        default: return value
        }
    }

    /// Evaluates boolean props (`visible`, `disabled`), tolerating bare expressions when the model omits `{{ ... }}`.
    public static func evalBool(_ v: UIValue?, state: [String: UIValue]) -> Bool {
        guard let v else { return false }
        if case .string(let s) = v {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return false }
            if trimmed.contains("{{") { return resolve(v, state: state).truthy }
            if trimmed == "true" { return true }
            if trimmed == "false" { return false }
            let evaluated = evaluate(trimmed, state: state)
            return evaluated != .null ? evaluated.truthy : false
        }
        return v.truthy
    }

    public static func tokenize(_ s: String) -> [Token]? {
        var out: [Token] = []
        let c = Array(s)
        var i = 0
        while i < c.count {
            let ch = c[i]
            if ch.isWhitespace { i += 1; continue }
            if ch.isNumber || (ch == "." && i + 1 < c.count && c[i + 1].isNumber) {
                var j = i; while j < c.count, c[j].isNumber || c[j] == "." { j += 1 }
                guard let n = Double(String(c[i..<j])) else { return nil }
                out.append(.num(n)); i = j; continue
            }
            if ch.isLetter || ch == "_" || ch == "$" {
                var j = i; while j < c.count, c[j].isLetter || c[j].isNumber || c[j] == "_" || c[j] == "$" { j += 1 }
                out.append(.ident(String(c[i..<j]))); i = j; continue
            }
            if ch == "'" || ch == "\"" {
                var j = i + 1, str = ""
                while j < c.count, c[j] != ch {
                    if c[j] == "\\", j + 1 < c.count {
                        let next = c[j + 1]
                        if next == "n" { str.append("\n") } else if next == "t" { str.append("\t") } else { str.append(next) }
                        j += 2; continue
                    }
                    str.append(c[j]); j += 1
                }
                guard j < c.count else { return nil }
                out.append(.str(str)); i = j + 1; continue
            }
            let two = i + 1 < c.count ? String([ch, c[i + 1]]) : ""
            if ["==", "!=", "<=", ">=", "&&", "||"].contains(two) { out.append(.op(two)); i += 2; continue }
            switch ch {
            case "+", "-", "*", "/", "%", "^", "<", ">", "!": out.append(.op(String(ch)))
            case "×": out.append(.op("*"))
            case "÷": out.append(.op("/"))
            case "(": out.append(.lparen)
            case ")": out.append(.rparen)
            case "[": out.append(.lbracket)
            case "]": out.append(.rbracket)
            case ".": out.append(.dot)
            case ",": out.append(.comma)
            case "?": out.append(.question)
            case ":": out.append(.colon)
            default: return nil
            }
            i += 1
        }
        return out.count > 600 ? nil : out
    }

    var peek: Token? { i < tokens.count ? tokens[i] : nil }
    mutating func eat(_ t: Token) -> Bool { if peek == t { i += 1; return true }; return false }

    mutating func ternary() -> UIValue? {
        guard let cond = or() else { return nil }
        if eat(.question) {
            guard let a = ternary(), eat(.colon), let b = ternary() else { return nil }
            return cond.truthy ? a : b
        }
        return cond
    }
    mutating func or() -> UIValue? {
        guard var l = and() else { return nil }
        while eat(.op("||")) { guard let r = and() else { return nil }; l = .bool(l.truthy || r.truthy) }
        return l
    }
    mutating func and() -> UIValue? {
        guard var l = compare() else { return nil }
        while eat(.op("&&")) { guard let r = compare() else { return nil }; l = .bool(l.truthy && r.truthy) }
        return l
    }
    mutating func compare() -> UIValue? {
        guard var l = sum() else { return nil }
        while case .op(let o)? = peek, ["==", "!=", "<", "<=", ">", ">="].contains(o) {
            i += 1
            guard let r = sum() else { return nil }
            if let a = l.number, let b = r.number, o != "==" && o != "!=" || (l.number != nil && r.number != nil && !(isString(l) || isString(r))) {
                switch o { case "==": l = .bool(a == b); case "!=": l = .bool(a != b); case "<": l = .bool(a < b); case "<=": l = .bool(a <= b)
                case ">": l = .bool(a > b); default: l = .bool(a >= b) }
            } else {
                switch o { case "==": l = .bool(l.string == r.string); case "!=": l = .bool(l.string != r.string)
                case "<": l = .bool(l.string < r.string); case ">": l = .bool(l.string > r.string)
                case "<=": l = .bool(l.string <= r.string); default: l = .bool(l.string >= r.string) }
            }
        }
        return l
    }
    func isString(_ v: UIValue) -> Bool { if case .string(let s) = v { return Double(s) == nil } else { return false } }
    mutating func sum() -> UIValue? {
        guard var l = product() else { return nil }
        while case .op(let o)? = peek, o == "+" || o == "-" {
            i += 1
            guard let r = product() else { return nil }
            if o == "+", isString(l) || isString(r) { l = .string(l.string + r.string) }
            else if let a = l.number, let b = r.number { l = .number(o == "+" ? a + b : a - b) } else { l = .null }
        }
        return l
    }
    mutating func product() -> UIValue? {
        guard var l = power() else { return nil }
        while case .op(let o)? = peek, o == "*" || o == "/" || o == "%" {
            i += 1
            // IT-1224-R. Consume the full expression even while one operand
            // is missing. format() and conditional branches still need to run.
            guard let r = power() else { return nil }
            guard let a = l.number, let b = r.number else { l = .null; continue }
            l = .number(o == "*" ? a * b : o == "/" ? (b == 0 ? .nan : a / b) : (b == 0 ? .nan : a.truncatingRemainder(dividingBy: b)))
        }
        return l
    }
    mutating func power() -> UIValue? {
        guard let base = unary() else { return nil }
        if eat(.op("^")) { guard let e = power(), let a = base.number, let b = e.number else { return .null }; return .number(pow(a, b)) }
        return base
    }
    mutating func unary() -> UIValue? {
        if eat(.op("-")) { guard let v = unary(), let n = v.number else { return .null }; return .number(-n) }
        if eat(.op("!")) { guard let v = unary() else { return nil }; return .bool(!v.truthy) }
        return postfix()
    }
    mutating func postfix() -> UIValue? {
        guard var value = primary() else { return nil }
        while true {
            if eat(.dot) {
                guard let tok = peek else { return nil }
                i += 1
                switch tok {
                case .ident(let prop):
                    value = Self.accessProperty(value, prop)
                case .num(let idx):
                    value = Int(exactly: idx).map { Self.accessIndex(value, $0) } ?? .null
                default:
                    return nil
                }
            } else if eat(.lbracket) {
                guard let idxVal = ternary(), eat(.rbracket) else { return nil }
                if let idx = idxVal.number {
                    value = Int(exactly: idx).map { Self.accessIndex(value, $0) } ?? .null
                } else {
                    value = Self.accessProperty(value, idxVal.string)
                }
            } else {
                break
            }
        }
        return value
    }
    mutating func primary() -> UIValue? {
        guard let t = peek else { return nil }
        i += 1
        switch t {
        case .num(let n): return .number(n)
        case .str(let s): return .string(s)
        case .lparen:
            let v = ternary()
            return eat(.rparen) ? v : nil
        case .lbracket:
            var elems: [UIValue] = []
            if !eat(.rbracket) {
                repeat {
                    guard let el = ternary() else { return nil }
                    elems.append(el)
                } while eat(.comma)
                guard eat(.rbracket) else { return nil }
            }
            return .array(elems)
        case .ident(let name):
            if eat(.lparen) {
                var args: [UIValue] = []
                if !eat(.rparen) {
                    repeat { guard let a = ternary() else { return nil }; args.append(a) } while eat(.comma)
                    guard eat(.rparen) else { return nil }
                }
                return Self.call(name, args)
            }
            switch name {
            case "true": return .bool(true)
            case "false": return .bool(false)
            case "null": return .null
            case "pi", "PI": return .number(.pi)
            case "e", "E": return .number(M_E)
            default:
                if let direct = state[name] { return direct }
                if name.hasPrefix("$"), let stripped = state[String(name.dropFirst())] { return stripped }
                return .null
            }
        default: return nil
        }
    }

    static func accessIndex(_ value: UIValue, _ index: Int) -> UIValue {
        guard let a = value.array else { return .null }
        let resolved = index < 0 ? a.count + index : index
        return resolved >= 0 && resolved < a.count ? a[resolved] : .null
    }

    static func accessProperty(_ value: UIValue, _ prop: String) -> UIValue {
        if prop == "length" || prop == "count", let a = value.array { return .number(Double(a.count)) }
        if prop == "length", case .string(let s) = value { return .number(Double(s.count)) }
        if let idx = Int(prop), let a = value.array { return idx >= 0 && idx < a.count ? a[idx] : .null }
        if let a = value.array {
            // Array pluck: `items.amount` returns array of each element's `amount` field.
            return .array(a.map { $0[prop] ?? .null })
        }
        return value[prop] ?? .null
    }

    static func call(_ name: String, _ a: [UIValue]) -> UIValue {
        let lower = name.lowercased()
        let n = a.map { $0.number ?? .nan }
        func one(_ f: (Double) -> Double) -> UIValue { n.count == 1 ? .number(f(n[0])) : .null }
        func numericList(_ args: [UIValue]) -> [Double] {
            if args.count == 1, let arr = args[0].array {
                return arr.compactMap(\.number).filter(\.isFinite)
            }
            return args.compactMap(\.number).filter(\.isFinite)
        }
        switch lower {
        case "min":
            let vals = numericList(a)
            return vals.min().map(UIValue.number) ?? .null
        case "max":
            let vals = numericList(a)
            return vals.max().map(UIValue.number) ?? .null
        case "abs": return one(abs)
        case "sqrt": return n.count == 1 && n[0] >= 0 ? .number(sqrt(n[0])) : .null
        case "floor": return one(floor)
        case "ceil": return one(ceil)
        case "sin": return one(sin)
        case "cos": return one(cos)
        case "tan": return one(tan)
        case "log", "ln": return n.count == 1 && n[0] > 0 ? .number(log(n[0])) : .null
        case "log10": return n.count == 1 && n[0] > 0 ? .number(log10(n[0])) : .null
        case "exp": return one(exp)
        case "pow": return n.count == 2 ? .number(pow(n[0], n[1])) : .null
        case "clamp":
            guard n.count == 3, n[0].isFinite, n[1].isFinite, n[2].isFinite else { return .null }
            return .number(min(n[2], max(n[1], n[0])))
        case "default", "coalesce":
            guard a.count >= 2 else { return a.first ?? .null }
            let primary = a[0]
            if primary == .null { return a[1] }
            if case .string(let s) = primary, s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return a[1] }
            if case .number(let v) = primary, !v.isFinite { return a[1] }
            return primary
        case "safediv":
            guard n.count >= 2 else { return .null }
            let fallback = n.count >= 3 && n[2].isFinite ? n[2] : 0
            guard n[0].isFinite, n[1].isFinite, n[1] != 0 else { return .number(fallback) }
            return .number(n[0] / n[1])
        case "payment":
            // payment(principal, ratePercentPerPeriod, periods)
            guard n.count == 3, n[0].isFinite, n[1].isFinite, n[2].isFinite, n[2] > 0 else { return .number(0) }
            let principal = n[0], rate = n[1] / 100.0, periods = n[2]
            if rate == 0 { return .number(principal / periods) }
            let factor = pow(1 + rate, periods)
            return .number(principal * rate * factor / max(1e-12, factor - 1))
        case "allocate":
            // allocate(total, weightsArray, decimals?) -> exact rounded shares summing to total
            guard a.count >= 2, let total = a[0].number, total.isFinite, let weights = a[1].array else { return .array([]) }
            // IT-1224-R. Only allocate integer units that Double can represent
            // exactly. Field values and expressions may exceed Int's range.
            let digits = a.count > 2 ? (a[2].number ?? 2) : 2
            guard digits.isFinite else { return .null }
            let scale = pow(10.0, min(4, max(0, digits.rounded(.towardZero))))
            let units = (total * scale).rounded()
            guard abs(units) < 9_007_199_254_740_992, let totalUnits = Int(exactly: units) else { return .null }
            let w = weights.map { max(0, $0.number ?? 0) }
            let wSum = w.reduce(0, +)
            guard wSum.isFinite else { return .null }
            guard wSum > 0, !w.isEmpty else { return .array(weights.map { _ in .number(0) }) }
            let exact = w.map { Double(totalUnits) * ($0 / wSum) }
            var floors = exact.map { Int(floor($0)) }
            var remainder = totalUnits - floors.reduce(0, +)
            let order = exact.indices.sorted { (exact[$0] - Double(floors[$0])) > (exact[$1] - Double(floors[$1])) }
            for idx in order where remainder > 0 {
                floors[idx] += 1
                remainder -= 1
            }
            return .array(floors.map { .number(Double($0) / scale) })
        case "random":
            guard n.count >= 2, n[0].isFinite, n[1].isFinite else { return .number(0) }
            let lo = min(n[0], n[1]), hi = max(n[0], n[1])
            let isInt = a.count >= 3 && a[2].truthy
            if isInt {
                guard let ilo = Int(exactly: ceil(lo)), let ihi = Int(exactly: floor(hi)), ilo <= ihi else { return .null }
                return .number(Double(Int.random(in: ilo...ihi)))
            }
            guard (hi - lo).isFinite else { return .null }
            return .number(Double.random(in: lo...hi))
        case "number", "isnumber":
            guard a.count == 1, let value = GenUIProjection.decimal(a[0]) else {
                return name.lowercased() == "isnumber" ? .bool(false) : .null
            }
            return name.lowercased() == "isnumber" ? .bool(true) : .number(value)
        case "round":
            guard let x = n.first, x.isFinite else { return .null }
            let digits = n.count > 1 && n[1].isFinite ? n[1] : 0
            let m = pow(10, digits)
            return .number((x * m).rounded() / m)
        case "fixed":
            guard let x = n.first, x.isFinite else { return .string("—") }
            return .string(String(format: "%.\(Int(n.count > 1 && n[1].isFinite ? max(0, min(8, n[1])) : 2))f", x))
        case "percent":
            guard let x = n.first, x.isFinite else { return .string("—") }
            return .string(String(format: "%.\(Int(n.count > 1 && n[1].isFinite ? max(0, min(4, n[1])) : 0))f%%", x * 100))
        case "len", "count":
            return .number(Double(a.first?.array?.count ?? a.first?.string.count ?? 0))
        case "sum":
            let vals = numericList(a)
            return .number(vals.reduce(0, +))
        case "avg", "mean":
            let vals = numericList(a)
            return vals.isEmpty ? .number(0) : .number(vals.reduce(0, +) / Double(vals.count))
        case "contains", "includes":
            guard a.count == 2 else { return .bool(false) }
            if let arr = a[0].array { return .bool(arr.contains(a[1])) }
            return .bool(a[0].string.contains(a[1].string))
        case "if":
            return a.count == 3 ? (a[0].truthy ? a[1] : a[2]) : .null
        case "range":
            guard n.count >= 2, n[0].isFinite, n[1].isFinite else { return .array([]) }
            let start = n[0], end = n[1]
            let step = n.count >= 3 && n[2].isFinite && n[2] != 0 ? n[2] : (end >= start ? 1.0 : -1.0)
            var out: [UIValue] = []
            var cur = start
            while out.count < 120 && ((step > 0 && cur < end) || (step < 0 && cur > end)) {
                out.append(.number(cur))
                cur += step
            }
            return .array(out)
        case "append":
            guard a.count == 2, var arr = a[0].array else { return a.first ?? .array([]) }
            if arr.count < 120 { arr.append(a[1]) }
            return .array(arr)
        case "remove":
            guard a.count >= 2, let arr = a[0].array else { return a.first ?? .array([]) }
            if a.count == 2 {
                return .array(arr.filter { $0 != a[1] })
            }
            let field = a[1].string
            let match = a[2]
            if field.isEmpty { return .array(arr.filter { $0 != match }) }
            return .array(arr.filter { ($0[field] ?? .null) != match })
        case "removeat":
            guard a.count == 2, var arr = a[0].array, let idx = a[1].number else { return a.first ?? .array([]) }
            guard let index = Int(exactly: idx) else { return .array(arr) }
            let pos = index < 0 ? arr.count + index : index
            if pos >= 0 && pos < arr.count { arr.remove(at: pos) }
            return .array(arr)
        case "toggleitem":
            guard a.count == 2, var arr = a[0].array else { return a.first ?? .array([]) }
            if let existing = arr.firstIndex(of: a[1]) { arr.remove(at: existing) }
            else if arr.count < 120 { arr.append(a[1]) }
            return .array(arr)
        case "filter":
            guard a.count == 4, let arr = a[0].array else { return .array([]) }
            let field = a[1].string, op = a[2].string, target = a[3]
            return .array(arr.filter { item in
                let val = field.isEmpty ? item : (item[field] ?? .null)
                switch op {
                case "==": return val == target || val.string == target.string
                case "!=": return val != target && val.string != target.string
                case ">": return (val.number ?? -.infinity) > (target.number ?? .infinity)
                case ">=": return (val.number ?? -.infinity) >= (target.number ?? .infinity)
                case "<": return (val.number ?? .infinity) < (target.number ?? -.infinity)
                case "<=": return (val.number ?? .infinity) <= (target.number ?? -.infinity)
                case "contains":
                    if let sub = val.array { return sub.contains(target) }
                    return val.string.localizedCaseInsensitiveContains(target.string)
                default: return false
                }
            })
        case "sort":
            guard let arr = a.first?.array else { return .array([]) }
            let field = a.count >= 2 ? a[1].string : ""
            let desc = a.count >= 3 && a[2].string.lowercased() == "desc"
            return .array(arr.sorted { lhs, rhs in
                let lv = field.isEmpty ? lhs : (lhs[field] ?? .null)
                let rv = field.isEmpty ? rhs : (rhs[field] ?? .null)
                let less: Bool
                if let ln = lv.number, let rn = rv.number { less = ln < rn }
                else { less = lv.string.localizedStandardCompare(rv.string) == .orderedAscending }
                return desc ? !less : less
            })
        case "take":
            guard a.count == 2, let arr = a[0].array, let count = a[1].number else { return .array([]) }
            guard count.isFinite else { return .array([]) }
            let k = Int(max(-Double(arr.count), min(Double(arr.count), count)))
            if k >= 0 { return .array(Array(arr.prefix(k))) }
            return .array(Array(arr.suffix(-k)))
        case "first":
            return a.first?.array?.first ?? .null
        case "last":
            return a.first?.array?.last ?? .null
        case "unique":
            guard let arr = a.first?.array else { return .array([]) }
            var out: [UIValue] = []
            for item in arr where !out.contains(item) { out.append(item) }
            return .array(out)
        case "reverse":
            guard let arr = a.first?.array else { return .array([]) }
            return .array(arr.reversed())
        case "pluck":
            guard a.count == 2, let arr = a[0].array else { return .array([]) }
            let field = a[1].string
            return .array(arr.map { $0[field] ?? .null })
        case "join":
            guard let arr = a.first?.array else { return .string(a.first?.string ?? "") }
            let sep = a.count >= 2 ? a[1].string : ", "
            let field = a.count >= 3 ? a[2].string : ""
            let parts = arr.compactMap { item -> String? in
                let v = field.isEmpty ? item : (item[field] ?? .null)
                return v == .null ? nil : v.string
            }
            return .string(parts.joined(separator: sep))
        case "format":
            guard let val = n.first, val.isFinite else { return .string("—") }
            let kind = a.count >= 2 ? a[1].string.lowercased() : "number"
            let decimals = a.count >= 3, decNum = decimals ? Int(max(0, min(6, a[2].number ?? 0))) : nil
            let currency = a.count >= 4 ? a[3].string.uppercased() : "CNY"
            let symbol = currency == "USD" ? "$" : currency == "EUR" ? "€" : currency == "GBP" ? "£" : currency == "JPY" ? "¥" : "¥"
            let nf = NumberFormatter()
            nf.numberStyle = .decimal
            nf.locale = Locale(identifier: "en_US_POSIX")
            switch kind {
            case "currency":
                let d = decNum ?? 2
                nf.minimumFractionDigits = d; nf.maximumFractionDigits = d
                let formatted = nf.string(from: NSNumber(value: abs(val))) ?? String(format: "%.\(d)f", abs(val))
                return .string((val < 0 ? "-" : "") + symbol + formatted)
            case "percent":
                let d = decNum ?? 0
                return .string(String(format: "%.\(d)f%%", val))
            case "compact":
                let d = decNum ?? 1
                let absV = abs(val)
                let sign = val < 0 ? "-" : ""
                let pref = a.count >= 4 ? symbol : ""
                if absV >= 1_000_000_000 { return .string("\(sign)\(pref)\(String(format: "%.\(d)f", absV / 1_000_000_000))B") }
                if absV >= 1_000_000 { return .string("\(sign)\(pref)\(String(format: "%.\(d)f", absV / 1_000_000))M") }
                if absV >= 10_000 && currency == "CNY" { return .string("\(sign)\(pref)\(String(format: "%.\(d)f", absV / 10_000))万") }
                if absV >= 1_000 { return .string("\(sign)\(pref)\(String(format: "%.\(d)f", absV / 1_000))K") }
                return .string("\(sign)\(pref)\(String(format: "%.\(d)f", absV))")
            default:
                let d = decNum ?? (val == val.rounded() ? 0 : 2)
                nf.minimumFractionDigits = decNum ?? 0; nf.maximumFractionDigits = d
                return .string(nf.string(from: NSNumber(value: val)) ?? UIValue.format(val))
            }
        case "plural":
            guard a.count >= 2, let count = a[0].number else { return .string("") }
            let word = a[1].string
            let plural = a.count >= 3 ? a[2].string : (word + "s")
            return .string("\(UIValue.format(count)) \(count == 1 ? word : plural)")
        case "upper": return .string((a.first?.string ?? "").uppercased())
        case "lower": return .string((a.first?.string ?? "").lowercased())
        case "trim": return .string((a.first?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
        case "replace":
            guard a.count == 3 else { return .string(a.first?.string ?? "") }
            return .string(a[0].string.replacingOccurrences(of: a[1].string, with: a[2].string))
        case "duration":
            guard let secs = n.first, secs.isFinite else { return .string("0s") }
            guard let total = Int(exactly: max(0, secs.rounded())) else { return .string("—") }
            let h = total / 3600, m = (total % 3600) / 60, s = total % 60
            let clock = a.count >= 2 && a[1].string.lowercased() == "clock"
            if clock {
                return .string(h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s))
            }
            if h > 0 { return .string("\(h)h \(m)m") }
            if m > 0 { return .string(String(format: "%dm %02ds", m, s)) }
            return .string("\(s)s")
        default: return .null
        }
    }
}

// MARK: - Document

public struct GenUIDocument: Sendable, Equatable {
    public let id: String
    public let title: String?
    public let provenance: String?
    public let provenanceDetails: GenUIProvenance?
    public let estimatedHeight: Double?
    public let initialState: [String: UIValue]
    public let theme: UIValue?
    public let root: UIValue

    public static let maxNodes = 400

    public init?(_ value: UIValue, fallbackId: String, namespace: String = "") {
        let rawId: String
        let rawRoot: UIValue
        if case .array(let items) = value {
            let nodes = items.filter { if case .object(let o) = $0 { return o["type"] != nil }; return false }
            guard !nodes.isEmpty else { return nil }
            rawId = fallbackId; title = nil; provenance = nil; provenanceDetails = nil; estimatedHeight = nil; initialState = [:]
            rawRoot = .object(["type": .string("stack"), "spacing": .number(12), "children": .array(nodes)])
        } else if case .object(let o) = value {
            if o["type"] != nil {
                rawId = fallbackId; title = nil
                provenanceDetails = GenUIProvenance(o["provenance"])
                provenance = provenanceDetails?.source ?? o["provenance"]?.string.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                estimatedHeight = (o["estimatedHeight"] ?? o["initialHeight"])?.number
                initialState = [:]
                rawRoot = value
            } else {
                guard let foundRoot = o["root"] ?? o["view"] ?? o["body"] else { return nil }
                rawRoot = foundRoot
                rawId = o["id"].map(\.string).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackId
                title = o["title"]?.string
                provenanceDetails = GenUIProvenance(o["provenance"])
                provenance = provenanceDetails?.source ?? o["provenance"]?.string.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                estimatedHeight = (o["estimatedHeight"] ?? o["initialHeight"])?.number
                if case .object(let s)? = o["state"] { initialState = s } else { initialState = [:] }
            }
        } else {
            return nil
        }
        id = namespace.isEmpty ? rawId : namespace + ":" + rawId
        theme = value["theme"] ?? rawRoot["theme"]
        root = GenUINormalizer.normalize(rawRoot)
    }

    public static func stableId(_ source: String) -> String {
        var h: UInt64 = 1469598103934665603
        for b in source.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return "ui-" + String(h, radix: 36)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

// MARK: - AST Normalizer & Schema Auditor (M1)

public enum GenUINormalizer {
    public static let canonicalTypes: Set<String> = [
        "stack", "row", "flow", "grid", "layers", "card", "section", "scroll", "carousel", "divider", "spacer", "repeat",
        "text", "markdown", "math", "code", "icon", "link", "image", "video", "badge", "metric", "progress", "scale", "comparison", "keyvalue",
        "list", "steps", "table", "chart", "canvas", "map", "flashcard", "callout", "accordion", "tabs", "quiz",
        "pressable", "button", "chips", "toggle", "slider", "stepper", "textfield", "numberfield", "picker", "segmented"
    ]

    public static func canonicalType(_ raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "vstack", "col", "column": return "stack"
        case "hstack": return "row"
        case "zstack", "overlay": return "layers"
        case "website", "weblink", "linkcard": return "link"
        case "wrap": return "flow"
        case "each", "foreach": return "repeat"
        case "tag", "pill": return "badge"
        case "stat", "kpi": return "metric"
        case "properties", "kv": return "keyvalue"
        case "timeline": return "steps"
        case "alert", "banner": return "callout"
        case "disclosure", "collapse": return "accordion"
        case "radiogroup", "choices", "select", "radio": return "chips"
        case "poll": return "quiz"
        case "input", "textarea": return "textfield"
        case "numericinput", "numberinput", "decimalfield": return "numberfield"
        case "clickable": return "pressable"
        default: return raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
    }

    public static func normalize(_ node: UIValue, depth: Int = 0) -> UIValue {
        guard depth < 18, case .object(var obj) = node else { return node }
        if let rawType = obj["type"]?.string, !rawType.isEmpty {
            let type = canonicalType(rawType)
            obj["type"] = .string(type)
            GenUIProjection.normalize(type, fields: &obj)
            if rawType.lowercased() == "poll" { obj["mode"] = .string("poll"); obj["graded"] = .bool(false) }

            // Normalize subjective-choice quiz at AST level: strip fabricated answer keys so it never grades wrong.
            if type == "quiz", GenUIQuizEvaluator.isSubjectiveChoice(from: .object(obj), resolve: { $0?.string ?? "" }) {
                obj["graded"] = .bool(false)
                obj["mode"] = .string("choice")
                obj.removeValue(forKey: "answer")
                obj.removeValue(forKey: "answers")
                obj.removeValue(forKey: "correct")
                if case .array(let opts)? = obj["options"] {
                    obj["options"] = .array(opts.map { opt in
                        guard case .object(var o) = opt else { return opt }
                        o.removeValue(forKey: "correct")
                        o.removeValue(forKey: "isCorrect")
                        return .object(o)
                    })
                }
            }
        }

        if case .array(let children)? = obj["children"] {
            obj["children"] = .array(children.map { normalize($0, depth: depth + 1) })
        }
        if let template = obj["template"] {
            obj["template"] = normalize(template, depth: depth + 1)
        }
        if case .array(let tabs)? = obj["tabs"] ?? obj["items"], obj["type"]?.string == "tabs" {
            let normalizedTabs: [UIValue] = tabs.map { tab in
                guard case .object(var t) = tab else { return tab }
                if case .array(let tc)? = t["children"] {
                    t["children"] = .array(tc.map { normalize($0, depth: depth + 1) })
                }
                return .object(t)
            }
            if obj["items"] != nil { obj["items"] = .array(normalizedTabs) }
            else { obj["tabs"] = .array(normalizedTabs) }
        }
        if case .array(let rows)? = obj["rows"], obj["type"]?.string == "table" {
            obj["rows"] = .array(rows.map { row in
                guard case .array(let cells) = row else { return row }
                return .array(cells.map { cell in
                    if case .object(let co) = cell, co["type"] != nil { return normalize(cell, depth: depth + 1) }
                    return cell
                })
            })
        }
        return .object(obj)
    }
}

public enum GenUIValidator {
    public struct AuditReport: Equatable, Sendable {
        public var unknownTypes: [String] = []
        public var unknownFunctions: [String] = []
        public var unguardedSubjectiveQuizzes: Int = 0
        public var deadInputs: [String] = []
        public var nodeCount: Int = 0

        public var isClean: Bool {
            unknownTypes.isEmpty && unknownFunctions.isEmpty && unguardedSubjectiveQuizzes == 0 && deadInputs.isEmpty
        }
    }

    public static func audit(_ doc: GenUIDocument) -> AuditReport {
        var report = AuditReport()
        var boundInputs: [String] = []
        var referencedKeys: Set<String> = []
        var hasOutboundAction = false
        let inputTypes: Set<String> = ["chips", "toggle", "slider", "stepper", "textfield", "numberfield", "picker", "segmented", "map"]

        func scanExpressions(in value: UIValue) {
            switch value {
            case .string(let s):
                var rest = Substring(s)
                while let open = rest.range(of: "{{") {
                    guard let close = rest[open.upperBound...].range(of: "}}") else { break }
                    let expr = String(rest[open.upperBound..<close.lowerBound])
                    for fn in UIExpression.calledFunctions(in: expr) where !UIExpression.knownFunctions.contains(fn) {
                        if !report.unknownFunctions.contains(fn) { report.unknownFunctions.append(fn) }
                    }
                    if let toks = UIExpression.tokenize(expr) {
                        for (idx, tok) in toks.enumerated() {
                            if case .ident(let id) = tok {
                                let isCall = idx + 1 < toks.count && toks[idx + 1] == .lparen
                                if !isCall {
                                    let clean = id.hasPrefix("$") ? String(id.dropFirst()) : id
                                    referencedKeys.insert(clean)
                                }
                            }
                        }
                    }
                    rest = rest[close.upperBound...]
                }
            case .array(let arr):
                arr.forEach(scanExpressions)
            case .object(let obj):
                for (k, v) in obj where k != "type" {
                    if k == "fn", case .string(let fnExpr) = v {
                        for fn in UIExpression.calledFunctions(in: fnExpr) where !UIExpression.knownFunctions.contains(fn) {
                            if !report.unknownFunctions.contains(fn) { report.unknownFunctions.append(fn) }
                        }
                        if let toks = UIExpression.tokenize(fnExpr) {
                            for tok in toks {
                                if case .ident(let id) = tok { referencedKeys.insert(id) }
                            }
                        }
                    } else {
                        scanExpressions(in: v)
                    }
                }
            default:
                break
            }
        }

        func scanAction(_ action: UIValue?) {
            guard let action else { return }
            if let arr = action.array { arr.forEach { scanAction($0) }; return }
            guard case .object(let o) = action else { return }
            let kind = (o["type"]?.string ?? "").lowercased()
            if kind == "send" || kind == "tool" || o["send"] != nil || o["tool"] != nil { hasOutboundAction = true }
            if let key = o["key"]?.string, !key.isEmpty { referencedKeys.insert(key) }
        }

        func walk(_ node: UIValue, depth: Int) {
            guard depth < 18, case .object(let o) = node else { return }
            report.nodeCount += 1
            let rawType = o["type"]?.string ?? ""
            if !rawType.isEmpty {
                let canonical = GenUINormalizer.canonicalType(rawType)
                if !GenUINormalizer.canonicalTypes.contains(canonical) && !report.unknownTypes.contains(canonical) {
                    report.unknownTypes.append(canonical)
                }
                if inputTypes.contains(canonical), let bind = o["bind"]?.string, !bind.isEmpty {
                    boundInputs.append(bind)
                }
                if canonical == "canvas" {
                    if let bx = o["bindX"]?.string, !bx.isEmpty { boundInputs.append(bx) }
                    if let by = o["bindY"]?.string, !by.isEmpty { boundInputs.append(by) }
                }
                if canonical == "quiz" {
                    let isSubj = GenUIQuizEvaluator.isSubjectiveChoice(from: node) { $0?.string ?? "" }
                    let keys = GenUIQuizEvaluator.correctSet(from: node) { $0?.string ?? "" }
                    if isSubj && !keys.isEmpty { report.unguardedSubjectiveQuizzes += 1 }
                }
                if canonical == "button" || canonical == "pressable" { scanAction(o["action"] ?? o["onTap"]) }
                if canonical == "list", let items = o["items"]?.array {
                    for it in items { scanAction(it["action"]) }
                }
            }
            for (k, v) in o where k != "children" && k != "template" && k != "tabs" {
                scanExpressions(in: v)
            }
            if let children = o["children"]?.array { children.forEach { walk($0, depth: depth + 1) } }
            if let template = o["template"] { walk(template, depth: depth + 1) }
            if let tabs = (o["items"] ?? o["tabs"])?.array, o["type"]?.string == "tabs" {
                for tab in tabs {
                    tab["children"]?.array?.forEach { walk($0, depth: depth + 1) }
                }
            }
            if o["type"]?.string == "table", let rows = o["rows"]?.array {
                for row in rows {
                    row.array?.forEach { cell in
                        if case .object(let co) = cell, co["type"] != nil { walk(cell, depth: depth + 1) }
                    }
                }
            }
        }

        // IT1225-COMPOSE (GenUIWireProtocol.swift). A state-driven palette is
        // a legitimate consumer of inputs and uses the same pure expressions.
        if let theme = doc.theme { scanExpressions(in: theme) }
        walk(doc.root, depth: 0)
        if !hasOutboundAction {
            for key in boundInputs where !referencedKeys.contains(key) {
                if !report.deadInputs.contains(key) { report.deadInputs.append(key) }
            }
        }
        return report
    }
}

// MARK: - Structural State Key & Action ID Resolution

public enum GenUIKeyResolver {
    public static func stateKey(bind: String, nodeId: String?, prefix: String, path: String) -> String {
        let trimmedBind = bind.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedBind.isEmpty { return trimmedBind }
        if let rawId = nodeId?.trimmingCharacters(in: .whitespacesAndNewlines), !rawId.isEmpty {
            return "\(prefix)_\(rawId)"
        }
        return "\(prefix)_\(path)"
    }

    public static func actionId(nodeId: String?, kind: String, path: String, label: String) -> String {
        if let rawId = nodeId?.trimmingCharacters(in: .whitespacesAndNewlines), !rawId.isEmpty {
            return rawId
        }
        return "\(kind):\(path):\(label)"
    }
}

// MARK: - Quiz Evaluator

public enum GenUIQuizEvaluator {
    public struct Option: Identifiable, Equatable, Sendable {
        public let id: String
        public let label: String
        public let feedback: String

        public init(id: String, label: String, feedback: String) {
            self.id = id; self.label = label; self.feedback = feedback
        }
    }

    public static func normalizeKey(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count == 1 { return trimmed.uppercased() }
        if let first = trimmed.first, first.isLetter, trimmed.count >= 2 {
            let second = trimmed[trimmed.index(after: trimmed.startIndex)]
            if second == "." || second == "、" || second == ")" || second == ":" || second == " " {
                return String(first).uppercased()
            }
        }
        return trimmed
    }

    public static func options(from node: UIValue, resolve: (UIValue?) -> String) -> [Option] {
        let rawOptions = node["options"]?.array ?? node["choices"]?.array ?? []
        return rawOptions.prefix(12).map { item in
            if case .object = item {
                let label = resolve(item["label"] ?? item["text"] ?? item["value"])
                let rawId = resolve(item["id"] ?? item["value"])
                let id = rawId.isEmpty ? label : rawId
                let primaryFeedback = resolve(item["feedback"] ?? item["reason"] ?? item["note"])
                let inlineExplanation = resolve(item["explanation"] ?? item["analysis"])
                let feedback: String = {
                    if primaryFeedback.isEmpty { return inlineExplanation }
                    if inlineExplanation.isEmpty || primaryFeedback.contains(inlineExplanation) { return primaryFeedback }
                    return primaryFeedback + "\n" + inlineExplanation
                }()
                return Option(id: id, label: label.isEmpty ? id : label, feedback: feedback)
            } else {
                let text = resolve(item)
                return Option(id: text, label: text, feedback: "")
            }
        }
    }

    public static func correctSet(from node: UIValue, resolve: (UIValue?) -> String) -> Set<String> {
        if let arr = (node["answers"] ?? node["answer"] ?? node["correct"])?.array {
            let parsed = Set(arr.map { normalizeKey(resolve($0)) }.filter { !$0.isEmpty })
            if !parsed.isEmpty { return parsed }
        }
        let single = resolve(node["answer"] ?? node["correct"])
        if !single.isEmpty { return [normalizeKey(single)] }
        // Support option-level `correct: true` / `isCorrect: true` flags when quiz-level `answer` is omitted.
        let rawOptions = node["options"]?.array ?? node["choices"]?.array ?? []
        let flagged = rawOptions.compactMap { item -> String? in
            guard case .object = item else { return nil }
            guard (item["correct"]?.truthy == true) || (item["isCorrect"]?.truthy == true) else { return nil }
            let rawId = resolve(item["id"] ?? item["value"] ?? item["label"] ?? item["text"])
            return rawId.isEmpty ? nil : normalizeKey(rawId)
        }
        return Set(flagged)
    }

    // IT-1224-CARDS (GenUIProjection.swift). Only a single unambiguous, locally
    // graded answer can opt in. Preference selections still need explicit confirmation.
    public static func checksOnSelection(_ node: UIValue, options: [Option], correctSet: Set<String>,
                                         isMultiple: Bool, isSubjective: Bool) -> Bool {
        guard node["immediateFeedback"] == .bool(true), !isSubjective, !isMultiple,
              correctSet.count == 1 else { return false }
        return options.filter { isOptionCorrect($0, correctSet: correctSet) }.count == 1
    }

    public static func isOptionCorrect(_ option: Option, correctSet: Set<String>) -> Bool {
        correctSet.contains(normalizeKey(option.id)) || correctSet.contains(normalizeKey(option.label))
    }

    public static func isSelectionCorrect(selected: Set<String>, correctSet: Set<String>) -> Bool {
        guard !correctSet.isEmpty else { return false }
        return Set(selected.map { normalizeKey($0) }) == correctSet
    }

    public static func feedbackForSelection(_ selected: Set<String>, options: [Option]) -> String {
        options
            .filter { selected.contains($0.id) }
            .map(\.feedback)
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    public static func isSubjectiveChoice(from node: UIValue, resolve: (UIValue?) -> String) -> Bool {
        if case .bool(false) = node["graded"] { return true }
        let mode = resolve(node["mode"]).lowercased()
        if mode == "choice" || mode == "picker" || mode == "poll" { return true }
        let submit = resolve(node["submitLabel"]).lowercased()
        if ["播放", "发送", "确认选择", "选这", "play", "send"].contains(where: { submit.contains($0) }) {
            return true
        }
        let question = resolve(node["question"] ?? node["prompt"] ?? node["title"])
        let subtitle = resolve(node["subtitle"] ?? node["tag"])
        let explanation = resolve(node["explanation"] ?? node["analysis"])
        let qLower = question.lowercased()
        let triviaGuard = ["演唱者", "原唱", "作者", "发行", "歌词", "属于", "正确", "错误", "是谁", "等于", "斜边", "方程"].contains { qLower.contains($0) }
        if !triviaGuard {
            let mediaPickers = ["想先听", "想听哪", "哪一首", "选一首", "听哪首", "直接播放", "立刻播放", "为你播放", "帮你播放", "点选后我会"]
            let combined = "\(subtitle) \(question) \(explanation)".lowercased()
            if mediaPickers.contains(where: { combined.contains($0) }) {
                return true
            }
            let preferencePickers = ["你想吃哪", "想去哪家", "选哪家", "选哪个方案", "你更喜欢哪", "想先做哪", "想看哪", "挑选一个", "选择你喜欢"]
            let handoffs = ["我会立刻", "选中后点下面", "帮你执行", "为你安排", "点击下方按钮"]
            let examGuard = ["考点", "测验", "练习", "考试", "单选", "多选"].contains { combined.contains($0) }
            if !examGuard && (preferencePickers.contains(where: { combined.contains($0) }) || handoffs.contains(where: { combined.contains($0) })) {
                return true
            }
        }
        return false
    }
}

// MARK: - Intent-Aware UI Contract Router (M4)

public enum GenUICreativeQuality {
    // IT-1224-CLASS (GenUIProjection.swift). Model-authored feedback and its
    // icon need the same condition. Native UI cannot infer success from prose.
    public static let instruction = """
    筛选、判题和计算时，标题、图标、颜色随结果同步变化。空结果或未知用中性提示，不显示成功对勾。原生 callout 可用 "tone":"{{if(found,'success','info')}}"。
    【设计质量】先理解用户希望看懂、比较或完成什么，再选内容结构、图形和交互，最后定风格；合理默认模糊设计细节，无须额外询问。视觉必须承载真实信息：导图呈现层级与联系，历程呈现时序与转折，物体或过程的变化应反映结构、位置、状态或机制，不能只改标签、颜色或用卡片代替图解。区分示意、估算与事实；单位、比例、因果、来源须诚实。HTML/SVG/Canvas/原生组件自由选用，不强制某种形式。优先让实际 280–430px 聊天预览看清主体和主要操作，适配全屏、深浅色、长文字；控件真实联动，避免遮挡与无意溢出。用精炼且完整的作品交付，保留输出预算给成品，避免长篇设计自述与未完成代码。可按需阅读 generative_ui、web_design_taste、web_artifact 与 creative_assets。遇到陌生技术、当前设计或真实素材需求，主动比较真实公开资料；可调用 web_search、image_search、asset_search，仅使用国内来源，先复用已就绪的国内素材；未命中搜索国内资源，核对来源和许可后 asset_download，不访问境外素材；不必从零绘制所有对象。简单任务不强制搜索。
    """

    // Shared deeper methods for the on-demand design skill and remote agent.
    public static let designMethods = """
    # 通用视觉设计方法（按任务灵活使用，不要求输出规划卡，不需要额外模型轮次）

    ## 1. Design Intelligence · 认知与内容
    从用户要获得的认识、任务结果或情绪出发，确定唯一主视觉焦点与必要的内容。识别内容是层级、时序、比较、因果、空间结构、过程还是操作。优先用用户熟悉的语言和概念组织；将细节放在需要它的位置，不把所有事实装进等权重卡片。模糊请求由你选择合适的艺术方向和复杂度。不要把自己设计的副主题取代用户原目标。

    ## 2. Visual Intelligence · 信息编码与图形表达
    以内容决定构图。以下是可选表达方法，不是模板或固定组件：
    - 层级/组成：树、嵌套区域或可展开的节点；位置、分组和连接体现父子关系。不是每个分支都用一个 Tab 隐藏。
    - 时间/变化：有真实顺序与单位的主轴、分段、关键节点或并列小图；非比例轴明确标注，必要时提供局部放大或阶段跳转。不能用类别折线伪装时间趋势。
    - 因果/流程：明确方向与关系标签；分支、汇聚和反馈环按实际关系排列，避免把时间先后误当因果。
    - 数量/比较：相同单位和共同基线优先；位置/长度便于精确比较，面积与颜色需恰当的标尺。估算、未知和真实测量区分。
    - 空间/物体：表现轮廓、部件、相对位置、材质、尺度和真实变化；当用户要观察内部机制时可用剖面、爆炸图、局部放大或交互分层。二维精确图能说明问题时无需强上 3D；需要旋转、遮挡或三维关系时再选择投影、Canvas 或合适的渲染实现。
    - 状态演示：先定义每个可观察状态的真实区别，再决定绘图参数。以生长、移动、分离、流动、结构改变等有意义变化表达过程，颜色作为补充，不用同一组任意斑块换色冒充不同状态。
    - 主题图形应可辨认：用适合内容的真实资料、矢量轮廓、路径、纹理或程序生成几何；不编造图像链接，不将示意插画冒充真实测绘或模拟。无需照片时优先清晰的设计图；不能准确重建的细节明确称为示意。

    ## 3. Design Taste · 艺术指导
    按主题决定构图、视觉密度、字体分工、色彩语义、比例与材质；允许简约、杂志式、工程图、自然史图谱、沉浸式或其他合适风格。主体有足够空间，文字与图的阅读路径自然，留白与对齐服务于关系，配色不牺牲可读性。不要默认营销网站 Hero、统计徽章、大量玻璃卡片或泛用渐变；也不要把反模板感等同于一律暗色、衬线字与小号英文。只在动效能表达运动、转折、反馈、空间层级或必要氛围时使用。保留用户明确指定的风格。

    ## 4. Design Engineering · 可复用实现参考
    复杂作品宜分离事实数据、语义映射、图形渲染与界面控制；简单图可以直接实现。以下为可组合的原语和最小正确做法，非固定页面：
    - 节点图：数据为 nodes(id,label) 与 edges(from,to,label)，由布局计算节点边界和边路径；连接线落在节点边缘，长文字换行，不让缩放把字变成不可读的小点。SVG viewBox、原生 canvas 或 HTML 布局都可实现。
    - 过程图：每个 state 含有要表达的几何、对象、位置或量值，render(state) 更新真正的视觉结构；例如流向用路径与箭头，剖面用可切换的层，物体演变用不同轮廓或遮罩，而非固定 shape 只变 fill。连续插值必须有意义；未知的连续形态不用伪精确插值。
    - 数据映射：选择唯一内部单位；同一单位做范围判断、事件比较、坐标映射，只在显示边界换单位。对线性轴可用 x = width * (value-min)/(max-min)，反算 value = min + x/width*(max-min)；核对起点、中点、终点、逆变换及分段边界。非线性映射独立注明并测试。使用可验证的数据，不硬猜数值。
    - 图形技术：SVG 适合精确路径、标签、图层和缩放；Canvas 适合大量连续绘制或粒子；HTML/CSS 适合排版、语义内容与触控；原生组件适合系统一致的交互。选择能完整实现且运行环境支持的技术，按需要组合；不要因为图形难画就退化为无关的色块。
    - 交互：控制与图形读取同一状态，变化后更新图形、数值和说明；触控热区、键盘焦点、可读的状态标签和减少动态效果设置按适用性考虑。状态持久化、分享链接与复杂动效仅在有实际价值且运行环境支持时加入。
    - 移动端：实际预览可能是窄且矮的嵌入窗口，主体与核心控制优先。通过正常文档流、弹性布局、自适应尺寸和局部画布避免固定底栏遮挡；不用隐藏 overflow 掩盖布局问题。测试 280–430px 及全屏，深浅色、长中文和大字号。不能为了首屏塞满而缩小到难以阅读。

    ## 5. Design Quality · 交付标准
    语义：图真正传达了关系或变化吗？与用户需求一致吗？只看画面、不读大段文字时是否仍能获得重要认识？
    视觉：主体可辨认、层级清楚、比例与对比合理吗？真实内容优先于装饰；示意和非比例明确标识。
    功能：操作真正改变相应内容吗？边界、单位、空值、初始状态和复位正确吗？触控、深浅色、窄屏无遮挡吗？
    工程：输出有效且闭合、依赖可用、无占位、无死控件。先完成可运行的核心图形与交互，再加次要内容；不要把生成预算耗在反复规划、整段代码预演或不必要的复杂装饰上。若预算紧张，收敛范围而不牺牲核心语义和完整性。可以使用已有工具实际核验；没有运行或事实验证时，不声称测试通过。
    这些是设计判断与自查参考，不是强制评分门槛、固定作品类型或工具选择规则。
    """
}

// IT-1224-R (AppleSkills/FileSkills.swift). The wire validator, web recovery and
// both streaming and saved messages must agree on the deliverable. A code
// example cannot open a second card or web preview inside its own fence.
public enum GenUIFence: Sendable {
    case card, web, svg, code

    public static func kind(language: String, source: String) -> Self {
        let tag = language.split(whereSeparator: \.isWhitespace).first?.lowercased() ?? ""
        switch tag {
        case "italk-ui", "italkui", "genui", "ui-json": return .card
        case "italk-html", "italk-web", "html-preview", "web-artifact", "artifact-html": return .web
        case "italk-svg": return .svg
        case "html", "htm": return WebArtifactIntegrity.isFullHTMLDocument(source: source) ? .web : .code
        default: return .code
        }
    }

    struct Block {
        let range: Range<String.Index>
        let source: String
        let kind: GenUIFence
        let language: String
        let closed: Bool
    }

    /// Scan actual top-level fenced artifacts, skipping ordinary code examples.
    /// Standard html fences qualify only when they contain a whole document.
    static func blocks(in text: String, includeCode: Bool = false) -> [Block] {
        var result: [Block] = []
        var cursor = text.startIndex
        var open: (start: String.Index, body: String.Index, marker: Character, width: Int, language: String)?
        func append(_ f: (start: String.Index, body: String.Index, marker: Character, width: Int, language: String),
                    until end: String.Index, rangeEnd: String.Index, closed: Bool) {
            let source = String(text[f.body..<end])
            let kind = Self.kind(language: f.language, source: source)
            if includeCode || kind != .code {
                result.append(.init(range: f.start..<rangeEnd, source: source, kind: kind, language: f.language, closed: closed))
            }
        }
        while cursor < text.endIndex {
            // IT1225-UIReality (apps/UITests/AssistantUITests.swift). Swift treats
            // CRLF as one character. Match Markdown without changing source ranges.
            let end = text[cursor...].firstIndex { $0 == "\n" || $0 == "\r\n" } ?? text.endIndex
            let next = end == text.endIndex ? end : text.index(after: end)
            let line = text[cursor..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            if let marker = line.first, marker == "`" || marker == "~" {
                let width = line.prefix { $0 == marker }.count
                if width >= 3 {
                    let rest = line.dropFirst(width).trimmingCharacters(in: .whitespaces)
                    if let f = open {
                        if f.marker == marker && width >= f.width && rest.isEmpty {
                            append(f, until: cursor, rangeEnd: end, closed: true)
                            open = nil
                        }
                    } else if text[cursor..<end].prefix(while: { $0 == " " || $0 == "\t" }).count < 4 {
                        open = (cursor, next, marker, width, rest)
                    }
                }
            }
            cursor = next
        }
        if let f = open { append(f, until: text.endIndex, rangeEnd: text.endIndex, closed: false) }
        return result
    }

}

/// Conservative structural check for explicit web artifacts, not a visual
/// quality gate. HTML fragments are allowed; a declared full document must
/// be complete. Raw-text elements cannot be left open.
public enum WebArtifactIntegrity {
    /// Distinguish a whole generated web page from an ordinary HTML snippet.
    /// Only inspect the opening tags, so this is also usable during streaming.
    public static func isFullHTMLDocument(source: String) -> Bool {
        let prefix = String(source.prefix(4096)).replacingOccurrences(of: #"(?is)<!--.*?-->"#, with: "", options: .regularExpression)
        return prefix.range(of: #"(?is)^\s*(?:<!doctype\s+html\b|<html\b)"#, options: .regularExpression) != nil
    }

    public struct Block: Sendable {
        public let range: Range<String.Index>
        public let source: String
        public let svg: Bool
        public let closed: Bool
        public var complete: Bool { WebArtifactIntegrity.issue(source: source, svg: svg) == nil }
        public var fence: String { (svg ? "```italk-svg\n" : "```italk-html\n") + source.trimmingCharacters(in: .whitespacesAndNewlines) + "\n```" }
    }

    public static func blocks(in text: String) -> [Block] {
        GenUIFence.blocks(in: text).compactMap { block in
            guard block.kind == .web || block.kind == .svg else { return nil }
            return Block(range: block.range, source: block.source, svg: block.kind == .svg, closed: block.closed)
        }
    }
    public static func issue(source: String, svg: Bool = false) -> String? {
        let text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "empty_source" }
        if svg {
            guard text.range(of: #"(?is)<svg\b"#, options: .regularExpression) != nil,
                  text.range(of: #"(?is)</svg\s*>\s*$|<svg\b[^>]*?/\s*>\s*$"#, options: .regularExpression) != nil else {
                return "incomplete_svg"
            }
            return nil
        }
        // Remove complete comments and raw-text elements before inspecting
        // structure. Markup-looking strings inside a script are not tags.
        let markup = text.replacingOccurrences(of: #"(?is)<!--.*?-->|<(script|style)\b[^>]*>.*?</\1\s*>"#, with: "", options: .regularExpression)
        if markup.range(of: #"(?is)<(?:script|style)\b"#, options: .regularExpression) != nil {
            return "unclosed_raw_text"
        }
        let full = isFullHTMLDocument(source: markup)
        if full && markup.range(of: #"(?is)</html\s*>\s*$"#, options: .regularExpression) == nil {
            return "incomplete_document"
        }
        return nil
    }
}

public enum GenUIIntentRouter {
    public enum Category: String, Equatable, Sendable, CaseIterable {
        case choicePicker
        case examQuiz
        case calculatorTool
        case tripMap
        case visualExplain
        case knowledgeDiagram
        case comparison
        case webFrontend
        case htmlSource
        case cardAndWeb
        case motionVideo
        case general
    }

    public static func classify(_ prompt: String) -> Category {
        let p = prompt.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !p.isEmpty else { return .general }

        let motionKeys = ["remotion", "编程视频", "动效视频", "动态海报", "片头动画", "宣传片动画", "数据动画视频", "kinetic typography", "motion graphic", "motion video"]
        if motionKeys.contains(where: { p.contains($0) }) { return .motionVideo }

        let webKeys = ["做个网站", "做一个网站", "做个网页", "做一个网页", "设计前端", "前端页面", "网页版", "落地页", "landing page", "h5页面", "交互网页", "旅游攻略网页", "旅游攻略页", "个人主页", "html页面", "小游戏网页", "web app"]
        // IT-1224-R (FileSkills.swift). A delivery format is independent of
        // the subject. These hints never gate the catalogue or the renderer.
        func includes(_ phrases: [String]) -> Bool { phrases.contains { p.contains($0) } }
        let html = p.range(of: #"(?<![a-z])html5?(?![a-z])"#, options: .regularExpression) != nil
        let skipWeb = includes(["不要html", "不要 html", "不用html", "不用 html", "不需要 html", "不要网页", "不要做成网页", "no html", "without html", "do not use html"])
        let sourceOnly = includes(["只要源码", "只要代码", "只给源码", "只给代码", "只输出代码", "不要运行", "不要预览", "source only", "code only", "no preview"])
        if html && !skipWeb && sourceOnly { return .htmlSource }
        let inline = includes(["原生卡片", "原生交互卡片", "交互式卡片", "native card", "inline card"])
        let export = includes(["导出", "另存", "下载", "export", "download", "standalone", "单文件"])
        let web = (html && (export || includes(["用html", "用 html", "输出", "生成", "制作", "写一个", "做一个", "create", "build", "make", "in html", "as html"])))
            || webKeys.contains(where: { p.contains($0) })
            || (includes(["生成", "制作", "设计", "创建", "搭建", "create", "build", "make", "export", "导出"]) &&
                includes(["网站", "网页", "web page", "website"]))
        if !skipWeb && web {
            if inline && (export || includes(["同时", "再给", "另给", "both ", " and "])) { return .cardAndWeb }
            if !inline { return .webFrontend }
        }
        let knowledgeKeys = ["思维导图", "知识图谱", "概念图", "演化历程", "演变历程", "时间轴", "信息图", "mind map", "mindmap", "concept map", "knowledge graph", "timeline", "infographic"]
        if knowledgeKeys.contains(where: { p.contains($0) }) { return .knowledgeDiagram }

        let examKeys = ["出题", "测验", "练习题", "考考我", "刷题", "单选题", "多选题", "选择题", "小测", "真题", "模拟题", "quiz", "test me", "exam"]
        if examKeys.contains(where: { p.contains($0) }) { return .examQuiz }

        let tripKeys = ["行程", "自驾", "一日游", "攻略", "旅游路线", "路线规划", "景点", "打卡", "地图标注", "itinerary", "road trip", "sightseeing"]
        if tripKeys.contains(where: { p.contains($0) }) { return .tripMap }

        let toolKeys = ["计算器", "分账", "aa制", "aa ", "月供", "房贷", "复利", "储蓄", "预算", "采购清单", "购物清单", "配料", "几个人吃", "换算", "倒计时", "calculator", "split the bill", "shopping list", "loan", "retirement"]
        if toolKeys.contains(where: { p.contains($0) }) { return .calculatorTool }

        let visualKeys = ["画图", "画一个", "函数图像", "正弦", "抛物线", "几何", "动态示意", "工作原理", "原理图", "流程图", "架构图", "结构图", "连接示意", "示意图", "拆解", "闪卡", "背单词", "记忆卡", "三门问题", "概率模拟", "flashcard", "diagram", "plot", "monty hall"]
        if visualKeys.contains(where: { p.contains($0) }) { return .visualExplain }

        let compareKeys = ["对比", "比较", "优缺点", "哪个好", "选哪个", "横评", "参数表", "compare", "vs ", "tradeoff"]
        if compareKeys.contains(where: { p.contains($0) }) { return .comparison }

        let choiceKeys = ["放首歌", "听什么", "推荐几首歌", "挑一首", "新歌", "歌单", "去哪吃", "吃什么", "推荐几家", "帮我选", "pick a", "recommend"]
        if choiceKeys.contains(where: { p.contains($0) }) { return .choicePicker }

        return .general
    }

    /// Optional visual examples; never restrict available renderers or tools.
    public static func promptHint(for prompt: String) -> String? {
        switch classify(prompt) {
        case .choicePicker:
            return """
            【可选界面参考：主观选择 / 点选执行】
            若要让用户挑选曲目、餐厅或下一步操作，严禁使用 `quiz`（绝不判对错）；直接用 `chips(layout:"list")` + `button(action:"send")` 或可点击 `list`：
            ```italk-ui
            {"id":"pick-item","state":{"choice":""},"root":{"type":"card","title":"想先听哪一首？","children":[{"type":"chips","bind":"choice","layout":"list","options":["许巍《蓝莲花》","赵雷《成都》"]},{"type":"button","label":"立即播放","style":"primary","disabled":"{{choice == ''}}","action":{"type":"send","text":"帮我播放 {{choice}}"}}]}}
            ```
            """
        case .examQuiz:
            return """
            【可选界面参考：知识测验题】
            可使用专用 `quiz` 组件（必填 `answer` 或多选 `answers`，每个选项写具体 `feedback` 与总结 `explanation`，多题放进同一个 `root.children` 数组）。
            """
        case .calculatorTool:
            return """
            【聊天内的实时计算】
            如果用户想直接调整参数并查看结果，优先调用 present_ui 一次，在消息内完成交互。网页预览带源码、全屏、刷新工具栏，仅当目标是网页作品、HTML 文件或定制网页时才适合。原生 numberField 支持小数、min/max、单位和实时错误提示，非法输入时不显示计算结果。state 放初值，bind 用同名键，metric 的 value 用表达式随输入重算。按需加 slider、stepper、repeat 或图表。不要照抄示例数据。
            例如单价和件数联动，可将此对象用于 document：
            {"id":"amount","state":{"price":15,"count":2},"root":{"type":"card","title":"购物小计","children":[{"type":"numberField","label":"单价","bind":"price","min":0,"unit":"元"},{"type":"stepper","label":"件数","bind":"count","min":1,"max":100},{"type":"metric","label":"小计","value":"{{format(price*count,'currency',2,'CNY')}}"}]}}
            """
        case .tripMap:
            return """
            【可选界面参考：地图行程与路线】
            可使用原生 `map` 组件（`markers:[{"label","subtitle","lat","lng","category","color"}]`, `route:true`, `bind:"stop"`）配合 `steps` / `card` 并排展示沿途站点，只标真实坐标，不杜撰实时路况。
            """
        case .visualExplain:
            return """
            【可选界面参考：可视化原理解析 / 闪卡】
            设备连接、网络架构、流程图优先用 `canvas` 原生矢量绘制：symbol(name: SF Symbol, x/y 为中心, w/h 为尺寸)、rect、arrow、line、text；画布留足边距、用 primary/secondary 适配主题，文字不要重叠。机理、函数、几何示意用 `canvas`（`grid`/`axes`/`plot`/`circle`/`line`/`arrow`/`path` 联动 `slider` 或拖拽 `bindX`/`bindY`）；概念记忆与背诵用 `carousel` + `flashcard`（`front`/`back`/`hint`）。
            """
        case .knowledgeDiagram:
            return """
            【可选创作参考：知识导图与历程图】
            先建立主题、主分支、子节点与节点之间的语义关系；有时间顺序的主题可将阶段按先后排列，在每阶段下分出关键事件、环境变化与影响。主图一眼看清全局，详细说明可展开。中心辐射、树状图、时间主轴带分支均可；在窄屏避免直接缩小桌面版，优先重排，或使用清晰标注的局部可平移/缩放图面。用真实连线连接节点边界，交叉尽量少，不用装饰性线条冒充关系。日期精度与图的时间比例须诚实。HTML/SVG/原生画布均可，不限制创作方式。
            """
        case .comparison:
            return """
            【可选界面参考：多方案对比】
            用 `table`（单元格可嵌套 `badge` 高亮结论）或 `tabs` + `grid`/`metric` 并排呈现核心指标，并明确区分工具实测数据与估算值（可加 `"provenance"` 角标）。
            """
        case .htmlSource:
            return "用户只要 HTML 源码。可使用 html-source 代码块，即使是完整的 HTML 文档也只展示源码，保留复制和高亮。"
        case .cardAndWeb:
            return """
            【同一回复同时交付两种可独立使用的结果】
            如果用户两种都要，建议在同一条最终正文中依次写出两个完整的 Markdown 围栏：
            1. italk-ui：原生卡片 JSON，根节点 root、初值 state、可编辑的 numberField 和联动 metric。
            2. italk-html：独立、可导出的单文件 HTML，包含对应的控件与本地计算逻辑。
            两边使用一致的数据、单位和计算规则。单独调用 present_ui 会直接结束这一轮，只有卡片，不能替代另一个交付物。
            """
        case .webFrontend:
            return """
            【可选界面参考：可运行网页前端（Web Artifact）】
            可参考 `web_design_taste` 与 `web_artifact` 技能，先解决内容与主视觉的语义表达，再决定构图、图形技术和交互。输出完整单文件 ` ```italk-html `（内联 CSS/JS、带 `<title>`、适配 iPhone 390px 宽与暗黑模式、零死链图片）；iTalk 会在客户端直接运行预览并支持全屏体验与导出 `.html`。
            """
        case .motionVideo:
            return """
            【可选界面参考：Remotion 编程视频（标准 MP4 输出）】
            可参考 `remotion_video` 与 `motion_design` 技能：严格按帧驱动编写 Remotion React/TSX（`useCurrentFrame`/`spring`/`interpolate`，禁 CSS 动画），在 Mac 端用 `npx remotion render ... out/video.mp4 --codec h264 --pixel-format yuv420p` 渲染出真实 MP4 后，用 ` ```italk-video `（`{"path":"...mp4","title":"..."}` 或 `{"url":"https://...mp4"}`）呈现，用户点击即可用 iOS 官方原生播放器（AVPlayerViewController）直接播放。
            """
        case .general:
            return nil
        }
    }
}


/// URL policy shared by native chat links and favicon lookup. Only the origin is sent for artwork.
public enum GenUIWebLink {
    public static func destination(_ source: String) -> URL? {
        let raw = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, raw.utf8.count <= 4096,
              raw.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              let c = URLComponents(string: raw), c.scheme?.lowercased() == "https",
              let host = c.host, !host.isEmpty, c.user == nil, c.password == nil else { return nil }
        return c.url
    }
    public static func favicon(_ source: String) -> URL? {
        guard let url = destination(source), let host = url.host?.lowercased(),
              url.port == nil || url.port == 443,
              host.range(of: #"^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{1,62}$"#, options: .regularExpression) != nil,
              ![".local", ".localhost", ".internal", ".lan", ".home", ".test", ".invalid", ".example", ".onion"].contains(where: { host.hasSuffix($0) }),
              !["example.com", "example.net", "example.org"].contains(host) else { return nil }
        var origin = URLComponents(); origin.scheme = "https"; origin.host = host; origin.path = "/favicon.ico"
        return origin.url
    }
}


/// Optional authored source metadata. Confidence is a claim by the author, not runtime verification.
public struct GenUIProvenance: Sendable, Equatable {
    public let source: String
    public let url: URL?
    public let time: String?
    public let confidence: Double?
    public init?(_ value: UIValue?) {
        guard case .object(let fields)? = value, let source = fields["source"]?.string, !source.isEmpty else { return nil }
        self.source = String(source.prefix(120))
        self.url = fields["url"].flatMap { GenUIWebLink.destination($0.string) }
        self.time = fields["time"].map { String($0.string.prefix(80)) }
        self.confidence = fields["confidence"]?.number.flatMap { $0.isFinite && (0...1).contains($0) ? $0 : nil }
    }
}


// A bounded projection of actual edited state, never a dump of initial card values.
// Anonymous native input keys are meaningful; arbitrary nested values must pass secret checks too.
public enum GenUIEditedStateProjection {
    private static func safe(_ key: String, _ value: UIValue, depth: Int = 0) -> Bool {
        guard depth < 8, key.count <= 150 else { return false }
        let folded = key.lowercased().filter { $0.isLetter || $0.isNumber }
        guard !["password", "passwd", "secret", "apikey", "token", "privatekey", "credential", "密码", "口令", "密钥"].contains(where: { folded.contains($0) }),
              !SecretScanner.looksSecret(key + ": " + value.string) else { return false }
        switch value {
        case .object(let fields): return fields.count <= 40 && fields.allSatisfy { safe($0.key, $0.value, depth: depth + 1) }
        case .array(let values): return values.count <= 40 && values.allSatisfy { safe(key, $0, depth: depth + 1) }
        case .number(let number): return number.isFinite
        default: return true
        }
    }
    // IT1225-UIReality (apps/UITests/AssistantUITests.swift). The model reads
    // this as text. Preserve the store's most-recently-edited document first,
    // even when random turn UUIDs sort differently. Keep the existing JSON map
    // and encode both IDs and values with Foundation, sorting only inner keys.
    public static func encode(_ cards: [(id: String, values: [String: UIValue])]) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var output = "{"
        var included = Set<String>()
        for card in cards.prefix(30) {
            guard included.count < 3 else { break }
            guard card.id.count <= 250, !included.contains(card.id),
                  let encodedID = try? encoder.encode(card.id) else { continue }
            let prefix = (included.isEmpty ? "" : ",") + String(decoding: encodedID, as: UTF8.self) + ":"
            let available = min(1200, 1800 - output.utf8.count - prefix.utf8.count - 1)
            guard available > 2 else { continue }
            var accepted: [String: UIValue] = [:]
            var encodedValues: Data?
            for key in card.values.keys.sorted() {
                guard let value = card.values[key], safe(key, value) else { continue }
                // Do not propagate visual chrome or quiz submission bookkeeping.
                if ["_acc_", "_tabs_", "_flashcard_"].contains(where: { key.hasPrefix($0) }) || key.hasSuffix("_sub") { continue }
                var candidate = accepted; candidate[key] = value
                guard let bytes = try? encoder.encode(candidate), bytes.count <= available else { continue }
                accepted = candidate
                encodedValues = bytes
            }
            guard let encodedValues else { continue }
            output += prefix + String(decoding: encodedValues, as: UTF8.self)
            included.insert(card.id)
        }
        return included.isEmpty ? nil : output + "}"
    }
}
