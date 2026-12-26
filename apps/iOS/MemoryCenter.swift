import Foundation
import Observation
import UIKit
import CoreLocation
import AgentRuntime
import AssistantCore

/// A change the agent made to memory without the person typing it ("已记住 …"), so the UI can show a chip with Undo.
struct MemoryNotice: Identifiable, Equatable {
    enum Change: Equatable { case added, updated, forgotten }
    let id = UUID()
    var change: Change
    var text: String
    var itemId: UUID
    var revision: Int
    /// What undo restores for `.updated` / `.forgotten`.
    var previous: MemoryItem?
}

/// Personal memory for the UI. Backed by `MemoryStore` (a local file separate from conversation transcripts); the agent's
/// memory tools and the Memory screen read and write the same items. Deleting here removes the text everywhere on the device.
@MainActor @Observable final class MemoryCenter {
    private(set) var items: [MemoryItem] = []
    private(set) var settings = MemorySettings()
    private(set) var notice: MemoryNotice?
    private(set) var loaded = false
    /// iCloud sync of memory between the person's own devices (no iTalk account involved). Off until switched on; says plainly when it cannot work.
    private(set) var syncStatus: MemorySyncStatus = .off
    var syncEnabled: Bool { UserDefaults.standard.bool(forKey: Self.syncKey) }
    @ObservationIgnored private var syncEngine: MemorySyncEngine?
    @ObservationIgnored private static let syncKey = "italk.memory.icloudSync"

    @ObservationIgnored let store: MemoryStore
    @ObservationIgnored private weak var platform: AgentPlatform?

