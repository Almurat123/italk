import Foundation
import CryptoKit

public struct PairedContentStatus: Codable, Sendable {
    public let allowed: Bool
    public let active: Bool
    public let generation: String?
}
public struct PairedContentRecord: Codable, Sendable, Equatable {
    public let id: String
    public let revision: Int
    public let digest: String?
}
public struct PairedLocalContent: Sendable {
    public var records: [String: Data] = [:]
    public var protected: Set<String> = []
    public init() {}
}
public enum PairedContentError: LocalizedError {
    case invalid, changed, tooLarge
    public var errorDescription: String? {
        switch self { case .invalid: "同步数据校验失败"; case .changed: "本机内容已改变，保留本机版本"; case .tooLarge: "内容超过单项同步限制" }
    }
}
public enum PairedContentCodec {
    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try e.encode(value)
    }
    public static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}
@MainActor public final class PairedContentSync {
    public typealias Transport = @MainActor (String, JSONValue) async throws -> Data
    private struct PendingWrite: Codable { var base: Int; var digest: String? }
    private struct Cursor: Codable {
        var generation: String?
        var records: [String: PairedContentRecord] = [:]
        var pending: [String: PendingWrite]?
        // A SQLite import may canonicalize timestamps. Record the exact local
        // fingerprint at import, independently of the relay's wire digest.
        var localDigests: [String: String]?
    }
    private struct Listing: Decodable { var records: [PairedContentRecord] }
    private struct Value: Decodable { var id: String; var revision: Int; var digest: String?; var payload: Data? }
    private let defaults: UserDefaults
    private let key: String
    private var cursor: Cursor
    public init(key: String, defaults: UserDefaults = .standard) {
        self.key = key; self.defaults = defaults
        cursor = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Cursor.self, from: $0) } ?? Cursor()
    }
    private func persist() { if let data = try? JSONEncoder().encode(cursor) { defaults.set(data, forKey: key) } }
    public var trackedIDs: Set<String> { Set(cursor.records.keys) }
    /// Fast history path: only serialize local changes and peer revisions.
    /// Uses the same durable revision cursor and CAS protocol as full history
    /// reconciliation; partial messages retain their original IDs.
    public func runIncremental(status: PairedContentStatus, dirty: Set<String>, audit: Set<String> = [],
                               transport: Transport,
                               read: @MainActor (String) async throws -> Data?,
                               apply: @MainActor (String, Data?, String?) async throws -> String?)
        async throws -> (status: String, retry: Set<String>) {
        guard status.active, let generation = status.generation else { return ("未开启", dirty) }
        if cursor.generation != generation { cursor = Cursor(generation: generation); persist() }
        let listing = try JSONDecoder().decode(Listing.self, from: await transport("list", .object(["generation": .string(generation)])))
        let remote = Dictionary(listing.records.map { ($0.id, $0) }, uniquingKeysWith: { first,_ in first })
        let peerChanges = listing.records.filter { cursor.records[$0.id]?.revision != $0.revision }.map(\.id)
        // Newly sent messages and active streams take priority over archive reconciliation.
        let ids = dirty.sorted() + peerChanges.filter { !dirty.contains($0) }
            + audit.subtracting(dirty).subtracting(Set(peerChanges)).sorted()
        var retry = Set<String>(), changed = false, transferred = 0, processed = 0, conflicts = 0
        defer { if changed { persist() } }
        for id in ids {
            try Task.checkCancellation()
            if transferred >= 24 || processed >= 32 { retry.insert(id); continue }
            processed += 1
            do {
                let data = try await read(id), digest = data.map(PairedContentCodec.digest)
                let other = remote[id]
                // Recover a write which committed but whose HTTP response was
                // lost. Only adopt the exact attempted digest and CAS revision.
                if let attempt = cursor.pending?[id], let other,
                   other.revision == attempt.base + 1, other.digest == attempt.digest {
                    cursor.records[id] = other
                    cursor.pending?[id] = nil
                    cursor.localDigests?[id] = nil
                    changed = true
                }
                let old = cursor.records[id]
                if let other, other.digest == digest {
                    if old != other { cursor.records[id] = other; changed = true }
                    if cursor.pending?[id] != nil { cursor.pending?[id] = nil; changed = true }
                    if cursor.localDigests?[id] != nil { cursor.localDigests?[id] = nil; changed = true }
                    continue
                }
                let localChanged = old.map { (cursor.localDigests?[id] ?? $0.digest) != digest } ?? (data != nil)
                let remoteChanged = old.map { $0.revision != other?.revision } ?? (other != nil)
                if localChanged && remoteChanged { conflicts += 1; retry.insert(id); continue }
                if localChanged {
                    if cursor.pending == nil { cursor.pending = [:] }
                    cursor.pending?[id] = PendingWrite(base: other?.revision ?? 0, digest: digest)
                    persist()
                    let response = try await transport("put", .object([
                        "generation": .string(generation), "id": .string(id),
                        "base": .number(Double(other?.revision ?? 0)),
                        "payload": data.map { .string($0.base64EncodedString()) } ?? .null
                    ]))
                    let accepted = try JSONDecoder().decode(PairedContentRecord.self, from: response)
                    guard accepted.id == id, accepted.digest == digest else { throw PairedContentError.invalid }
                    cursor.pending?[id] = nil
                    cursor.localDigests?[id] = nil
                    cursor.records[id] = accepted; changed = true; transferred += 1
                } else if let other, remoteChanged {
                    let value = try JSONDecoder().decode(Value.self, from: await transport("get", .object(["generation": .string(generation), "id": .string(id)])))
                    // The sender can publish another token batch between list
                    // and get. Accept the newer verified cumulative revision.
                    guard value.id == id, value.revision >= other.revision,
                          (value.revision > other.revision || value.digest == other.digest),
                          value.payload.map(PairedContentCodec.digest) == value.digest else { throw PairedContentError.invalid }
                    let local = try await apply(id, value.payload, digest)
                    if cursor.localDigests == nil { cursor.localDigests = [:] }
                    cursor.localDigests?[id] = local == value.digest ? nil : local
                    cursor.records[id] = .init(id: id, revision: value.revision, digest: value.digest)
                    changed = true; transferred += 1
                } else if other == nil, data == nil, old != nil { cursor.records[id] = nil; cursor.localDigests?[id] = nil; changed = true }
            } catch {
                if Task.isCancelled { throw CancellationError() }
                retry.insert(id)
            }
        }
        return (retry.isEmpty ? "实时同步" : "实时同步 · \(retry.count) 项待传/冲突（\(conflicts)）", retry)
    }
    public func run(status: PairedContentStatus, local: PairedLocalContent, transport: Transport,
                    apply: @MainActor (String, Data?, String?) async throws -> Void) async throws -> String {
        guard status.active, let generation = status.generation else { return status.allowed ? "等待另一台设备开启" : "未开启" }
        if cursor.generation != generation { cursor = Cursor(generation: generation); persist() }
        let listing = try JSONDecoder().decode(Listing.self, from: await transport("list", .object(["generation": .string(generation)])))
        let remote = Dictionary(listing.records.map { ($0.id, $0) }, uniquingKeysWith: { first,_ in first })
        let ids = Set(local.records.keys).union(remote.keys).union(cursor.records.keys).sorted()
        var conflicts = 0, skipped = local.protected.count, transferred = 0, pending = 0
        for id in ids {
            if Task.isCancelled { throw CancellationError() }
            if local.protected.contains(id) { continue }
            let data = local.records[id], digest = data.map(PairedContentCodec.digest)
            let old = cursor.records[id], other = remote[id]
            if let other, other.digest == digest { cursor.records[id] = other; continue }
            if transferred >= 24 { pending += 1; continue }
            // Never replace divergent edits; the user keeps both local versions.
            let localChanged = old.map { $0.digest != digest } ?? (data != nil)
            let remoteChanged = old.map { $0.revision != other?.revision } ?? (other != nil)
            if localChanged && remoteChanged { conflicts += 1; continue }
            if localChanged {
                do {
                    let response = try await transport("put", .object([
                        "generation": .string(generation), "id": .string(id),
                        "base": .number(Double(other?.revision ?? 0)),
                        "payload": data.map { .string($0.base64EncodedString()) } ?? .null
                    ]))
                    let accepted = try JSONDecoder().decode(PairedContentRecord.self, from: response)
                    guard accepted.id == id, accepted.digest == digest else { throw PairedContentError.invalid }
                    cursor.records[id] = accepted; transferred += 1; persist()
                } catch { conflicts += 1 }
            } else if let other, remoteChanged {
                do {
                    let value = try JSONDecoder().decode(Value.self, from: await transport("get", .object(["generation": .string(generation), "id": .string(id)])))
                    guard value.id == id, value.revision == other.revision, value.digest == other.digest,
                          value.payload.map(PairedContentCodec.digest) == other.digest else { throw PairedContentError.invalid }
                    try await apply(id, value.payload, digest)
                    cursor.records[id] = other; transferred += 1; persist()
                } catch { skipped += 1 }
            } else if other == nil, data == nil { cursor.records[id] = nil }
        }
        persist()
        if conflicts + skipped + pending > 0 { return "已同步部分内容 · \(conflicts) 项冲突 · \(skipped) 项暂缓 · \(pending) 项待传" }
        return "已同步"
    }
}

