import Foundation

// IT1225-ModelUI (apps/iOS/GenerativeUISkill.swift). A complete document
// takes the same renderer route whether it arrived in prose or a tool call.
// Never run partially reconstructed JavaScript as a recovered native tree.
public struct AuthoredWebDocument: Sendable {
    public let source: String
    public let svg: Bool
    public static func isWeb(_ value: JSONValue) -> Bool {
        guard let format = value["format"]?.string?.lowercased() else { return false }
        return format == "html" || format == "svg"
    }
    public init?(_ value: JSONValue) {
        guard Self.isWeb(value), value["root"] == nil, value["type"] == nil,
              let source = value["source"]?.string else { return nil }
        self.init(source: source, svg: value["format"]?.string?.lowercased() == "svg")
    }
    public init?(source: String, svg: Bool) {
        let text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 200_000,
              svg || WebArtifactIntegrity.isFullHTMLDocument(source: text),
              WebArtifactIntegrity.issue(source: text, svg: svg) == nil,
              !text.split(whereSeparator: \.isNewline).contains(where: {
                  let line = $0.trimmingCharacters(in: .whitespaces)
                  return line.hasPrefix("```") && line.allSatisfy { $0 == "`" }
              }) else { return nil }
        self.svg = svg
        self.source = text
    }
    public var encoded: String {
        JSONValue.object(["format": .string(svg ? "svg" : "html"), "source": .string(source)]).compactString
    }
    public var fence: String { (svg ? "```italk-svg\n" : "```italk-html\n") + source + "\n```" }
}

/// The inspector may return measurements and fixed diagnostics only. Do not
/// forward markup-controlled text, screenshots, URLs, stored state or JS errors.
public struct InterfaceInspection: Sendable {
    public enum Finding: String, Sendable, Hashable {
        case overflow = "horizontal_overflow"
        case clipped = "clipped_control"
        case scriptError = "script_error"
        case empty = "empty_output"
    }
    public let width: Int
    public let height: Int
    public let dark: Bool
    public let findings: Set<Finding>
    public init(width: Int, height: Int, dark: Bool, findings: Set<Finding> = []) {
        self.width = max(1, min(width, 8192))
        self.height = max(0, min(height, 100_000))
        self.dark = dark
        self.findings = findings
    }
    var report: JSONValue {
        .object(["ok": .bool(findings.isEmpty),
                 "code": .string(findings.isEmpty ? "valid_ui" : "layout_issues"),
                 "rendered": .bool(true), "scope": .string("initial_layout_only"),
                 "width": .number(Double(width)), "height": .number(Double(height)),
                 "dark": .bool(dark), "errors": .array(findings.map(\.rawValue).sorted().map(JSONValue.string))])
    }
}