    init() {
        let dir = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))?
            .appendingPathComponent("iTalk", isDirectory: true)
        store = (try? MemoryStore(url: dir?.appendingPathComponent("memory.json"))) ?? (try! MemoryStore())
        if let data = UserDefaults.standard.data(forKey: receiptKey), let saved = try? JSONDecoder().decode([UUID: String].self, from: data) { chatReceipts = saved }
        if let data = UserDefaults.standard.data(forKey: receiptReferencesKey), let saved = try? JSONDecoder().decode([UUID: [ReceiptReference]].self, from: data) { receiptReferences = saved }
        // Back in the foreground: catch up with the person's other devices (a no-op unless iCloud sync is switched on).
        activeObserver = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in PersonalPlaces.shared.refresh(); await self?.syncNow() }
        }
    }
    @ObservationIgnored private var activeObserver: NSObjectProtocol?
    private(set) var chatReceipts: [UUID: String] = [:]
    struct ReceiptReference: Codable, Equatable, Identifiable {
        var id: UUID
        var revision: Int
        var label: String
    }
    private(set) var receiptReferences: [UUID: [ReceiptReference]] = [:]
    @ObservationIgnored private let receiptReferencesKey = "italk.memory.receiptReferences.v1"
    private func persistReceiptReferences() {
        if let data = try? JSONEncoder().encode(receiptReferences) { UserDefaults.standard.set(data, forKey: receiptReferencesKey) }
    }
    private func attachReceipt(_ turn: UUID, changes: [MemoryChange]) {
        var refs = receiptReferences[turn] ?? []
        for change in changes {
            refs.removeAll { $0.id == change.item.id }
            refs.append(.init(id: change.item.id, revision: change.item.revision, label: change.kind == .added ? "新增" : "更新"))
        }
        receiptReferences[turn] = refs
        persistReceiptReferences()
    }
    private struct UndoMemory { let id: UUID; let revision: Int; let previous: MemoryItem?; let deleted: Bool; let created: Date }
    @ObservationIgnored private var reversibleMemory: [String: UndoMemory] = [:]
    private func registerUndo(id: UUID, revision: Int, previous: MemoryItem?, deleted: Bool = false) -> ActionUndo {
        reversibleMemory = reversibleMemory.filter { Date.now.timeIntervalSince($0.value.created) < 600 }
        if reversibleMemory.count >= 20, let oldest = reversibleMemory.min(by: { $0.value.created < $1.value.created })?.key { reversibleMemory.removeValue(forKey: oldest) }
        let token = UUID().uuidString
        reversibleMemory[token] = UndoMemory(id: id, revision: revision, previous: previous, deleted: deleted, created: .now)
        return ActionUndo("memory_change", .object(["token": .string(token)]))
    }
    @ObservationIgnored private let receiptKey = "italk.memory.chatReceipts.v1"
    private func receipt(_ turn: UUID, _ label: String) {
        chatReceipts[turn] = label
        // Store only generic status, never the remembered private content.
        if let data = try? JSONEncoder().encode(chatReceipts) { UserDefaults.standard.set(data, forKey: receiptKey) }
    }

    /// Switch on and the iTalk privacy switch for memory (Settings › 隐私与权限) agree: either one off stops reading and learning.
    var isActive: Bool { settings.enabled && (platform?.settings.isOn(.memory) ?? true) }

    func bind(platform: AgentPlatform) { self.platform = platform }

    func load(legacy: [MemoryRecord] = []) async {
        if !legacy.isEmpty {
            try? await store.importLegacy(legacy.map { ($0.id, $0.content, $0.sensitive, $0.createdAt, $0.updatedAt, $0.revision) })
        }
        await reload()
        loaded = true
    }

    private func reload() async {
        try? await store.purgeExpired()
        items = await store.all()
        settings = await store.settings()
    }

    func pairedSnapshot() async -> PairedMemorySnapshot {
        let snap = await store.export()
        return .init(items: snap.items.filter{ !SecretScanner.looksSecret($0.text) }, tombstones: snap.tombstones)
    }
    func applyPairedSnapshot(_ snapshot: PairedMemorySnapshot?, settings next: MemorySettings) async throws {
        if let snapshot {
            try await store.merge(items: snapshot.items.filter{ $0.text.count <= MemoryStore.maxLength && !SecretScanner.looksSecret($0.text) }, tombstones: snapshot.tombstones)
            _ = try await store.resolveSlotConflicts()
        }
        if next != settings {
            try await store.setSettings(next)
            platform?.settings.set(.memory, next.enabled)
            PersonalPlaces.shared.refresh()
        }
        if snapshot != nil || next != settings { await reload() }
    }

    // MARK: UI operations

    func add(_ text: String, kind: MemoryKind = .fact) async throws {
        _ = try await store.add(text: text, kind: kind, source: .user, sensitive: MandarinRouter.isPotentiallySensitive(text), respectSwitch: false)
        await reload()
    }

    func update(_ id: UUID, text: String? = nil, kind: MemoryKind? = nil, pinned: Bool? = nil, expectedRevision: Int? = nil) async throws {
        let sensitive = text.map { MandarinRouter.isPotentiallySensitive($0) }
        try await store.update(id, text: text, kind: kind, pinned: pinned, sensitive: sensitive, expectedRevision: expectedRevision)
        await reload()
    }

    func delete(_ id: UUID) async { reversibleMemory = reversibleMemory.filter { $0.value.id != id }; if notice?.itemId == id { notice = nil }; try? await store.delete(id); await reload() }
    func deleteAll() async {
        reversibleMemory.removeAll(); PersonalPlaces.shared.clear()
        do {
            try await store.deleteAll()
            chatReceipts.removeAll(); receiptReferences.removeAll()
            UserDefaults.standard.removeObject(forKey: receiptKey)
            UserDefaults.standard.removeObject(forKey: receiptReferencesKey)
        } catch { /* Preserve the UI references if deletion did not succeed. */ }
        notice = nil; await reload()
    }

    func setEnabled(_ on: Bool) async {
        var s = settings; s.enabled = on
        try? await store.setSettings(s)
        platform?.settings.set(.memory, on)
        PersonalPlaces.shared.refresh()
        await reload()
    }
    func setReferenceChatHistory(_ on: Bool) async { var s = settings; s.referenceChatHistory = on; try? await store.setSettings(s); await reload() }
    func setLearnAutomatically(_ on: Bool) async { var s = settings; s.learnAutomatically = on; try? await store.setSettings(s); await reload() }

    func search(_ query: String) -> [MemoryItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return items }
        return items.filter { $0.text.localizedCaseInsensitiveContains(q) }
    }

    // MARK: Notices (agent-made changes are visible and reversible)

    func dismissNotice() { notice = nil }

    func undo(_ n: MemoryNotice) async {
        guard isActive, notice?.id == n.id else { return }
        do {
            try await store.restoreChange(id: n.itemId, expectedRevision: n.revision, previous: n.previous, wasDeleted: n.change == .forgotten)
            reversibleMemory = reversibleMemory.filter { $0.value.id != n.itemId }
        } catch {
            // A later user edit/deletion invalidates this stale notice. Never overwrite it.
        }
        if notice?.id == n.id { notice = nil }
        await reload()
    }

    // MARK: iCloud sync

    /// Switches iCloud sync on or off. On: each device keeps its own encrypted file in the app's iCloud Drive folder and merges the others' files.
    func setSyncEnabled(_ on: Bool) async {
        UserDefaults.standard.set(on, forKey: Self.syncKey)
        if on { await startSync() } else {
            await syncEngine?.leave(); syncEngine = nil; syncStatus = .off
        }
    }

    /// Called when the app becomes active and after the person changes something: a round of merging with the other devices.
    func syncNow() async {
        guard syncEnabled else { return }
        if syncEngine == nil { await startSync(); return }
        syncStatus = .syncing
        let report = await syncEngine!.sync()
        apply(report)
        await reload()
    }

    private func startSync() async {
        let transport = ICloudDriveSyncTransport()
        if case .failure(let why) = transport.available() { syncEngine = nil; syncStatus = .unavailable(Self.explain(why)); return }
        guard let key = SyncKeychain.key() else { syncStatus = .unavailable("无法创建加密密钥。请确认已开启 iCloud 钥匙串。"); return }
        let engine = MemorySyncEngine(store: store, transport: transport, crypto: AESGCMSyncCrypto(keyData: key), deviceId: SyncKeychain.deviceId())
        syncEngine = engine; syncStatus = .syncing
        await engine.start()
        apply(await engine.sync())
        await reload()
    }

    private func apply(_ r: MemorySyncEngine.Report) {
        if let e = r.error { syncStatus = .offline(e) }
        else if r.otherKeyFiles > 0 && r.devicesSeen == 0 { syncStatus = .unavailable("另一台设备的加密密钥还没有通过 iCloud 钥匙串同步过来。请稍后再试，并确认两台设备都开启了 iCloud 钥匙串。") }
        else { syncStatus = .synced(.now) }
    }

    private static func explain(_ e: SyncTransportError) -> String {
        switch e { case .unavailable(let why): why; case .notDownloadedYet: "iCloud 文件还在下载，稍后会自动重试。" }
    }

    // MARK: Agent tools

    func hooks() -> MemoryHooks {
        MemoryHooks(
            enabled: { [weak self] in self?.isActive ?? false },
            save: { [weak self] text in
                guard let self else { return .refused("记忆暂不可用") }
                do {
                    let before = await self.store.all()
                    let r = try await self.store.add(text: text, kind: .fact, source: .agent, sensitive: MandarinRouter.isPotentiallySensitive(text))
                    let previous = before.first { $0.id == r.item.id }
                    let undo = self.registerUndo(id: r.item.id, revision: r.item.revision, previous: previous)
                    self.notice = MemoryNotice(change: r.outcome == .added ? .added : .updated, text: r.item.text, itemId: r.item.id, revision: r.item.revision, previous: previous)
                    await self.reload()
                    return r.outcome == .added ? .saved(id: r.item.id.uuidString, undo: undo) : .merged(id: r.item.id.uuidString, undo: undo)
                } catch MemoryStoreError.refusedSecret { return .refused("这条内容像是密码、证件号、银行卡号或密钥，iTalk 不会记住这类信息。") }
                catch MemoryStoreError.invalid { return .refused("记忆需要是一句简短的话（500 字以内）。") }
                catch { return .refused("这条记忆未保存。") }
            },
            search: { [weak self] query in
                guard let self else { return [] }
                // Health-related memories stay out of tool results while a cloud model is in use unless the person allowed it.
                let allowSensitive = !(self.platform?.cloudInUse ?? false) || (self.platform?.settings.isOn(.cloudHealthData) ?? false)
                return await self.store.search(query, limit: 10, includeSensitive: allowSensitive).map { ($0.id.uuidString, $0.text) }
            },
            update: { [weak self] id, text in
                guard let self, let uuid = UUID(uuidString: id), let before = await self.store.item(uuid) else { return (false, nil) }
                guard let updated = try? await self.store.update(uuid, text: text, sensitive: MandarinRouter.isPotentiallySensitive(text), expectedRevision: before.revision) else { return (false, nil) }
                let undo = self.registerUndo(id: uuid, revision: updated.revision, previous: before)
                self.notice = MemoryNotice(change: .updated, text: text, itemId: uuid, revision: updated.revision, previous: before)
                await self.reload(); return (true, undo)
            },
            forget: { [weak self] id in
                guard let self, let uuid = UUID(uuidString: id), let before = await self.store.item(uuid) else { return (false, nil) }
                guard (try? await self.store.delete(uuid)) == true else { return (false, nil) }
                let undo = self.registerUndo(id: uuid, revision: before.revision + 1, previous: before, deleted: true)
                self.notice = MemoryNotice(change: .forgotten, text: before.text, itemId: uuid, revision: before.revision + 1, previous: before)
                await self.reload(); return (true, undo)
            },
            source: store,
            home: { [weak self] in
                guard let self, self.isActive, self.platform?.settings.isOn(.location) != false else { return nil }
                if let fixed = PersonalPlaces.shared.home(), fixed.source == "confirmed_home" { return fixed }
                if let explicit = await self.store.itemForSlot("home.address") { return PersonalHome(address: explicit.text, source: "stated_home") }
                return PersonalPlaces.shared.home()
            },
            setHomeHere: { [weak self] in
                guard let self, self.isActive else { throw ToolFailure("长期记忆未开启", retryable: false) }
                try await PersonalPlaces.shared.storeCurrentHome()
            },
            undoChange: { [weak self] token in
                guard let self, self.isActive, let entry = self.reversibleMemory[token], Date.now.timeIntervalSince(entry.created) < 600 else { throw ToolFailure("记忆撤销凭证已过期或不可用", retryable: false) }
                try await self.store.restoreChange(id: entry.id, expectedRevision: entry.revision, previous: entry.previous, wasDeleted: entry.deleted)
                self.reversibleMemory[token] = nil; self.notice = nil; await self.reload()
            },
            learningNotice: { [weak self] turn, changes, stage in
                let tag = turn.map { String($0.uuidString.prefix(8)) } ?? "unknown"
                RuntimeLogStore.shared.log(.info, category: "memory", "学习诊断", detail: "turn=\(tag) \(stage)")
                guard let self, let last = changes.last else { return }
                if let turn {
                    self.attachReceipt(turn, changes: changes)
                    self.receipt(turn, "已更新记忆 · \(self.receiptReferences[turn]?.count ?? changes.count) 条")
                }
                self.notice = MemoryNotice(change: last.kind == .added ? .added : .updated, text: last.item.text, itemId: last.item.id, revision: last.item.revision, previous: last.previous)
                Task { @MainActor in await self.reload() }

            })
    }
}

