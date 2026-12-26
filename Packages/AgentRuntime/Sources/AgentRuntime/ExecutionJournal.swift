import Foundation

/// Durable record of every side-effecting tool execution, keyed by a stable execution id (`runId/callId`) and also
/// findable by content fingerprint within a conversation. Survives model switches, speech interruption, resume and restart.
public struct ExecutionRecord: Codable, Sendable, Equatable, Identifiable {
    public enum Status: String, Codable, Sendable { case started, completed, failed, outcomeUnknown }
    public var executionId: String
    public var conversationId: UUID
    public var runId: UUID
    public var toolName: String
    /// Tool name + canonical arguments: the same action requested again (e.g. by another model after a switch).
    public var fingerprint: String
    public var status: Status
    public var output: ToolOutput?
    public var failure: String?
    public var startedAt: Date
    public var finishedAt: Date?
    public enum UndoState: String, Codable, Sendable { case inProgress, undone, outcomeUnknown }
    public var undoState: UndoState? = nil
    public var undoneAt: Date? = nil
    public init(executionId: String, conversationId: UUID, runId: UUID, toolName: String, fingerprint: String,
                status: Status, output: ToolOutput? = nil, failure: String? = nil,
                startedAt: Date, finishedAt: Date? = nil, undoState: UndoState? = nil, undoneAt: Date? = nil) {
        self.executionId = executionId
        self.conversationId = conversationId
        self.runId = runId
        self.toolName = toolName
        self.fingerprint = fingerprint
        self.status = status
        self.output = output
        self.failure = failure
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.undoState = undoState
        self.undoneAt = undoneAt
    }
    /// Bind inverse type to the native producer; a third-party result cannot request native deletion.
    public var canUndo: Bool {
        guard status == .completed, undoState == nil, let undo = output?.undo else { return false }
        let supported = ["notification_schedule": "notification", "calendar_create_event": "calendar_created", "create_reminder": "reminder_created", "reminders_complete": "reminder_status", "files_delete": "file_deleted", "agent_schedule": "agent_job", "memory_save": "memory_change", "memory_update": "memory_change", "memory_forget": "memory_change"]
        return supported[toolName] == undo.kind
    }
    /// Update only the original bound host task. A pending receipt remains
    /// started; a negative terminal receipt cannot become completed.
    public func applyingHostJobReceipt(_ receipt: ToolOutput, at: Date) -> ExecutionRecord? {
        guard undoState == nil, [.started,.outcomeUnknown].contains(status),
              let id = output?.externalId, id == receipt.externalId,
              output?.value["jobId"]?.string == id, receipt.value["jobId"]?.string == id,
              let device = output?.value["device"]?.string,
              receipt.value["device"]?.string == device else { return nil }
        var updated = self
        updated.output = receipt
        if receipt.isPendingJobReceipt {
            guard status == .started else { return nil }
            updated.status = .started; updated.finishedAt = nil
        } else if receipt.isNegativeJobReceipt {
            updated.status = receipt.value["executionState"]?.string == "not_dispatched" ? .failed : .outcomeUnknown
            updated.failure = receipt.summary; updated.finishedAt = at
        } else if receipt.value["completed"]?.bool == true && receipt.value["ok"]?.bool == true {
            updated.status = .completed; updated.failure = nil; updated.finishedAt = at
        } else { return nil }
        return updated
    }
    public var id: String { executionId }

    public static func fingerprint(tool: String, arguments: JSONValue) -> String { "\(tool) \(arguments.compactString)" }
}

