import Foundation
import AgentRuntime
import EventKit

/// EventKit store shared by calendar and reminder tools (EKEventStore is expensive and must outlive its objects).
final class EventStoreBox: @unchecked Sendable {
    static let shared = EventStoreBox()
    let store = EKEventStore()
    private let lock = NSLock()
    /// After the person grants access in this process, the store must re-read sources.
    func refreshed() -> EKEventStore { lock.withLock { store.refreshSourcesIfNecessary(); return store } }
}

enum CalendarSkills {
    static func eventJSON(_ e: EKEvent) -> JSONValue {
        var o: [String: JSONValue] = ["id": .string(e.calendarItemIdentifier), "title": .string(e.title ?? ""),
            "start": .string(ArgDate.iso(e.startDate)), "end": .string(ArgDate.iso(e.endDate)), "allDay": .bool(e.isAllDay),
            "calendar": .string(e.calendar?.title ?? "")]
        if let l = e.location, !l.isEmpty { o["location"] = .string(l) }
        if let n = e.notes, !n.isEmpty { o["notes"] = .string(String(n.prefix(200))) }
        return .object(o)
    }
    static func reminderJSON(_ r: EKReminder) -> JSONValue {
        var o: [String: JSONValue] = ["id": .string(r.calendarItemIdentifier), "title": .string(r.title ?? ""), "completed": .bool(r.isCompleted),
                                      "list": .string(r.calendar?.title ?? ""), "priority": .number(Double(r.priority))]
        if let d = r.dueDateComponents?.date ?? r.dueDateComponents.flatMap({ Calendar.current.date(from: $0) }) { o["due"] = .string(ArgDate.iso(d)) }
        return .object(o)
    }

    static let listEvents = FnTool(ToolSpec(name: "calendar_list_events", description: "查询日历中的日程", parameters: [
        "start": ParamSpec(.string, "开始时间 ISO-8601 或 yyyy-MM-dd，默认现在", required: false, maxLength: 40),
        "end": ParamSpec(.string, "结束时间，默认开始后 7 天", required: false, maxLength: 40),
        "query": ParamSpec(.string, "按标题/地点筛选", required: false, maxLength: 60),
        "limit": ParamSpec(.integer, "最多返回条数，默认 20", required: false, minimum: 1, maximum: 100)
    ], permission: .readOnly, capability: .calendar, systemPermission: .calendar, dataClass: .personal)) { a, ctx in
        let store = EventStoreBox.shared.refreshed()
        let start = ArgDate.parse(a.str("start"), now: ctx.now) ?? ctx.now
        let end = ArgDate.parse(a.str("end"), now: ctx.now) ?? start.addingTimeInterval(7 * 86400)
        guard end > start, end.timeIntervalSince(start) <= 366 * 86400 else { throw fail("时间范围无效（最长一年）") }
        let pred = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        var events = store.events(matching: pred).sorted { $0.startDate < $1.startDate }
        if let q = a.str("query")?.lowercased() { events = events.filter { ($0.title ?? "").lowercased().contains(q) || ($0.location ?? "").lowercased().contains(q) } }
        let list = Array(events.prefix(a.int("limit") ?? 20))
        var facts: [ToolOutput.Fact] = [
            .init("__card", "calendar"),
            .init("count", "\(events.count)"),
        ]
        let timeFmt = DateFormatter(); timeFmt.dateFormat = "HH:mm"
        let dayFmt = DateFormatter(); dayFmt.locale = Locale(identifier: "zh_CN"); dayFmt.dateFormat = "M月d日 EEE"
        for (idx, ev) in list.prefix(4).enumerated() {
            let t = (ev.title ?? "无标题日程").replacingOccurrences(of: "|", with: " ")
            let timeStr = ev.isAllDay ? "全天" : "\(timeFmt.string(from: ev.startDate))–\(timeFmt.string(from: ev.endDate))"
            let dayStr = dayFmt.string(from: ev.startDate)
            let loc = (ev.location ?? "").replacingOccurrences(of: "|", with: " ")
            facts.append(.init("e\(idx)", "\(t)|\(dayStr)|\(timeStr)|\(loc)"))
        }
        return ToolOutput(value: .object(["events": .array(list.map(eventJSON)), "count": .number(Double(events.count)),
                    "range": .string("\(ArgDate.iso(start)) – \(ArgDate.iso(end))")]),
                          summary: "找到 \(events.count) 个日程", facts: facts)
    }

