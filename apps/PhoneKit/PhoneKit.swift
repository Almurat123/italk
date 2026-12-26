// IT-1222-SOLO (apps/iOS/PhoneControl.swift). The pinned device library and
// its developer service connection are private to this module.
import Foundation
import Security
import UIKit
import PhoneNative
@preconcurrency import ScreenCaptureKit
import CoreMedia

public enum PhoneIssue: String, LocalizedError {
    case pairing = "请在可信 Wi-Fi 下配对这台 iPhone，并在系统的开发者模式中批准 iTalk。"
    case locked = "请解锁手机并回到 iTalk。"
    case local = "请在系统设置中允许 iTalk 使用本地网络。"
    case route = "本机隧道未就绪。请检查系统 VPN 授权和连接。"
    case unpaired = "本机配对已失效或身份不匹配，请重新配对。"
    case connection = "未连接到本机开发服务，请确认 Wi-Fi、开发者模式与本机隧道。"
    case image = "无法确认开发服务已就绪。请检查网络并重新检查连接。"
    case invalid = "前台应用或控件已变化，已停止操作。请重新观察。"
    case denied = "没有获得系统屏幕共享许可，已停止手机操作。"
    case uncertain = "操作结果未知，禁止重试。"
    case storage = "无法保存本机配对，请解锁后再试。"
    public var errorDescription: String? { rawValue }
}

@available(iOS 27.0, *)
@MainActor public final class LocalPair {
    private let enrollment = SelfPair()
    private static var query: [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrAccount as String:"local-device",
         kSecAttrService as String:"com.italk.assistant.developer.ddi.v1",
         kSecAttrSynchronizable as String:false]
    }
    public init() {}
    public static var present: Bool { SecItemCopyMatching(query as CFDictionary,nil) == errSecSuccess }
    public func pair(published: @escaping @MainActor () -> Void) async throws {
        try Task.checkCancellation()
        defer { enrollment.onPublished = nil }
        do {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void,Error>) in
                enrollment.onPublished = { published() }
                enrollment.start { result in
                    // SelfPair releases its background assertion as this callback returns.
                    // Persist here even when Settings is still in front.
                    c.resume(with: Result { try Self.save(result.get()) })
                }
            }
        } catch let e as FlightFault {
            throw e == .localNetwork ? PhoneIssue.local : PhoneIssue.pairing
        }
    }
    private static func save(_ data: Data) throws {
        guard UIApplication.shared.isProtectedDataAvailable, (1..<65536).contains(data.count) else { throw PhoneIssue.locked }
        let fields:[String:Any] = [kSecValueData as String:data,
            kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(Self.query as CFDictionary,fields as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(Self.query.merging(fields){_,b in b} as CFDictionary,nil)
        }
        guard status == errSecSuccess else { throw PhoneIssue.storage }
    }
    public func cancel() { enrollment.cancel() }
    public static func clear() async throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw PhoneIssue.storage }
        try await RecoveryTunnel().remove()
    }
    fileprivate static func read() throws -> Data {
        var q=query
        q[kSecReturnData as String]=true
        var result:CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary,&result)==errSecSuccess,
              let data=result as? Data,!data.isEmpty else { throw PhoneIssue.pairing }
        return data
    }
}

