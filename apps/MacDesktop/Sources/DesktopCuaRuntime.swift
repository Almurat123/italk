import Foundation
import CoreGraphics

/// In-process, version-locked Cua ABI. No MCP listener or shell is exposed.
/// Only the existing authenticated desktop bridge constructs these calls.
@MainActor final class DesktopCuaRuntime {
    enum Tool: String {
        case windowState = "get_window_state", click, drag, scroll, typeText = "type_text", pressKey = "press_key", hotkey
        case endSession = "end_session"
    }
    /// Host-owned identity, never accepted from the model. Match the SDK's
    /// 60 s idle ceiling with a shorter observation lease. A fresh read may
    /// establish another lease; an input may never silently replace one.
    struct WindowScope: Equatable, Sendable {
        let owner: String
        let app: String
        let pid: Int
        let window: UInt32
    }
    struct WindowLease: Equatable, Sendable {
        let scope: WindowScope
        let label: String
        let created: TimeInterval
        var lastUsed: TimeInterval
        func valid(at now: TimeInterval) -> Bool { now - created < 240 && now - lastUsed < 45 }
    }
    private var windowLease: WindowLease?
    // IT-1222-CU-PIXELS (DesktopNativeModelBridge.swift). The real system
    // cursor is a composited window, not an input recipient. Never exempt
    // app-owned overlays, including ones that name themselves "Cursor".
    static func isSystemCursor(level:Int,name:String,executable:String,frame:CGRect,pointer:CGPoint)->Bool {
        guard level==Int(CGWindowLevelForKey(.cursorWindow)),name=="Cursor",frame.contains(pointer) else{return false}
        let base="/System/Library/PrivateFrameworks/SkyLight.framework/"
        return executable==base+"Versions/A/Resources/WindowServer" || executable==base+"Resources/WindowServer"
    }
    // IT-1222-CU-ROW (DesktopNativeModelBridge.swift). This identifies
    // a candidate compositor only. The live hit and underlying window must agree.
    static func notificationDisplayLayer(level:Int,bundle:String,executable:String,frame:CGRect,displays:[CGRect])->Bool {
        level==Int(CGWindowLevelForKey(.dockWindow))+1 && bundle=="com.apple.notificationcenterui" &&
            executable=="/System/Library/CoreServices/NotificationCenter.app/Contents/MacOS/NotificationCenter" &&
            displays.contains(frame)
    }
    // IT-1222-CU-POINTER (ComputerInputRouting.swift). Only untargeted
    // keystrokes go to the keyboard owner. The other routes carry an
    // exact window and an independently checked point or element token.
    static func usesWindowTarget(_ action:String)->Bool {
        switch action {
        case "click_at","double_click","right_click","scroll_at","drag",
             "click","scroll","focus_element","set_value","window_action": return true
        default: return false
        }
    }
    // IT-1222-CU-ROW (DesktopNativeModelBridge.swift). A driver token identifies a
    // node. Only a press action makes it a native click. A bounded visible row
    // can instead receive one window-relative pointer event after live checks.
    enum ClickRoute: String { case press, windowPoint = "window_point" }
    static func clickRoute(role:String,label:String,frame:CGRect,window:CGRect,token:Bool,press:Bool,enabled:Bool)->ClickRoute? {
        guard enabled,frame.width>0,frame.height>0,window.contains(CGPoint(x:frame.midX,y:frame.midY)),
              !["AXWindow","AXApplication","AXMenuBar","AXSheet","AXDialog","AXSystemDialog","AXUnknown"].contains(role) else{return nil}
        if token && press{return .press}
        // IT-1222-CU-COMPOSER. An editor can lose its placeholder on focus or
        // navigation. A text role and visible bounds suffice for a pointer.
        let editor = ["AXTextArea","AXTextField","AXSearchField"].contains(role)
        guard window.contains(frame),frame != window,editor || !label.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else{return nil}
        switch role {
        case "AXButton","AXLink","AXRadioButton","AXCheckBox","AXTab","AXMenuButton","AXPopUpButton",
             "AXRow","AXCell","AXStaticText","AXImage","AXTextField","AXSearchField","AXTextArea","AXComboBox":
            return .windowPoint
        default:return nil
        }
    }
    // IT-1222-CU-COMPOSER. Driver JSON numbers and native AX CGFloat
    // values must agree before a row can be linked to its control.
    static func rectangle(_ d:[String:Any],width:String="width",height:String="height")->CGRect? {
        func number(_ key:String)->Double? {
            guard let n=d[key] as? NSNumber,CFGetTypeID(n) != CFBooleanGetTypeID(),n.doubleValue.isFinite else{return nil}
            return n.doubleValue
        }
        guard let x=number("x"),let y=number("y"),let w=number(width),let h=number(height),w>0,h>0 else{return nil}
        return CGRect(x:x,y:y,width:w,height:h)
    }
    static func nearEditor(button:CGRect,field:CGRect)->Bool {
        guard !field.isEmpty,!button.isEmpty,button.width<=128,button.height<=88 else{return false}
        let dx=max(0,max(field.minX-button.maxX,button.minX-field.maxX))
        let dy=max(0,max(field.minY-button.maxY,button.minY-field.maxY))
        return dx<=72 && dy<=60
    }
    static func windowPixel(_ point:CGPoint,frame:CGRect,size:CGSize)->(Int,Int)? {
        guard frame.width>0,frame.height>0,frame.contains(point),
              size.width.isFinite,size.height.isFinite,(1...65536).contains(size.width),(1...65536).contains(size.height) else{return nil}
        return (min(Int(size.width)-1,Int((point.x-frame.minX)/frame.width*size.width)),
                min(Int(size.height)-1,Int((point.y-frame.minY)/frame.height*size.height)))
    }
    // IT-1223-CU-EDIT (DesktopNativeModelBridge.swift). A focused AX window
    // can have a different title during navigation. Require a one-to-one
    // live mapping in both directions when the AX number is unavailable.
    static func windowBinding(id:UInt32, number:UInt32?, live:[UInt32], axMatches:Int,
                              sameAXWindow:Bool, confirmedFocus:Bool)->Bool {
        guard id>0,sameAXWindow,axMatches==1,live==[id],confirmedFocus else{return false}
        return number == nil || number == 0 || number == id
    }
    static func inputState(front:Bool, window:UInt32, focused:UInt32?, active:Bool) -> String {
        guard front else { return "background" }
        guard let focused else { return "focus_unconfirmed" }
        guard focused == window else { return "different_focused_window" }
        return active ? "recent_user_input" : "focused_idle"
    }
    // IT-1223-CU-IDLE (DesktopNativeModelBridge.swift). Counters do not
    // identify an event's source. They can only invalidate a bounded wait
    // for the normal idle gate. No event contents are accessed or persisted.
    struct InputSample:Equatable,Sendable {
        let keys:[UInt32],buttons:[UInt32],movement:UInt32,wheel:UInt32,drags:[UInt32]
        static func current()->Self {
            func count(_ type:CGEventType)->UInt32 {
                CGEventSource.counterForEventType(.hidSystemState,eventType:type)
            }
            return Self(keys:[.keyDown,.keyUp,.flagsChanged].map(count),
                        buttons:[.leftMouseDown,.leftMouseUp,.rightMouseDown,.rightMouseUp,.otherMouseDown,.otherMouseUp].map(count),
                        movement:count(.mouseMoved),wheel:count(.scrollWheel),
                        drags:[.leftMouseDragged,.rightMouseDragged,.otherMouseDragged].map(count))
        }
        func consistent(with tool:Tool,from prior:Self)->Bool {
            guard self != prior,drags==prior.drags else{return false}
            switch tool {
            case .click:
                guard keys==prior.keys,wheel==prior.wheel,buttons.count==6,prior.buttons.count==6,
                      buttons.dropFirst(2).elementsEqual(prior.buttons.dropFirst(2)) else{return false}
                let down=buttons[0] &- prior.buttons[0],up=buttons[1] &- prior.buttons[1]
                return down==up && down<=1
            case .typeText,.hotkey,.pressKey:
                return buttons==prior.buttons && wheel==prior.wheel && movement==prior.movement
            case .scroll:
                return keys==prior.keys && buttons==prior.buttons
            default:return false
            }
        }
    }
    struct IdleBoundary:Sendable {
        let sample:InputSample
        let ended:TimeInterval
        func accepts(_ current:InputSample,at now:TimeInterval)->Bool {
            current==sample && now>=ended && now-ended<2.10
        }
    }
    struct Failure: Error, Sendable {
        let code: String
        let executionState: String
        let abiStatus: Int32?
        let driverCode: String?
        init(_ code: String, executionState: String = "unknown", abiStatus: Int32? = nil, driverCode: String? = nil) {
            self.code = code; self.executionState = executionState; self.abiStatus = abiStatus; self.driverCode = driverCode
        }
        var receipt: [String: Any] {
            var result: [String: Any] = ["ok": false, "error": code, "executionState": executionState, "driver": "cua"]
            if let abiStatus { result["abiStatus"] = Int(abiStatus) }
            if let driverCode { result["driverCode"] = driverCode }
            return result
        }
    }
    private struct RawResponse: Sendable {
        let json: String?
        let error: String?
        let status: Int32
    }
    // A refusal payload can contain arbitrary screen text. Only forward a
    // bounded, machine-shaped code, and never use unknown codes to authorize
    // retries or an alternative input path.
    nonisolated private static func machineCode(_ object: [String: Any]) -> String? {
        let error = object["error"] as? [String: Any]
        let refusal = object["refusal"] as? [String: Any]
        let values = [error?["code"], refusal?["code"], object["code"], object["refusal"]]
        return values.compactMap { $0 as? String }.first {
            $0.count <= 80 && $0.range(of: "^[a-z][a-z0-9_]{1,79}$", options: .regularExpression) != nil
        }
    }
    // IT-1222-CU-SCOPE (remote/agent/src/server.mjs). A menu bar plus unlabeled frame controls is not
    // evidence that the renderer's conversation list is accessible.
    static func onlyWindowChrome(_ rows: [[String:Any]]) -> Bool {
        rows.contains { $0["role"] as? String == "AXWindow" } && rows.allSatisfy { row in
            switch row["role"] as? String {
            case "AXWindow","AXMenuBar","AXMenuBarItem": return true
            case "AXButton": return (row["label"] as? String ?? "").isEmpty
            default: return false
            }
        }
    }
    static func webContentPending(_ body: [String: Any]) -> Bool {
        // The pinned SDK returns its own nonempty diagnostic string, not
        // arbitrary accessibility labels. Forward only a machine state.
        guard let note = body["web_content_pending"] as? String else { return false }
        return !note.isEmpty
    }
    /// Newer SDKs can report a restored raise or activation even if the
    /// endpoint foreground sample is unchanged. Absence is not proof.
    static func reportedDisturbance(_ body: [String: Any]) -> Bool {
        guard let event = body["user_disturbance"] as? [String: Any] else { return false }
        return event["window_raised"] as? Bool == true || event["app_activated"] as? Bool == true
    }
    static func refusal(_ result: [String: Any]) -> Failure? {
        let body = result["structuredContent"] as? [String: Any] ?? [:]
        guard result["isError"] as? Bool == true || body["effect"] as? String == "refused" || body["refusal"] != nil || (body["effect"] == nil && body["code"] != nil) else { return nil }
        let code = machineCode(body) ?? machineCode(result)
        // The SDK documents stale_revision as a pre-input rejection. For
        // other refusals require explicit zero delivery and not_committed;
        // an error flag alone is not proof that an input never happened.
        let delivery = body["delivery"] as? [String: Any]
        // CUA 0.76.2 documents background_unavailable as a pre-input
        // capability refusal (for example, a desktop-target scroll cannot
        // preserve background focus). It is therefore a definite
        // not-dispatched receipt, not an ambiguous delivery outcome.
        let definite = code == "stale_revision" || code == "background_unavailable" || code == "invalid_action_target" ||
            (body["committed"] as? String == "not_committed" && delivery?["delivered_count"] as? Int == 0)
        return Failure("cua_driver_refused", executionState: definite ? "not_dispatched" : "unknown", driverCode: code)
    }
    private final class Handle: @unchecked Sendable {
        let pointer: OpaquePointer
        init(_ pointer: OpaquePointer) { self.pointer = pointer }
        deinit { italk_cua_close(pointer) }
    }
    private final class Request: @unchecked Sendable {
        let owner: Handle
        let pointer: OpaquePointer
        init?(_ owner: Handle) {
            guard let pointer = italk_cua_request_new(owner.pointer) else { return nil }
            self.owner = owner; self.pointer = pointer
        }
        deinit { italk_cua_request_free(pointer) }
        func cancel() { italk_cua_request_cancel(pointer) }
        func run(_ tool: String, _ arguments: String) -> RawResponse {
            var status: Int32 = -1
            let result = italk_cua_request_run(pointer, tool, arguments, &status)
            let error = italk_cua_request_take_error(pointer)
            defer { if let result { italk_cua_string_free(result) }; if let error { italk_cua_string_free(error) } }
            return RawResponse(json: result.flatMap { String(validatingUTF8: $0) }, error: error.flatMap { String(validatingUTF8: $0) }, status: status)
        }
    }
    private var handle: Handle?
    private var active = false
    private var initializationFailed = false
    private let now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// Revoke the local capability before any awaited cleanup. End-session
    /// is idempotent, and the driver retains the existing Standard ceiling.
    func closeWindowSession() async {
        guard let old = windowLease else { return }
        windowLease = nil
        _ = try? await call(.endSession, ["session": old.label])
    }
    func observeWindow(_ scope: WindowScope, _ arguments: [String: Any]) async throws -> (envelope: [String: Any], lease: String) {
        if let old = windowLease, old.scope != scope || !old.valid(at: now()) {
            await closeWindowSession()
        }
        try Task.checkCancellation()
        if windowLease == nil {
            let time = now()
            windowLease = WindowLease(scope: scope, label: "italk-" + UUID().uuidString.lowercased(), created: time, lastUsed: time)
        }
        guard let lease = windowLease, lease.scope == scope else { throw Failure("cua_session_changed", executionState: "not_dispatched") }
        var payload = arguments
        payload["session"] = lease.label
        do {
            let envelope = try await call(.windowState, payload)
            guard windowLease?.label == lease.label else { throw Failure("cua_session_changed", executionState: "not_dispatched") }
            windowLease?.lastUsed = now()
            return (envelope, lease.label)
        } catch {
            // A failed observation cannot mint handles. The next read may
            // establish a new session, but never replay a mutation.
            await closeWindowSession()
            throw error
        }
    }
    func performWindowAction(_ tool: Tool, scope: WindowScope, lease: String, arguments: [String: Any]) async throws -> [String: Any] {
        guard let current = windowLease, current.scope == scope, current.label == lease, current.valid(at: now()) else {
            throw Failure("cua_session_changed", executionState: "not_dispatched")
        }
        var payload = arguments
        payload["session"] = current.label
        let result = try await call(tool, payload)
        if windowLease?.label == current.label { windowLease?.lastUsed = now() }
        return result
    }
    static var packaged: Bool {
        guard let path = Bundle.main.privateFrameworksURL?.appendingPathComponent("libcua_driver_sdk.dylib").path else { return false }
        return FileManager.default.isReadableFile(atPath: path)
    }
    func ready() -> Bool {
        if handle != nil { return true }
        guard !initializationFailed, let path = Bundle.main.privateFrameworksURL?.appendingPathComponent("libcua_driver_sdk.dylib").path,
              let p = italk_cua_open(path) else { initializationFailed = true; return false }
        let loaded = Handle(p)
        guard let raw = italk_cua_metadata(p) else { initializationFailed = true; return false }
        defer { italk_cua_string_free(raw) }
        guard let data = String(validatingUTF8: raw)?.data(using: .utf8),
              let metadata = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              metadata["driver_version"] as? String == "0.76.2",
              metadata["contract_version"] as? String == "0.9.0",
              metadata["embedded"] as? Bool == true,
              metadata["pid"] as? Int == Int(ProcessInfo.processInfo.processIdentifier) else {
            initializationFailed = true; return false
        }
        handle = loaded; return true
    }
    func call(_ tool: Tool, _ arguments: [String: Any]) async throws -> [String: Any] {
        try Task.checkCancellation()
        guard !active, ready(), let handle, let request = Request(handle),
              let json = String(data: try JSONSerialization.data(withJSONObject: arguments), encoding: .utf8) else { throw Failure("cua_driver_unavailable", executionState: "not_dispatched") }
        active = true; defer { active = false }
        let raw = await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { (c: CheckedContinuation<RawResponse, Never>) in
                DispatchQueue.global(qos: .userInitiated).async { c.resume(returning: request.run(tool.rawValue, json)) }
            }
        }, onCancel: { request.cancel() })
        try Task.checkCancellation()
        guard raw.status == 0, let json = raw.json, let data = json.data(using: .utf8) else {
            let errorObject = raw.error.flatMap { $0.data(using: .utf8) }.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            throw Failure("cua_abi_failure", abiStatus: raw.status, driverCode: errorObject.flatMap(Self.machineCode))
        }
        guard let result = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw Failure("cua_invalid_response") }
        if let failure = Self.refusal(result) { throw failure }
        return result
    }
}
