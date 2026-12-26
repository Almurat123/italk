import Foundation

/// Host-authoritative approval mode, scoped to the current sharing epoch.
public struct PairedComputerApprovalMode: Codable, Sendable, Equatable {
    public let available: Bool
    public let generation: String?
    public let revision: Int
    public let fullPermissions: Bool
    public var personalAccess: Bool?
}

// IT-1222-HANDOFF (RemoteAgent/Client.swift). The last observed setting is
// presentation only. A failed read conveys no new authority or mode change.
public struct ComputerApprovalDisplay: Sendable, Equatable {
    public private(set) var last: PairedComputerApprovalMode?
    public private(set) var stale = false
    public init() {}
    public var current: PairedComputerApprovalMode? { stale ? nil : last }
    public var showsFull: Bool { last?.available == true && last?.fullPermissions == true }
    public var label: String {
        guard let last else { return stale ? "等待连接" : "读取权限" }
        guard last.available else { return "电脑管理" }
        return showsFull ? "全部权限" : "逐步审批"
    }
    public mutating func receive(_ next: PairedComputerApprovalMode) {
        if let last, last.generation == next.generation, next.available, last.available,
           next.revision < last.revision { return }
        last = next
        stale = false
    }
    public mutating func disconnected() { stale = true }
}

public struct PairedProfileRecord: Codable, Sendable, Equatable {
    public let value: Bool
    public let revision: Int
}
public struct PairedProfileChange: Codable, Sendable {
    public let key: String
    public let value: Bool
    public let base: Int
}
public struct PairedMemorySnapshot: Codable, Sendable {
    public let items: [MemoryItem]
    public let tombstones: [MemoryTombstone]
    public init(items: [MemoryItem], tombstones: [MemoryTombstone]) {
        self.items = items; self.tombstones = tombstones
    }
}
public struct PairedProfileState: Codable, Sendable {
    public let enabled: Bool
    public let allAllowed: Bool?
    public let pendingPhoneIds: [String]?
    public let phoneId: String?
    public let generation: String?
    public let memoryAllowed: Bool
    public let memoryActive: Bool
    public let fields: [String: PairedProfileRecord]
    public let conflicts: [String]
    public let peerMemory: PairedMemorySnapshot?
}
public struct PairedProfileExchange: Codable, Sendable {
    public let generation: String
    public let changes: [PairedProfileChange]
    public let memoryRequested: Bool
    public let memory: PairedMemorySnapshot?
    public init(generation: String, changes: [PairedProfileChange], memoryRequested: Bool, memory: PairedMemorySnapshot?) {
        self.generation = generation; self.changes = changes; self.memoryRequested = memoryRequested; self.memory = memory
    }
}
public struct PairedProfileCursor: Codable, Sendable {
    public var generation: String?
    public var baseline: [String: PairedProfileRecord] = [:]
    public init() {}
    public func changes(local: [String: Bool], remote: PairedProfileState) -> [PairedProfileChange] {
        local.compactMap { key, value in
            if generation == remote.generation, let old = baseline[key] {
                return old.value == value ? nil : PairedProfileChange(key: key, value: value, base: old.revision)
            }
            if let current = remote.fields[key] {
                // First enrollment preserves explicit disabled switches on either device.
                guard (key.hasPrefix("tool.") || key.hasPrefix("skill.")), !value, current.value else { return nil }
                return PairedProfileChange(key: key, value: false, base: current.revision)
            }
            return PairedProfileChange(key: key, value: value, base: 0)
        }.sorted { $0.key < $1.key }
    }
    public mutating func accept(_ state: PairedProfileState) { generation = state.generation; baseline = state.fields }
}