// One serial executor owns the native handles. Cancellation is the only
// cross-thread mutation, via the library's atomic stop primitive.
private final class Gate: @unchecked Sendable {
    let flag = UnsafeMutablePointer<UInt8>.allocate(capacity:1)
    private let lock = NSLock()
    private var closed = false
    private var firstFrame = true
    func acceptFirstFrame() -> Bool {
        lock.withLock {
            guard firstFrame, !closed else {return false}
            firstFrame = false
            return true
        }
    }
    init() { flag.initialize(to:0) }
    func cancel() { lock.withLock { closed=true; rr_flag_raise(flag) } }
    var stopped: Bool { lock.withLock { closed } }
    deinit { flag.deinitialize(count:1); flag.deallocate() }
}
private actor Channel {
    let gate:Gate
    private var device:OpaquePointer?
    private var context:OpaquePointer?
    init(_ gate:Gate){ self.gate=gate }
    func close() {
        if let context {flight_context_free(context); self.context=nil}
        if let device {rr_device_close(device); self.device=nil}
    }
    func open(_ data:Data,_ port:UInt16) throws -> Bool {
        guard !gate.stopped, device == nil else {throw CancellationError()}
        var result=FlightReach()
        let link=data.withUnsafeBytes { bytes in
            flight_reach_open(port,bytes.bindMemory(to:UInt8.self).baseAddress,bytes.count,gate.flag,&result)
        }
        guard let link else {
            if result.cause == 5 || result.cause == 6 { throw PhoneIssue.unpaired }
            if result.cause == 11 {throw PhoneIssue.locked}
            if result.cause == 10 {throw PhoneIssue.local}
            if result.stage == 2 || result.stage == 3 {return false}
            throw PhoneIssue.connection
        }
        device=link
        rr_device_stop_at(link,gate.flag)
        // Input is gated on the owner's active ScreenCaptureKit presentation.
        rr_device_bare_inputs(link,true)
        context=flight_context_new()
        return true
    }
    func probe() throws -> Int32 {
        guard !gate.stopped, let device else {throw PhoneIssue.connection}
        return flight_image_probe(device)
    }
    func request(_ directory:URL) throws -> Data {
        guard !gate.stopped, let device else {throw PhoneIssue.connection}
        var bytes:UnsafeMutablePointer<UInt8>?
        var count=0
        defer { if let bytes {flight_image_free(bytes,count)} }
        guard flight_image_request(device,directory.path,&bytes,&count)==1,
              let bytes,(1...262144).contains(count) else {throw PhoneIssue.image}
        return Data(bytes:bytes,count:count)
    }
    func install(_ directory:URL,_ ticket:Data) throws {
        guard !gate.stopped, let device, (1...1048576).contains(ticket.count) else {throw PhoneIssue.image}
        _ = ticket.withUnsafeBytes { raw in
            flight_image_install(device,directory.path,raw.bindMemory(to:UInt8.self).baseAddress,raw.count)
        }
    }
    private func take(_ p:UnsafeMutablePointer<CChar>?) -> Data? {
        guard let p else {return nil}
        defer {rr_string_free(p)}
        let n = strnlen(p,524289)
        guard (1...524288).contains(n) else {return nil}
        return Data(bytes:p,count:n)
    }
    private struct Receipt:Decodable {let ok:Bool; let pid:Int64?}
    private func receipt(_ raw:UnsafeMutablePointer<CChar>?) -> Receipt? {
        guard let data=take(raw), let r=try? JSONDecoder().decode(Receipt.self,from:data),r.ok else {return nil}
        return r
    }
    func foreground() throws -> Int64 {
        guard !gate.stopped, let context, let device,
              let pid=receipt(flight_context_read(context,device,1100))?.pid, pid>0 else {throw PhoneIssue.invalid}
        return pid
    }
    func activate(_ bundle:String, from expected:Int64) throws -> Int64 {
        guard let device, try foreground()==expected, !gate.stopped else {throw PhoneIssue.invalid}
        guard let pid=receipt(rr_device_activate(device,bundle))?.pid,pid>0 else {throw PhoneIssue.uncertain}
        return pid
    }
    func snapshot(_ pid:Int64) throws -> Data {
        guard let context,let device, try foreground()==pid, rr_device_way(device)==1,
              let data=take(italk_controls(context,pid)),data.first==91 else {throw PhoneIssue.invalid}
        return data
    }
    func send(_ action:String, x:Double,y:Double, endX:Double,endY:Double,pid:Int64,text:String?) throws {
        guard let device, [x,y,endX,endY].allSatisfy({(0.01...0.99).contains($0)}),
              rr_device_way(device)==1, try foreground()==pid, !gate.stopped else {throw PhoneIssue.invalid}
        let answer:UnsafeMutablePointer<CChar>?
        switch action {
        case "type":
            guard let text, (1...200).contains(text.utf8.count), text.utf8.allSatisfy({(32...126).contains($0)}) else {throw PhoneIssue.invalid}
            answer=rr_device_type(device,text)
        case "tap": answer=rr_device_tap(device,x,y)
        case "swipeLeft","swipeRight","swipeUp","swipeDown":
            answer=rr_device_swipe(device,x,y,endX,endY,360)
        default: throw PhoneIssue.invalid
        }
        guard receipt(answer) != nil else {throw PhoneIssue.uncertain}
    }
}

