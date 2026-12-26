import Foundation
import AgentRuntime
import UserNotifications

enum AlarmSkills {
    static let scheduleNotification = FnTool(ToolSpec(name: "notification_schedule", description: "安排 iTalk 本地通知（仅明确要求通知时使用，不写入 Apple 提醒事项；不能发送短信）", parameters: [
        "title": ParamSpec(.string, "标题", maxLength: 80),
        "body": ParamSpec(.string, "内容", required: false, maxLength: 300),
        "at": ParamSpec(.string, "时间 ISO-8601 或 HH:mm", required: false, maxLength: 40),
        "afterSeconds": ParamSpec(.integer, "或：多少秒后", required: false, minimum: 1, maximum: 31_536_000)
    ], permission: .lowRiskAction, capability: .notifications, systemPermission: .notifications, dataClass: .personal)) { a, ctx in
        guard let title = a.str("title") else { throw fail("缺少标题") }
        let content = UNMutableNotificationContent()
        let body = a.str("body") ?? ""
        content.title = title; content.body = body; content.sound = .default
        let trigger: UNNotificationTrigger
        let whenText: String
        if let s = a.num("afterSeconds") {
            trigger = UNTimeIntervalNotificationTrigger(timeInterval: s, repeats: false)
            whenText = ArgDate.spoken(ctx.now.addingTimeInterval(s))
        } else if let d = ArgDate.parse(a.str("at"), now: ctx.now), d > ctx.now {
            trigger = UNCalendarNotificationTrigger(dateMatching: Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: d), repeats: false)
            whenText = ArgDate.spoken(d)
        } else { throw fail("需要未来的时间") }
        // The idempotency key is the request id: scheduling twice replaces instead of duplicating.
        let id = "italk-" + ctx.idempotencyKey
        try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
        guard await UNUserNotificationCenter.current().pendingNotificationRequests().contains(where: { $0.identifier == id }) else { throw ToolFailure("通知已提交，但未读回待发送记录", retryable: false, outcomeUnknown: true) }
        return ToolOutput(
            value: .object(["id": .string(id), "verified": .bool(true)]),
            summary: "已安排通知「\(title)」",
            externalId: id,
            facts: [
                .init("__card", "notifications"),
                .init("mode", "scheduled"),
                .init("title", title),
                .init("body", String(body.prefix(120))),
                .init("at", whenText),
            ], undo: .init("notification", .object(["id": .string(id)]))
        )
    }

    static let listNotifications = FnTool(ToolSpec(name: "notification_list", description: "列出 iTalk 待发送的通知", permission: .readOnly, capability: .notifications, systemPermission: .notifications)) { _, _ in
        let pending = await UNUserNotificationCenter.current().pendingNotificationRequests().filter { $0.identifier.hasPrefix("italk-") }
        let df = DateFormatter(); df.dateFormat = "M/d HH:mm"
        var facts: [ToolOutput.Fact] = [.init("__card", "notifications"), .init("mode", "list"), .init("count", "\(pending.count)")]
        for (idx, r) in pending.prefix(5).enumerated() {
            var when = ""
            if let t = r.trigger as? UNCalendarNotificationTrigger, let d = t.nextTriggerDate() { when = df.string(from: d) }
            if let t = r.trigger as? UNTimeIntervalNotificationTrigger, let d = t.nextTriggerDate() { when = df.string(from: d) }
            let title = r.content.title.replacingOccurrences(of: "|", with: " ")
            let body = r.content.body.replacingOccurrences(of: "|", with: " ")
            facts.append(.init("n\(idx)", "\(title)|\(when)|\(String(body.prefix(60)))"))
        }
        return ToolOutput(value: .object(["pending": .array(pending.map { r in
            var o: [String: JSONValue] = ["id": .string(r.identifier), "title": .string(r.content.title)]
            if let t = r.trigger as? UNCalendarNotificationTrigger, let d = t.nextTriggerDate() { o["at"] = .string(ArgDate.iso(d)) }
            if let t = r.trigger as? UNTimeIntervalNotificationTrigger, let d = t.nextTriggerDate() { o["at"] = .string(ArgDate.iso(d)) }
            return .object(o)
        })]), summary: "\(pending.count) 条待发送通知", facts: facts)
    }

    static let cancelNotification = FnTool(ToolSpec(name: "notification_cancel", description: "取消一条待发送通知", parameters: [
        "id": ParamSpec(.string, "notification_list 返回的 id", maxLength: 120)
    ], permission: .lowRiskAction, capability: .notifications, systemPermission: .notifications)) { a, _ in
        guard let id = a.str("id"), id.hasPrefix("italk-") else { throw fail("只能取消 iTalk 的通知") }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [id])
        guard !(await center.pendingNotificationRequests()).contains(where: { $0.identifier == id }) else {
            throw ToolFailure("取消通知后未核实结果", retryable: false, outcomeUnknown: true)
        }
        return ToolOutput(
            value: .object(["cancelled": .bool(true)]),
            summary: "已取消通知",
            facts: [.init("__card", "notifications"), .init("mode", "cancelled"), .init("title", "已取消待发送通知")]
        )
    }
}