public actor ExecutionJournal {
    private var records: [String: ExecutionRecord] = [:]
    private let file: URL?

    /// `file`: JSON file for durability (nil = memory only, tests).
    public init(file: URL? = nil) {
        self.file = file
        if let file, let data = try? Data(contentsOf: file),
           let list = try? AgentCoding.decoder().decode([ExecutionRecord].self, from: data) {
            for r in list { records[r.executionId] = r }
        }
    }

    public func record(_ r: ExecutionRecord) {
        var record = r
        // A resumed old run cannot erase a durable reversal marker.
        if let old = records[r.executionId], old.undoState != nil { record.undoState = old.undoState; record.undoneAt = old.undoneAt }
        records[r.executionId] = record
        save()
    }
    public func get(_ executionId: String) -> ExecutionRecord? { records[executionId] }

    /// A completed execution of exactly this action in this conversation, newer than `since`.
    public func completedDuplicate(conversationId: UUID, fingerprint: String, since: Date, excluding executionId: String) -> ExecutionRecord? {
        records.values.filter { $0.conversationId == conversationId && $0.fingerprint == fingerprint && $0.executionId != executionId
            && $0.status == .completed && $0.undoState == nil && $0.startedAt >= since }.max { $0.startedAt < $1.startedAt }
    }
    public func uncertainDuplicate(conversationId: UUID, fingerprint: String, excluding executionId: String) -> ExecutionRecord? {
        records.values.filter { $0.conversationId == conversationId && $0.fingerprint == fingerprint && $0.executionId != executionId
            && ($0.status == .started || $0.status == .outcomeUnknown || $0.undoState == .inProgress || $0.undoState == .outcomeUnknown) }.max { $0.startedAt < $1.startedAt }
    }

    /// Task journal for a conversation (newest last) — shown as the conversation's activity history.
    public func history(conversationId: UUID) -> [ExecutionRecord] {
        records.values.filter { $0.conversationId == conversationId }.sorted { $0.startedAt < $1.startedAt }
    }

    /// Claim before touching a device. A crash or uncertain result cannot replay the compensation.
    public func claimUndo(executionId: String, conversationId: UUID) -> ActionUndo? {
        guard var record = records[executionId], record.conversationId == conversationId, record.canUndo, let undo = record.output?.undo else { return nil }
        record.undoState = .inProgress; records[executionId] = record
        guard save() else { record.undoState = nil; records[executionId] = record; return nil }
        return undo
    }
    @discardableResult public func finishUndo(executionId: String, succeeded: Bool) -> Bool {
        guard var record = records[executionId], record.undoState == .inProgress else { return false }
        record.undoState = succeeded ? .undone : .outcomeUnknown
        record.undoneAt = succeeded ? .now : nil
        records[executionId] = record
        guard save() else {
            record.undoState = .outcomeUnknown; record.undoneAt = nil
            records[executionId] = record
            return false
        }
        return true
    }

    @discardableResult private func save() -> Bool {
        guard let file else { return true }
        // Bounded: keep the newest 2,000 executions.
        let list = records.values.sorted { $0.startedAt < $1.startedAt }.suffix(2000)
        if list.count < records.count { records = Dictionary(uniqueKeysWithValues: list.map { ($0.executionId, $0) }) }
        do {
            #if os(iOS)
            try AgentCoding.encoder().encode(Array(list)).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try AgentCoding.encoder().encode(Array(list)).write(to: file, options: .atomic)
            #endif
            return true
        } catch { return false }
    }
}

/// Serializes generation on on-device models: one GPU, several conversations. Cloud providers run in parallel.
actor GenerationLane {
    private var busy = false
    private var foregroundWaiters = 0
    /// Returns false when the waiting task was cancelled.
    func acquire() async -> Bool {
        foregroundWaiters += 1
        defer { foregroundWaiters -= 1 }
        while busy {
            if Task.isCancelled { return false }
            try? await Task.sleep(for: .milliseconds(15))
        }
        guard !Task.isCancelled else { return false }
        busy = true
        return true
    }
    /// Speculative camera analysis must never enqueue behind an answer.
    func tryAcquire() -> Bool {
        guard !busy, foregroundWaiters == 0, !Task.isCancelled else { return false }
        busy = true
        return true
    }
    func release() { busy = false }
}