@available(iOS 27.0, *)
@MainActor public final class PhoneLink {
    private let route = RecoveryTunnel()
    private let gate:Gate
    private let channel:Channel
    private let sharing:LocalPresentation
    private var closing: Task<Bool,Never>?
    public init() {
        let flag=Gate()
        gate=flag
        channel=Channel(flag)
        sharing=LocalPresentation(flag)
    }
    @discardableResult public func stop() async -> Bool {
        gate.cancel()
        if let closing {return await closing.value}
        let cleanup = Task { [sharing, channel, route] in
            let stopped = await sharing.stop()
            await channel.close()
            let disconnected = await route.close()
            return stopped && disconnected
        }
        closing=cleanup
        return await cleanup.value
    }
    public func cancel() {gate.cancel();sharing.cancel();route.requestStop()}
    private func check() throws {
        try Task.checkCancellation()
        guard !gate.stopped, UIApplication.shared.isProtectedDataAvailable else {throw PhoneIssue.locked}
    }
    private func open(_ data:Data) async throws {
        try check()
        let hints=await FlightPort.look()
        let ports=FlightPort.order(.init(adverts:hints.adverts.filter(\.local),denied:hints.denied),remembered:FlightPort.remembered())
        for port in ports {
            try check()
            await route.follow(port)
            if try await channel.open(data,port) {
                FlightPort.remember(port);return
            }
        }
        throw hints.denied ? PhoneIssue.local : PhoneIssue.connection
    }
    public func start(progress:@escaping @MainActor (String)->Void, ended:@escaping @MainActor ()->Void) async throws {
        let record=try LocalPair.read()
        try check()
        progress("检查本机连接…")
        // IT-1222-EMBED (PhoneControl.swift). Only iTalk owns the tunnel lifecycle.
        do { try await route.start() } catch { throw PhoneIssue.route }
        try await open(record)
        let state=try await channel.probe()
        if state==2 {
            progress("准备开发者磁盘映像…")
            do {
                let files=try await FlightAssets.prepare(progress:{ _ in })
                try check()
                let request=try await channel.request(files)
                let ticket=try await FlightAssets.ticket(for:request)
                try check()
                try await channel.install(files,ticket)
            } catch {throw PhoneIssue.image}
        } else if state != 1 && state != 3 {throw PhoneIssue.connection}
        if state != 1 {
            progress("重新连接并验证开发服务…")
            // Only repeat the read after installation. Never resend a ticket
            // because the service list has not refreshed yet.
            for delay in [1, 2, 4] {
                await channel.close()
                try await Task.sleep(for:.seconds(delay))
                try await open(record)
                if try await channel.probe()==1 {break}
                if delay==4 {throw PhoneIssue.image}
            }
        }
        try check()
        guard UIApplication.shared.applicationState == .active,
              try await channel.foreground()==Int64(getpid()) else {throw PhoneIssue.invalid}
        progress("请在系统面板中允许共享整个屏幕")
        try await sharing.begin(ended:ended)
        try check()
    }
    public func visit(_ bundle:String) async throws -> Int64 {
        try check()
        guard sharing.live, UIApplication.shared.applicationState == .active else {throw PhoneIssue.invalid}
        return try await channel.activate(bundle,from:Int64(getpid()))
    }
    @discardableResult public func back(from pid:Int64) async -> Bool {
        guard sharing.live, !gate.stopped, !Task.isCancelled,
              UIApplication.shared.isProtectedDataAvailable,
              let bundle=Bundle.main.bundleIdentifier,
              (try? await channel.activate(bundle,from:pid)) == Int64(getpid()) else {return false}
        for _ in 0..<16 {
            guard sharing.live, !gate.stopped, !Task.isCancelled else {return false}
            if UIApplication.shared.applicationState == .active {
                return (try? await channel.foreground()) == Int64(getpid())
            }
            try? await Task.sleep(for:.milliseconds(80))
        }
        return false
    }
    public func read(pid:Int64) async throws -> Data {
        try check()
        guard sharing.live else {throw PhoneIssue.denied}
        return try await channel.snapshot(pid)
    }
    public func perform(_ action:String,x:Double,y:Double,endX:Double,endY:Double,pid:Int64,text:String?) async throws {
        try check()
        guard sharing.live else {throw PhoneIssue.denied}
        try await channel.send(action,x:x,y:y,endX:endX,endY:endY,pid:pid,text:text)
    }
}