/// Local-only location evidence. No continuous GPS polling; the system delivers completed visits.
@MainActor @Observable final class PersonalPlaces: NSObject, CLLocationManagerDelegate {
    static let shared = PersonalPlaces()
    private struct DataFile: Codable {
        var enabled = false
        var visits: [PersonalVisitEvidence] = []
        var confirmed: PersonalHome?
        var inferred: PersonalHome?
        var inferredID: UUID?
    }
    @ObservationIgnored private let manager = CLLocationManager()
    @ObservationIgnored private let url: URL
    private var data = DataFile()
    private(set) var status = ""
    private var pendingManual = false
    @ObservationIgnored private var homeWaiter: CheckedContinuation<Void, any Error>?
    @ObservationIgnored private var homeTimeout: Task<Void, Never>?
    var enabled: Bool { data.enabled }
    var homeLabel: String { data.confirmed != nil ? "已手动设置" : (home()?.source == "learned_home" ? "已学习（可能的家）" : "尚未学习") }
    override init() {
        url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("iTalk/personal-places.json")
        super.init()
        if let raw = try? Data(contentsOf: url), let saved = try? AgentCoding.decoder().decode(DataFile.self, from: raw) { data = saved }
        manager.delegate = self; manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        refresh()
    }
    private var authorized: Bool { manager.authorizationStatus == .authorizedAlways || manager.authorizationStatus == .authorizedWhenInUse }
    private var allowed: Bool { AgentPlatform.shared.settings.isOn(.memory) && AgentPlatform.shared.settings.isOn(.location) }
    @discardableResult private func save() -> Bool {
        do { try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true); try AgentCoding.encoder().encode(data).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]); return true }
        catch { status = "地点资料保存失败"; return false }
    }
    func storeCurrentHome() async throws {
        guard allowed, authorized, !pendingManual else { throw ToolFailure("定位不可用或正在设置家庭位置", retryable: true) }
        try await withCheckedThrowingContinuation { continuation in
            homeWaiter = continuation
            setCurrentHome()
            homeTimeout = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(12))
                guard !Task.isCancelled else { return }
                self?.finishHome(error: ToolFailure("获取当前位置超时，未保存家庭位置", retryable: true))
            }
        }
    }
    private func finishHome(error: (any Error)? = nil) {
        pendingManual = false; homeTimeout?.cancel(); homeTimeout = nil
        let waiter = homeWaiter; homeWaiter = nil
        if let error { status = "家庭位置未保存"; waiter?.resume(throwing: error) } else { waiter?.resume() }
    }
    func refresh() {
        if data.enabled, allowed, authorized { manager.startMonitoringVisits() } else { manager.stopMonitoringVisits() }
    }
    func setEnabled(_ value: Bool) {
        data.enabled = value
        if !value { data.visits = []; data.inferred = nil; data.inferredID = nil }
        save()
        if value, allowed, manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        refresh()
    }
    func setCurrentHome() {
        guard allowed else { status = "请先开启记忆与位置权限"; return }
        pendingManual = true; status = "正在获取当前位置"
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        else if authorized { manager.requestLocation() }
        else { pendingManual = false; status = "请在系统设置中允许定位" }
    }
    func clear() { finishHome(error: ToolFailure("设置已取消", retryable: false)); data.confirmed = nil; data.inferred = nil; data.inferredID = nil; data.visits = []; status = "已清除地点记录"; save() }
    func candidates() -> [PersonalPlaceCandidate] {
        guard data.enabled, allowed, authorized else { return [] }
        return PersonalPlaceEvidence.candidates(data.visits)
    }
    func acceptHome(_ id: UUID) {
        guard data.confirmed == nil, let candidate = candidates().first(where: { $0.id == id }) else { return }
        data.inferred = .init(latitude: candidate.latitude, longitude: candidate.longitude, source: "learned_home"); data.inferredID = id; save()
    }
    func home() -> PersonalHome? {
        guard allowed, authorized else { return nil }
        if let fixed = data.confirmed { return fixed }
        guard let id = data.inferredID, candidates().contains(where: { $0.id == id }) else { return nil }
        return data.inferred
    }
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            self.refresh()
            if self.pendingManual, self.authorized { self.manager.requestLocation() }
            else if self.pendingManual, self.manager.authorizationStatus == .denied || self.manager.authorizationStatus == .restricted { self.finishHome(error: ToolFailure("定位权限不可用", retryable: false)) }
        }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didVisit visit: CLVisit) {
        let lat = visit.coordinate.latitude, lon = visit.coordinate.longitude, arrival = visit.arrivalDate, departure = visit.departureDate, accuracy = visit.horizontalAccuracy
        Task { @MainActor in
            guard self.data.enabled, self.allowed, self.authorized, accuracy > 0, accuracy <= 200, arrival != .distantPast, departure != .distantFuture, departure > arrival, departure <= .now else { return }
            self.data.visits.removeAll { $0.departed < Date.now.addingTimeInterval(-30*86400) }
            guard !self.data.visits.contains(where: { abs($0.arrived.timeIntervalSince(arrival)) < 60 && abs($0.departed.timeIntervalSince(departure)) < 60 }) else { return }
            self.data.visits.append(.init(latitude: lat, longitude: lon, arrived: arrival, departed: departure))
            if self.data.visits.count > 256 { self.data.visits = Array(self.data.visits.suffix(256)) }; self.save()
        }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        let lat = loc.coordinate.latitude, lon = loc.coordinate.longitude, accuracy = loc.horizontalAccuracy, stamp = loc.timestamp
        Task { @MainActor in
            guard self.pendingManual else { return }
            guard self.allowed, self.authorized, accuracy > 0, accuracy <= 200, abs(stamp.timeIntervalSinceNow) < 120, MapNavigationLink.valid(latitude: lat, longitude: lon) else { self.finishHome(error: ToolFailure("定位不够准确，请重试", retryable: true)); return }
            let before = self.data
            self.data.confirmed = .init(latitude: lat, longitude: lon, source: "confirmed_home")
            guard self.save() else { self.data = before; self.finishHome(error: ToolFailure("家庭位置写入失败", retryable: true)); return }
            self.status = "已设置当前位置为家"; self.finishHome()
        }
    }
    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in if self.pendingManual { self.finishHome(error: ToolFailure("定位失败，请重试", retryable: true)) } }
    }
}