    static func createEvent(_ ctx: AppleSkillContext) -> FnTool {
        FnTool(ToolSpec(name: "calendar_create_event", description: "拉起 iPhone 原生「日历」新建日程弹窗并预填好标题、时间、地点与备注，由用户亲自核对并点“添加”", parameters: [
            "title": ParamSpec(.string, "标题", maxLength: 200),
            "start": ParamSpec(.string, "开始时间 ISO-8601", maxLength: 40),
            "end": ParamSpec(.string, "结束时间，默认 1 小时后", required: false, maxLength: 40),
            "allDay": ParamSpec(.boolean, "全天", required: false),
            "location": ParamSpec(.string, "地点", required: false, maxLength: 200),
            "notes": ParamSpec(.string, "备注", required: false, maxLength: 1000),
            "alertMinutesBefore": ParamSpec(.integer, "提前几分钟提醒", required: false, minimum: 0, maximum: 10080)
        ], permission: .lowRiskAction, capability: .calendar, systemPermission: .calendar, dataClass: .personal, timeoutSeconds: 600)) { a, ctxRun in
            guard let title = a.str("title"), let start = ArgDate.parse(a.str("start"), now: ctxRun.now) else { throw fail("需要标题和明确的开始时间") }
            let end = ArgDate.parse(a.str("end"), now: ctxRun.now) ?? start.addingTimeInterval(3600)
            guard end >= start else { throw fail("结束时间早于开始时间") }
            let allDay = a.flag("allDay") ?? false
            let location = a.str("location")
            let notes = a.str("notes")
            let alertMinutes = a.int("alertMinutesBefore")
            let outcome = await ctx.presenter.presentCalendarEventEditor(
                title: title, start: start, end: end, allDay: allDay,
                location: location, notes: notes, alertMinutesBefore: alertMinutes
            )
            if outcome.status == "cancelled" {
                return ToolOutput(value: .object(["result": .string("cancelled")]), summary: "用户取消了创建日程")
            }
            guard outcome.status == "saved" else {
                throw fail("当前无法拉起系统日历编辑界面。")
            }
            let store = EventStoreBox.shared.refreshed()
            let saved = outcome.eventId.flatMap { store.calendarItem(withIdentifier: $0) as? EKEvent }
            let finalTitle = (saved?.title ?? title).replacingOccurrences(of: "|", with: " ")
            let finalStart = saved?.startDate ?? start
            let finalEnd = saved?.endDate ?? end
            let finalAllDay = saved?.isAllDay ?? allDay
            let finalLoc = (saved?.location ?? location ?? "").replacingOccurrences(of: "|", with: " ")
            let timeFmt = DateFormatter(); timeFmt.dateFormat = "HH:mm"
            let dayFmt = DateFormatter(); dayFmt.locale = Locale(identifier: "zh_CN"); dayFmt.dateFormat = "M月d日 EEE"
            let timeStr = finalAllDay ? "全天" : "\(timeFmt.string(from: finalStart))–\(timeFmt.string(from: finalEnd))"
            let eventVal: JSONValue = saved.map(eventJSON) ?? .object(["title": .string(finalTitle), "start": .string(ArgDate.iso(finalStart)), "end": .string(ArgDate.iso(finalEnd)), "allDay": .bool(finalAllDay)])
            return ToolOutput(
                value: .object(["event": eventVal, "verified": .bool(saved != nil), "via": .string("native_sheet")]),
                summary: "已通过系统日历添加日程「\(finalTitle)」\(ArgDate.spoken(finalStart))",
                externalId: saved?.calendarItemIdentifier ?? outcome.eventId,
                facts: [
                    .init("__card", "calendar"),
                    .init("count", "1"),
                    .init("e0", "\(finalTitle)|\(dayFmt.string(from: finalStart))|\(timeStr)|\(finalLoc)"),
                ], undo: saved.flatMap { e in
                    guard !e.hasRecurrenceRules, !e.hasAttendees, let stamp = e.lastModifiedDate else { return nil }
                    return ActionUndo("calendar_created", .object(["event": eventJSON(e), "modified": .number(stamp.timeIntervalSince1970)]))
                }
            )
        }
    }