// Keep the system sharing indicator, but never save frames or forward
// pixels to a model. iTalk consumes only approved, filtered control labels.
@available(iOS 27.0, *)
@MainActor private final class LocalPresentation: NSObject, SCContentSharingPickerObserver, SCStreamDelegate, SCStreamOutput {
    nonisolated private let gate:Gate
    private let picker=SCContentSharingPicker.shared
    private var stream:SCStream?
    private var waiting:CheckedContinuation<Void,Error>?
    private var ended:(@MainActor ()->Void)?
    private(set) var live=false
    private var observing=false
    init(_ gate:Gate){self.gate=gate}
    func begin(ended:@escaping @MainActor ()->Void) async throws {
        guard picker.isAvailable, !gate.stopped else {throw PhoneIssue.denied}
        self.ended=ended
        try await withCheckedThrowingContinuation { c in
            waiting=c
            picker.add(self);observing=true
            var config=SCContentSharingPickerConfiguration()
            config.showsMicrophoneControl=false
            picker.defaultConfiguration=config
            picker.isActive=true
            picker.present(using:.display)
            Task { [weak self] in
                try? await Task.sleep(for:.seconds(55))
                if self?.waiting != nil {self?.cancel()}
            }
        }
    }
    func cancel() {
        gate.cancel()
        let c=waiting;waiting=nil
        c?.resume(throwing:PhoneIssue.denied)
        let notify=live ? ended : nil
        live=false;ended=nil
        notify?()
    }
    func stop() async -> Bool {
        let wasLive = live
        ended=nil
        cancel()
        if observing {picker.remove(self);picker.isActive=false;observing=false}
        NotificationCenter.default.removeObserver(self)
        if let running=stream {
            stream=nil
            do { try await running.stopCapture() } catch { return !wasLive }
        }
        return true
    }
    nonisolated func contentSharingPicker(_ picker:SCContentSharingPicker,didCancelFor stream:SCStream?) {
        Task { @MainActor in self.cancel() }
    }
    nonisolated func contentSharingPickerStartDidFailWithError(_ error:Error) {
        Task { @MainActor in self.cancel() }
    }
    nonisolated func contentSharingPicker(_ picker:SCContentSharingPicker,didUpdateWith filter:SCContentFilter,for stream:SCStream?) {
        Task { @MainActor in
            guard self.waiting != nil, self.stream == nil,filter.style == .display,
                  filter.contentRect.height > filter.contentRect.width else {self.cancel();return}
            let settings=SCStreamConfiguration()
            settings.capturesAudio=false
            settings.width=320
            settings.height=Int(320 * filter.contentRect.height / max(1,filter.contentRect.width)) / 2 * 2
            let capture=SCStream(filter:filter,configuration:settings,delegate:self)
            self.stream=capture
            NotificationCenter.default.addObserver(self,selector:#selector(self.locked),
                name:UIApplication.protectedDataWillBecomeUnavailableNotification,object:nil)
            do {
                try capture.addStreamOutput(self,type:.screen,sampleHandlerQueue:DispatchQueue(label:"iTalk.presentation"))
                try await capture.startCapture()
                guard !self.gate.stopped else {try? await capture.stopCapture();return}
            } catch {self.cancel()}
        }
    }
    @objc private func locked(){cancel()}
    nonisolated func stream(_ stream:SCStream,didStopWithError error:Error) {
        gate.cancel()
        Task { @MainActor in self.cancel() }
    }
    nonisolated func stream(_ stream:SCStream,didOutputSampleBuffer sample:CMSampleBuffer,of type:SCStreamOutputType) {
        guard type == .screen, sample.isValid, sample.imageBuffer != nil, gate.acceptFirstFrame() else {return}
        Task { @MainActor in
            guard let c=self.waiting, !self.gate.stopped else {return}
            self.waiting=nil;self.live=true;c.resume()
        }
    }
}
