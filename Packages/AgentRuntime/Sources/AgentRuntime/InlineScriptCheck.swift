import Foundation
#if canImport(JavaScriptCore) && !os(watchOS)
import JavaScriptCore
#endif

// IT1225-Workspace (GenUIWireProtocol.swift). A closed script can still fail
// to parse. Check only unambiguous inline classic scripts on finalized turns.
// Never evaluate the source or register app objects in the parser context.
enum InlineScriptCheck {
    static func failed(_ source: String) -> Bool {
        #if canImport(JavaScriptCore) && !os(watchOS)
        guard source.utf8.count <= 200_000, source.localizedCaseInsensitiveContains("<script"),
              !source.localizedCaseInsensitiveContains("<template"),
              let tags = try? NSRegularExpression(
                pattern: #"(?is)<!--.*?-->|<(style|textarea|title|noscript|script)\b((?:[^>"']|"[^"]*"|'[^']*')*)>(.*?)</\1\s*>|<(?:[^>"']|"[^"]*"|'[^']*')*>"#),
              let parser = JSGlobalContextCreate(nil) else { return false }
        defer { JSGlobalContextRelease(parser) }
        var invalid = false
        var count = 0
        tags.enumerateMatches(in: source, range: NSRange(source.startIndex..., in: source)) { match, _, stop in
            guard let match, let tag = Range(match.range(at: 1), in: source),
                  source[tag].lowercased() == "script",
                  let attributes = Range(match.range(at: 2), in: source),
                  let body = Range(match.range(at: 3), in: source) else { return }
            let attrs = source[attributes].trimmingCharacters(in: .whitespacesAndNewlines)
            // External scripts, JSON data blocks and modules have different grammars.
            guard attrs.isEmpty || attrs.range(of: #"(?i)^type\s*=\s*["'](?:text|application)/javascript["']$"#,
                                                options: .regularExpression) != nil else { return }
            count += 1
            if count > 32 { stop.pointee = true; return }
            guard let script = JSStringCreateWithCFString(String(source[body]) as CFString) else { return }
            defer { JSStringRelease(script) }
            if !JSCheckScriptSyntax(parser, script, nil, 1, nil) {
                invalid = true
                stop.pointee = true
            }
        }
        return invalid
        #else
        return false
        #endif
    }
}
