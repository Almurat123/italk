import Foundation
import AgentRuntime

// IT-1224-R (FileSkills.swift). Validate and decode the same v3 operation in
// the app and isolated transport tests. A receipt alone never verifies state.
public struct SystemBridgeOperation: Decodable, Sendable {
    public let name: String
    public let action: String
    public let description: String
    public let capability: Capability
    public let permission: PermissionClass
    public let parameters: [String: ParamSpec]
    public let dataClass: DataClass
    public let result: String
    public var spec: ToolSpec { .init(name: name, description: "Apple 系统快捷指令：" + description, parameters: parameters, permission: permission, capability: capability, dataClass: dataClass, timeoutSeconds: permission == .readOnly ? 40 : 150) }

    public var mutation: Bool { permission != .readOnly }

    public func fields(for args: JSONValue, now: Date = .now) throws -> [String:String] {
        try spec.validate(args)
        guard let obj = args.object else { throw ToolFailure("参数无效", retryable: false) }
        var fields: [String:String] = [:]
        for (key,value) in obj {
            guard let parameter = parameters[key] else { throw ToolFailure("未知参数", retryable: false) }
            if let s = value.string { fields[key] = s }
            else if let n = value.number, n.isFinite {
                if parameter.kind == .integer {
                    guard let integer = Int(exactly: n) else { throw ToolFailure("整数超出范围", retryable: false) }
                    fields[key] = String(integer)
                } else { fields[key] = String(n) }
            }
            else if case .bool(let b) = value { fields[key] = b ? "true" : "false" }
            else { throw ToolFailure("不支持的参数类型", retryable: false) }
        }
        for (key,p) in parameters where p.required {
            guard let v = fields[key], !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ToolFailure("缺少参数 \(key)", retryable: false) }
        }
        func iso(_ key: String) throws -> Date? {
            guard let value = fields[key], !value.isEmpty else { return nil }
            guard let d = ISO8601DateFormatter().date(from: value) else { throw ToolFailure("时间须为含时区的 ISO-8601", retryable: false) }
            return d
        }
        if action == "calendar.create" {
            guard let start = try iso("start"), let end = try iso("end"), end > start else { throw ToolFailure("日程结束必须晚于开始", retryable: false) }
        }
        if action == "reminder.create", let due = try iso("due"), due <= now { throw ToolFailure("提醒时间已过去；不自动推迟日期", retryable: false) }
        if action == "alarm.create", fields["time"]?.range(of: "^(?:[01][0-9]|2[0-3]):[0-5][0-9]$", options: .regularExpression) == nil { throw ToolFailure("闹钟须使用 HH:mm", retryable: false) }
        return fields
    }

    public func output(for response: String) throws -> ToolOutput {
        let prefix = "italk-v3|\(action)|"
        guard response.hasPrefix(prefix) else { throw ToolFailure("快捷指令动作或版本回执不匹配；请核对原生 App，勿自动重试", retryable: false, outcomeUnknown: mutation) }
        let payload = String(response.dropFirst(prefix.count))
        if result == "receipt", payload != "action-completed" { throw ToolFailure("没有匹配的动作回执", retryable: false, outcomeUnknown: mutation) }
        let summary = mutation ? "Apple 快捷指令动作已返回；原生记录或最终状态仍需核对" : "Apple 快捷指令返回查询结果（文本表示）"
        return ToolOutput(value: .object(["via": .string("apple_shortcuts_v3"), "action": .string(action), "actionCompleted": .bool(true), "readbackVerified": .bool(false), "resultText": .string(String(payload.prefix(12000)))]), summary: summary)
    }
}
