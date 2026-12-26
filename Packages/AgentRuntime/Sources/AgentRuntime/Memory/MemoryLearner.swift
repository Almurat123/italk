import Foundation

// Personal Intelligence Engine: the model decides memory semantics; native code verifies evidence and persists.
// OWNER RULE: never restore regex/keyword-based semantic extraction.
public struct MemoryCandidate: Sendable, Equatable {
    public var text: String
    public var kind: MemoryKind
    public var sensitive: Bool
    public var slot: String?
    public var confidence: Double? = nil
    public var expiresAt: Date? = nil
}

public struct MemoryChange: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case added, updated, unchanged }
    public var kind: Kind
    public var item: MemoryItem
    /// The item as it was before an update (what Undo restores).
    public var previous: MemoryItem?
}

public extension MemoryStore {
    /// Stores or corrects an item for `slot`. Returns what happened so the person can see (and undo) it.
    @discardableResult
    func upsert(_ c: MemoryCandidate, source: MemorySource, now: Date = .now) throws -> MemoryChange {
        if let slot = c.slot, let existing = itemForSlot(slot) {
            // A stable model-chosen slot is a semantic identity. Fuzzy similarity is not proof of equality:
            // a new value (e.g. one changed digit) is a correction, not a duplicate.
            if existing.text == c.text, existing.kind == c.kind, existing.expiresAt == c.expiresAt, existing.confidence == c.confidence {
                return MemoryChange(kind: .unchanged, item: existing, previous: nil)
            }
            let updated = try update(existing.id, text: c.text, kind: c.kind, sensitive: c.sensitive || existing.sensitive, now: now, confidence: c.confidence, expiresAt: c.expiresAt, setLifecycle: true)
            return MemoryChange(kind: .updated, item: updated, previous: existing)
        }
        let r = try add(text: c.text, kind: c.kind, source: source, sensitive: c.sensitive, slot: c.slot, now: now, confidence: c.confidence, expiresAt: c.expiresAt)
        return MemoryChange(kind: r.outcome == .added ? .added : .unchanged, item: r.item, previous: nil)
    }

    /// Apply model judgments only; the source quote is checked before writing. No semantic regex fallback.
    func learn(judgments: [PersonalIntelligenceEngine.Judgment], from message: String, conversationId: UUID, now: Date = .now,
               diagnostic: (@Sendable (String) -> Void)? = nil) -> [MemoryChange] {
        let s = settings()
        guard s.enabled, s.learnAutomatically else { diagnostic?("store_disabled enabled=\(s.enabled) automatic=\(s.learnAutomatically)"); return [] }
        do { try purgeExpired(now: now) } catch { diagnostic?("purge_expired_failed code=\((error as NSError).code)") }
        var changes: [MemoryChange] = []
        for (index, judgment) in judgments.prefix(5).enumerated() {
            let label = "candidate=\(index + 1) kind=\(judgment.kind)"
            diagnostic?("\(label) checking confidence=\(judgment.confidence)")
            guard let c = judgment.candidate(in: message, now: now, diagnostic: { reason in diagnostic?("\(label) rejected=\(reason)") }) else { continue }
            // Explicit user edits and pinned information cannot be silently overwritten by a model.
            if let slot = c.slot, let old = itemForSlot(slot), old.pinned || old.source == .user { diagnostic?("\(label) protected_existing_item"); continue }
            do {
                let change = try upsert(c, source: .conversation(conversationId), now: now)
                diagnostic?("\(label) store_result=\(change.kind)")
                if change.kind != .unchanged { changes.append(change) }
            } catch {
                let e = error as NSError
                diagnostic?("\(label) store_error domain=\(e.domain) code=\(e.code)")
            }
        }
        return changes
    }
}