public struct PairedChatImage: Codable, Sendable, Equatable {
    public var id: UUID
    public var bytes: Data
    public var width: Int
    public var height: Int
    public init(id: UUID, bytes: Data, width: Int, height: Int) { self.id=id; self.bytes=bytes; self.width=width; self.height=height }
}
/// Cumulative presentation, independent from accepted answer and local
/// execution credentials. A recipient never executes a mirrored UI action.
public struct PairedRunPresentation: Codable, Sendable, Equatable {
    public var trace: Data?
    public var components: [UIComponent]
    public var taskLinks: [String:String]?
    public var runId: UUID?
    public var sequence: Int?
    public init(trace:Data?=nil,components:[UIComponent]=[],taskLinks:[String:String]?=nil,runId:UUID?=nil,sequence:Int?=nil) {
        self.trace=trace;self.components=components;self.taskLinks=taskLinks;self.runId=runId;self.sequence=sequence
    }
}
public struct PairedChatMessage: Codable, Sendable, Equatable {
    public var id: UUID
    public var role: String
    public var text: String
    public var status: String
    public var createdAt: Date
    public var modelId: String?
    public var inputMode: String?
    public var images: [PairedChatImage]
    public var presentation: PairedRunPresentation?
    public init(id:UUID,role:String,text:String,status:String,createdAt:Date,modelId:String?=nil,inputMode:String?=nil,images:[PairedChatImage]=[],presentation:PairedRunPresentation?=nil) {
        self.id=id;self.role=role;self.text=text;self.status=status;self.createdAt=createdAt;self.modelId=modelId;self.inputMode=inputMode;self.images=images;self.presentation=presentation
    }
}
public struct PairedChatThread: Codable, Sendable, Equatable {
    public var id: UUID
    public var title: String
    public var createdAt: Date
    public var updatedAt: Date
    public var pinned: Bool
    public var archived: Bool
    public var messages: [PairedChatMessage]
    public init(id:UUID,title:String,createdAt:Date,updatedAt:Date,pinned:Bool,archived:Bool,messages:[PairedChatMessage]) {
        self.id=id;self.title=title;self.createdAt=createdAt;self.updatedAt=updatedAt;self.pinned=pinned;self.archived=archived;self.messages=messages
    }
    public func validate(allowPending: Bool = false) throws {
        guard title.count <= 200, messages.count <= 6000, Set(messages.map(\.id)).count == messages.count,
              messages.allSatisfy({ ["user","assistant"].contains($0.role) && (["final","failed","cancelled"].contains($0.status) || (allowPending && $0.role == "assistant" && $0.status == "pending"))
                  && ($0.presentation?.trace?.count ?? 0) <= 2_000_000 && ($0.presentation?.components.count ?? 0) <= 200
                  && $0.images.count <= 16 && $0.images.allSatisfy { $0.bytes.count <= 4_000_000 && $0.width >= 0 && $0.height >= 0 && $0.width <= 16000 && $0.height <= 16000 && ($0.bytes.starts(with:[0xff,0xd8]) || $0.bytes.starts(with:[137,80,78,71,13,10,26,10])) } })
        else { throw PairedContentError.invalid }
    }
}
