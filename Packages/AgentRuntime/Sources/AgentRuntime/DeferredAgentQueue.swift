import Foundation

/// Durable one-shot jobs. iOS foreground execution is an explicit contract: a deadline is an earliest start,
/// not a guarantee that a suspended app can run a local model. A crash is never treated as permission to replay.
public struct DeferredAgentJob: Codable, Sendable, Equatable, Identifiable {
    public enum State: String, Codable, Sendable { case queued, running, completed, failed, cancelled, interrupted }
    public var id: UUID
    public var conversationId: UUID
    public var prompt: String
    public var due: Date
    public var createdAt: Date
    public var state: State
    public var runId: UUID?
    public var result: String?
}
public actor DeferredAgentQueue {
    private var jobs: [DeferredAgentJob] = []
    private let url: URL?
    public init(url: URL? = nil) {
        self.url = url
        if let url, let data = try? Data(contentsOf: url), let saved = try? AgentCoding.decoder().decode([DeferredAgentJob].self, from: data) {
            jobs = saved
            // A foreground run may have been killed. Keep its ID, do not execute again automatically.
            for i in jobs.indices where jobs[i].state == .running { jobs[i].state = .interrupted }
        }
    }
    private func commit(_ next: [DeferredAgentJob]) throws {
        if let url {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let bytes = try AgentCoding.encoder().encode(next)
            #if os(iOS)
            try bytes.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try bytes.write(to: url, options: .atomic)
            #endif
        }
        jobs = next
    }
    public func schedule(conversationId: UUID, prompt: String, due: Date, now: Date = .now) throws -> DeferredAgentJob {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 2000, !SecretScanner.looksSecret(text), due > now, due.timeIntervalSince(now) <= 366*86400,
              jobs.filter({ $0.state == .queued || $0.state == .running }).count < 32 else { throw ToolFailure("计划时间或任务无效，或队列已满", retryable: false) }
        let job = DeferredAgentJob(id: UUID(), conversationId: conversationId, prompt: text, due: due, createdAt: now, state: .queued)
        // Never evict an outstanding job just because newer terminal jobs accumulated.
        let active = jobs.filter { $0.state == .queued || $0.state == .running }
        let terminal = jobs.filter { $0.state != .queued && $0.state != .running }
        try commit(active + Array(terminal.suffix(199 - active.count)) + [job]); return job
    }
    public func list(conversationId: UUID) -> [DeferredAgentJob] { jobs.filter { $0.conversationId == conversationId }.sorted { $0.createdAt > $1.createdAt } }
    public func nextDue(now: Date = .now) -> DeferredAgentJob? {
        guard !jobs.contains(where: { $0.state == .running }) else { return nil }
        return jobs.filter { $0.state == .queued && $0.due <= now }.min { $0.due < $1.due }
    }
    public func claim(_ id: UUID, now: Date = .now) throws -> DeferredAgentJob? {
        guard let i = jobs.firstIndex(where: { $0.id == id && $0.state == .queued && $0.due <= now }), !jobs.contains(where: { $0.state == .running }) else { return nil }
        var next = jobs; next[i].state = .running; try commit(next); return next[i]
    }
    public func attach(_ id: UUID, runId: UUID) throws { guard let i = jobs.firstIndex(where: { $0.id == id && $0.state == .running }) else { return }; var next = jobs; next[i].runId = runId; try commit(next) }
    public func finish(_ id: UUID, success: Bool, result: String) throws {
        guard let i = jobs.firstIndex(where: { $0.id == id && $0.state == .running }) else { return }
        var next = jobs; next[i].state = success ? .completed : .failed; next[i].result = String(result.prefix(12000)); try commit(next)
    }
    public func cancel(_ id: UUID, conversationId: UUID) throws -> Bool {
        guard let i = jobs.firstIndex(where: { $0.id == id && $0.conversationId == conversationId && $0.state == .queued }) else { return false }
        var next = jobs; next[i].state = .cancelled; try commit(next); return true
    }
}