    static let deleteEvent = FnTool(ToolSpec(name: "calendar_delete_event", description: "删除一个日程（需要用户确认）", parameters: [
        "id": ParamSpec(.string, "calendar_list_events 返回的 id", maxLength: 200)
    ], permission: .confirmBeforeAction, capability: .calendar, systemPermission: .calendar, dataClass: .personal),
    describe: { a in
        let e = a.str("id").flatMap { EventStoreBox.shared.store.calendarItem(withIdentifier: $0) as? EKEvent }
        return "删除日程「\(e?.title ?? "未知")」\(e.map { "（\(ArgDate.spoken($0.startDate))）" } ?? "")"
    }) { a, _ in
        let store = EventStoreBox.shared.refreshed()
        guard let id = a.str("id") else { throw fail("缺少 id") }
        guard let e = store.calendarItem(withIdentifier: id) as? EKEvent else {
            return out(["deleted": .bool(true), "note": .string("该日程已不存在")], "日程已不存在")
        }
        let title = e.title ?? ""
        let timeFmt = DateFormatter(); timeFmt.dateFormat = "HH:mm"
        let dayFmt = DateFormatter(); dayFmt.locale = Locale(identifier: "zh_CN"); dayFmt.dateFormat = "M月d日 EEE"
        let timeStr = e.isAllDay ? "全天" : "\(timeFmt.string(from: e.startDate))–\(timeFmt.string(from: e.endDate))"
        let dayStr = dayFmt.string(from: e.startDate)
        try store.remove(e, span: .thisEvent, commit: true)
        return ToolOutput(
            value: .object(["deleted": .bool(true), "title": .string(title)]),
            summary: "已删除日程「\(title)」",
            facts: [
                .init("__card", "calendar"),
                .init("count", "0"),
                .init("deletedTitle", title),
                .init("deletedWhen", "\(dayStr) \(timeStr)"),
            ]
        )
    }

    static let listReminders = FnTool(ToolSpec(name: "reminders_list", description: "查询提醒事项", parameters: [
        "includeCompleted": ParamSpec(.boolean, "包含已完成，默认否", required: false),
        "list": ParamSpec(.string, "列表名称", required: false, maxLength: 60),
        "dueBefore": ParamSpec(.string, "截止早于此时间", required: false, maxLength: 40),
        "limit": ParamSpec(.integer, "默认 30", required: false, minimum: 1, maximum: 200)
    ], permission: .readOnly, capability: .reminders, systemPermission: .reminders, dataClass: .personal)) { a, ctx in
        let store = EventStoreBox.shared.refreshed()
        var cals = store.calendars(for: .reminder)
        if let name = a.str("list") { cals = cals.filter { $0.title.contains(name) } }
        let pred = (a.flag("includeCompleted") ?? false) ? store.predicateForReminders(in: cals)
            : store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: ArgDate.parse(a.str("dueBefore"), now: ctx.now), calendars: cals)
        let limit = a.int("limit") ?? 30
        // Convert on the callback queue: EKReminder objects never cross concurrency domains.
        let (list, total, facts): ([JSONValue], Int, [ToolOutput.Fact]) = await withCheckedContinuation { c in
            store.fetchReminders(matching: pred) { r in
                let all = r ?? []
                var remFacts: [ToolOutput.Fact] = [
                    .init("__card", "reminders"),
                    .init("count", "\(all.count)"),
                ]
                let df = DateFormatter(); df.dateFormat = "M/d HH:mm"
                for (idx, item) in all.prefix(4).enumerated() {
                    let t = (item.title ?? "提醒事项").replacingOccurrences(of: "|", with: " ")
                    let done = item.isCompleted ? "1" : "0"
                    let due = (item.dueDateComponents?.date ?? item.dueDateComponents.flatMap { Calendar.current.date(from: $0) }).map { df.string(from: $0) } ?? ""
                    let calName = (item.calendar?.title ?? "").replacingOccurrences(of: "|", with: " ")
                    remFacts.append(.init("r\(idx)", "\(t)|\(done)|\(due)|\(calName)"))
                }
                c.resume(returning: (all.prefix(limit).map(reminderJSON), all.count, remFacts))
            }
        }
        return ToolOutput(value: .object(["reminders": .array(list), "count": .number(Double(total)),
                    "lists": .array(store.calendars(for: .reminder).map { .string($0.title) })]),
                          summary: "\(total) 条提醒", facts: facts)
    }

    static let completeReminder = FnTool(ToolSpec(name: "reminders_complete", description: "把提醒标记为已完成", parameters: [
        "id": ParamSpec(.string, "reminders_list 返回的 id", maxLength: 200),
        "completed": ParamSpec(.boolean, "默认 true；false 为取消完成", required: false)
    ], permission: .lowRiskAction, capability: .reminders, systemPermission: .reminders, dataClass: .personal)) { a, _ in
        let store = EventStoreBox.shared.refreshed()
        guard let id = a.str("id"), let r = store.calendarItem(withIdentifier: id) as? EKReminder else { throw fail("找不到这个提醒") }
        let before = r.isCompleted
        r.isCompleted = a.flag("completed") ?? true
        try store.save(r, commit: true)
        guard let readback = EventStoreBox.shared.refreshed().calendarItem(withIdentifier: id) as? EKReminder, readback.isCompleted == r.isCompleted else { throw ToolFailure("提醒状态写后核验失败", retryable: false, outcomeUnknown: true) }
        let df = DateFormatter(); df.dateFormat = "M/d HH:mm"
        let due = (r.dueDateComponents?.date ?? r.dueDateComponents.flatMap { Calendar.current.date(from: $0) }).map { df.string(from: $0) } ?? ""
        let t = (r.title ?? "提醒事项").replacingOccurrences(of: "|", with: " ")
        let calName = (r.calendar?.title ?? "").replacingOccurrences(of: "|", with: " ")
        return ToolOutput(
            value: .object(["reminder": reminderJSON(r)]),
            summary: "\(r.isCompleted ? "已完成" : "已恢复")「\(r.title ?? "")」",
            facts: [
                .init("__card", "reminders"),
                .init("count", "1"),
                .init("r0", "\(t)|\(r.isCompleted ? "1" : "0")|\(due)|\(calName)"),
            ], undo: before != readback.isCompleted ? readback.lastModifiedDate.map { ActionUndo("reminder_status", .object(["reminder": reminderJSON(readback), "modified": .number($0.timeIntervalSince1970), "before": .bool(before)])) } : nil
        )
    }
}

