import Foundation
import AgentRuntime
import MLX
import MLXLMCommon
import MLXGuidedGeneration

/// A fresh, model-selected proposal, constrained to one complete JSON object.
/// No rejected output is reused, no tool is executed here, and the runner's
/// catalog, permissions, approval and target validation are unchanged.
enum GuidedToolProposal {
    static let hint = "本轮使用约束解码，只生成一个 JSON 对象，不输出 XML 标签或解释。外层 name 是已提供的函数名，arguments 是其实际参数对象。目录中未提供独立 schema 的工具用 {\"name\":\"invoke_tool\",\"arguments\":{\"name\":\"实际工具名\",\"arguments\":{}}}。不知道参数就调用 describe_tool。若不应执行或无法确定合法下一步，输出 {\"name\":\"\",\"arguments\":{}}。不猜测参数，不重放已执行操作。"

    static func schema(_ specs: [AgentRuntime.ToolSpec]) -> String {
        // XGrammar follows the JSON Schema property order. Keep the name
        // before the arguments, so the model chooses a tool before filling
        // its fields. JSONValue.compactString otherwise sorts object keys.
        func objectSchema(properties: [(String, String)], required: [String]) -> String {
            let body = properties.map { AgentRuntime.JSONValue.string($0.0).compactString + ":" + $0.1 }.joined(separator: ",")
            return "{\"type\":\"object\",\"properties\":{\(body)},\"required\":\(AgentRuntime.JSONValue.array(required.map(AgentRuntime.JSONValue.string)).compactString),\"additionalProperties\":false}"
        }
        func branch(name: String, arguments: String) -> String {
            let nameSchema = AgentRuntime.JSONValue.object(["type": .string("string"), "enum": .array([.string(name)])]).compactString
            return objectSchema(properties: [("name", nameSchema), ("arguments", arguments)], required: ["name", "arguments"])
        }
        var branches = specs.sorted { $0.name < $1.name }.map { spec in
            let properties = spec.parameters.mapValues { param -> AgentRuntime.JSONValue in
                var value: [String: AgentRuntime.JSONValue] = ["type": .string(param.kind.rawValue)]
                if let choices = param.enumValues { value["enum"] = .array(choices.map(AgentRuntime.JSONValue.string)) }
                if param.kind == .object { value["additionalProperties"] = .bool(true) }
                if param.kind == .array { value["items"] = .object([:]) }
                return .object(value)
            }
            let keys = spec.parameters.keys.sorted { a, b in
                if a == "name" { return b != "name" }
                if b == "name" { return false }
                return a < b
            }
            let ordered = keys.compactMap { key in properties[key].map { (key, $0.compactString) } }
            return branch(name: spec.name, arguments: objectSchema(properties: ordered, required: keys.filter { spec.parameters[$0]?.required == true }))
        }
        branches.append(branch(name: "", arguments: objectSchema(properties: [], required: [])))
        return "{\"anyOf\":[\(branches.joined(separator: ","))]}"
    }

    static func validated(_ raw: String, specs: [AgentRuntime.ToolSpec], id: String) -> GenerationEvent {
        guard let value = AgentRuntime.JSONValue.parse(raw), let object = value.object,
              Set(object.keys) == Set(["name", "arguments"]), let name = value["name"]?.string,
              let args = value["arguments"], let fields = args.object else {
            return .toolRejected(name: nil, reason: "guided_incomplete")
        }
        if name.isEmpty, fields.isEmpty { return .toolRejected(name: nil, reason: "guided_abstained") }
        guard let spec = specs.first(where: { $0.name == name }), (try? spec.validate(args)) != nil else {
            return .toolRejected(name: name, reason: "guided_invalid_arguments")
        }
        return .toolCall(.init(id: id, name: name, arguments: args))
    }
}

/// Used by one non-speculative TokenIterator on the model's serialized executor.
/// On a mask/commit error we terminate and discard the entire proposal.
/// Explicit copy clones the matcher for independent state; no raw output is logged.
final class GuidedToolMask: LogitProcessor, @unchecked Sendable {
    private let constraint: GrammarConstraint?
    private let vocabularySize: Int
    private let eos: Int
    private(set) var failed: Bool
    private var terminated = false

    init(constraint: GrammarConstraint?, vocabularySize: Int, eos: Int) {
        self.constraint = constraint; self.vocabularySize = vocabularySize; self.eos = eos
        self.failed = constraint == nil
    }
    func copy() -> Self {
        let result = GuidedToolMask(constraint: try? constraint?.clone(), vocabularySize: vocabularySize, eos: eos)
        result.failed = result.failed || failed; result.terminated = terminated
        return result as! Self
    }
    func prompt(_ prompt: MLXArray) {}
    func process(logits: MLXArray) -> MLXArray {
        let size = logits.shape.last ?? 0
        var bias = [Float](repeating: -.infinity, count: size)
        if !failed, !terminated, let constraint {
            do {
                let next = try constraint.computeMask()
                if !next.isTerminated {
                    for index in 0..<min(size, vocabularySize) {
                        if !next.needsApply || (index / 32 < next.mask.count && (UInt32(bitPattern: next.mask[index / 32]) & (UInt32(1) << (index % 32))) != 0) { bias[index] = 0 }
                    }
                    if bias.contains(0) { return logits + MLXArray(bias).asType(logits.dtype) }
                    failed = true
                } else { terminated = true }
            } catch { failed = true }
        }
        if bias.indices.contains(eos) { bias[eos] = 0 }
        return logits + MLXArray(bias).asType(logits.dtype)
    }
    func didSample(token: MLXArray) {
        guard !failed, !terminated, let constraint else { return }
        do { terminated = try constraint.commitToken(Int32(token.item(Int.self))).isTerminated }
        catch { failed = true }
    }
}