/// `create_reminder` (AgentRuntime's confirm-before-action tool) backed by EventKit.
struct EventKitReminderStore: ReminderStore {
    func create(title: String, due: Date?, idempotencyKey: String) async throws -> String {
        let store = EventStoreBox.shared.refreshed()
        if let id = await IdempotencyMap.shared.get(idempotencyKey), store.calendarItem(withIdentifier: id) != nil { return id }
        guard let cal = store.defaultCalendarForNewReminders() else { throw fail("没有可写入的提醒列表") }
        let r = EKReminder(eventStore: store)
        r.title = title; r.calendar = cal
        if let due {
            r.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: due)
            r.addAlarm(EKAlarm(absoluteDate: due))
        }
        try store.save(r, commit: true)
        await IdempotencyMap.shared.set(idempotencyKey, r.calendarItemIdentifier)
        return r.calendarItemIdentifier
    }
    func exists(idempotencyKey: String) async -> String? {
        guard let id = await IdempotencyMap.shared.get(idempotencyKey), EventStoreBox.shared.refreshed().calendarItem(withIdentifier: id) != nil else { return nil }
        return id
    }
    func verify(id: String) async -> Bool { EventStoreBox.shared.refreshed().calendarItem(withIdentifier: id) is EKReminder }
    func creationUndo(id: String, title: String, due: Date?) async throws -> ActionUndo? {
        guard let r = EventStoreBox.shared.refreshed().calendarItem(withIdentifier: id) as? EKReminder else { throw ToolFailure("提醒已提交但无法回读", retryable: false, outcomeUnknown: true) }
        let actual = r.dueDateComponents.flatMap { Calendar.current.date(from: $0) }
        let sameDue = (due == nil && actual == nil) || (due != nil && actual != nil && abs(due!.timeIntervalSince(actual!)) < 60)
        guard r.title == title, sameDue else { throw ToolFailure("提醒已提交，但标题或时间与请求不符；请检查实际提醒，不能重复创建", retryable: false, outcomeUnknown: true) }
        guard !r.hasRecurrenceRules, !r.isCompleted, let modified = r.lastModifiedDate else { return nil }
        return ActionUndo("reminder_created", .object(["reminder": CalendarSkills.reminderJSON(r), "modified": .number(modified.timeIntervalSince1970)]))
    }
}
