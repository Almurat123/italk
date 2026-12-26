import AppKit
import SwiftUI
import CoreGraphics
import Combine
import QuartzCore

/// Visual-only feedback. Panels never accept mouse or keyboard input, and are
/// never an input target, a capture source, or an authorization mechanism.
final class DesktopCUAPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    init(level: NSWindow.Level, name: String) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        title = name
        self.level = level
        // Prevent AppKit's automatic window-order/resize animation from
        // temporarily scaling the overlay away from its exact target frame.
        animationBehavior = .none
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        // Window-specific capture still targets the foreign window ID. Do
        // not depend on sharingType to exclude pixels on modern macOS.
    }
}

enum DesktopCUAGeometry {
    static func appKitRect(_ cgRect: CGRect, primaryTop: CGFloat) -> CGRect {
        CGRect(x: cgRect.minX, y: primaryTop - cgRect.maxY,
               width: cgRect.width, height: cgRect.height)
    }
    struct IslandLayout: Equatable {
        let frame: CGRect
        let wing: CGFloat
        let attached: Bool
        let topHeight: CGFloat
        let detailHeight: CGFloat
        var compactHeight: CGFloat { frame.height - detailHeight }
        var railWidth: CGFloat { max(0, frame.width - 36) }

        func revealsDetail(at point: CGPoint, expanded: Bool) -> Bool {
            let bottom = frame.maxY - compactHeight
            let area = CGRect(x: frame.midX - railWidth / 2, y: bottom, width: railWidth, height: 14)
            return area.contains(point) || (expanded && frame.insetBy(dx: -3, dy: -3).contains(point))
        }
    }

    static func islandLayout(screen: CGRect, visible: CGRect, notchHeight: CGFloat, notchCenter: CGFloat, notchWidth: CGFloat) -> IslandLayout {
        let attached = notchHeight > 0
        let bounds = attached ? screen : visible
        let center = attached ? min(bounds.maxX, max(bounds.minX, notchCenter)) : bounds.midX
        let available = max(0, min(center - bounds.minX, bounds.maxX - center))
        let gap = attached ? min(max(0, notchWidth), available * 2) : min(104, max(0, bounds.width - 88))
        let wing = max(0, min(32, available - gap / 2))
        let width = gap + 2 * wing
        let top = attached ? bounds.maxY : bounds.maxY - 5
        let row = attached ? notchHeight : 27
        let compact = row + (attached ? 12 : 9)
        // Keep a fixed nonactivating host. Only the black surface inside it opens downward.
        let detail = min(43, max(0, top - bounds.minY - compact))
        let frame = CGRect(x: center - width / 2, y: top - compact - detail, width: width, height: compact + detail)
        return IslandLayout(frame: frame, wing: wing, attached: attached, topHeight: row, detailHeight: detail)
    }
}

@MainActor private final class DesktopCUAFeedbackState: ObservableObject {
    @Published var app = ""
    @Published var action = ""
    @Published var active = false
    @Published var islandLayout: DesktopCUAGeometry.IslandLayout?
    @Published var detailVisible = false
    @Published var pulseID = UUID()
    @Published var pulseAction = "click"
}

private struct DesktopCUAIslandShape: Shape {
    var attached: Bool
    func path(in rect: CGRect) -> Path {
        if !attached { return RoundedRectangle(cornerRadius: 16, style: .continuous).path(in: rect) }
        let w = rect.width, h = rect.height, r = min(10, rect.height / 2)
        var p = Path()
        p.move(to: .zero)
        p.addLine(to: CGPoint(x: w, y: 0))
        p.addQuadCurve(to: CGPoint(x: w - 5, y: 5), control: CGPoint(x: w - 5, y: 0))
        p.addLine(to: CGPoint(x: w - 5, y: h - r))
        p.addQuadCurve(to: CGPoint(x: w - 5 - r, y: h), control: CGPoint(x: w - 5, y: h))
        p.addLine(to: CGPoint(x: 5 + r, y: h))
        p.addQuadCurve(to: CGPoint(x: 5, y: h - r), control: CGPoint(x: 5, y: h))
        p.addLine(to: CGPoint(x: 5, y: 5))
        p.addQuadCurve(to: .zero, control: CGPoint(x: 5, y: 0))
        p.closeSubpath()
        return p
    }
}

private struct DesktopCUARail: View {
    let active: Bool
    let width: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let animated = active && !reduceMotion
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: !animated)) { context in
            let phase = animated ? sin(context.date.timeIntervalSinceReferenceDate * 2.8) : 0
            let cyan = Color(red: 0.43, green: 0.89, blue: 1)
            Capsule()
                .fill(LinearGradient(colors: [.clear, .blue, cyan, .blue, .clear], startPoint: .leading, endPoint: .trailing))
                .overlay {
                    Capsule()
                        .fill(LinearGradient(colors: [.clear, .white, .clear], startPoint: .leading, endPoint: .trailing))
                        .frame(width: width * 0.28)
                        .offset(x: width * 0.34 * phase)
                }
                .frame(width: width, height: 1.5)
                .shadow(color: cyan.opacity(0.38), radius: 2)
                .opacity(active ? 1 : 0.57)
        }
    }
}

private struct DesktopCUAIslandView: View {
    @ObservedObject var state: DesktopCUAFeedbackState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        if let layout = state.islandLayout {
            let expanded = state.detailVisible && layout.detailHeight >= 38
            let offset: CGFloat = layout.attached ? 2.5 : 1
            let iconSize = min(20, max(0, min(layout.wing - 10, layout.topHeight - 4)))
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    if iconSize > 0 {
                        BrandMark(size: iconSize).frame(width: layout.wing).offset(x: offset)
                        Spacer(minLength: 0)
                        Circle()
                            .fill(Color(red: 0.44, green: 0.83, blue: 1))
                            .frame(width: min(6, iconSize), height: min(6, iconSize))
                            .shadow(color: .cyan.opacity(0.55), radius: 3)
                            .opacity(state.active ? 1 : 0.65)
                            .frame(width: layout.wing).offset(x: -offset)
                    }
                }.frame(height: layout.topHeight)
                DesktopCUARail(active: state.active, width: layout.railWidth)
                    .frame(height: layout.compactHeight - layout.topHeight)
                if expanded {
                    VStack(spacing: 2) {
                        Text(state.action.isEmpty ? "电脑操作" : state.action)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white)
                        if !state.app.isEmpty {
                            Text(state.app)
                                .font(.system(size: 11))
                                .foregroundStyle(.white.opacity(0.68))
                                .truncationMode(.middle)
                        }
                    }
                    .lineLimit(1)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 7)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
                }
            }
            .frame(width: layout.frame.width, height: expanded ? layout.frame.height : layout.compactHeight, alignment: .top)
            .clipped()
            .background { DesktopCUAIslandShape(attached: layout.attached).fill(.black) }
            .frame(width: layout.frame.width, height: layout.frame.height, alignment: .top)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.21), value: expanded)
            .accessibilityHidden(true)
        }
    }
}

/// A compositor-only gradient. The feathered mask is rebuilt only when the
/// logical window dimensions change, not on every animation frame. This
/// avoids a full-size SwiftUI blur/render loop during local model inference.
private final class DesktopCUABorderView: NSView {
    private let glow = CAGradientLayer()
    private let feather = CALayer()
    private var maskSize = CGSize.zero
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer = CALayer()
        layer?.masksToBounds = true
        glow.type = .conic
        glow.colors = [
            NSColor(red:0.24,green:0.59,blue:1,alpha:0.95).cgColor,
            NSColor(red:0.28,green:0.84,blue:1,alpha:0.48).cgColor,
            NSColor(red:0.54,green:0.47,blue:1,alpha:0.88).cgColor,
            NSColor(red:0.24,green:0.59,blue:1,alpha:0.28).cgColor,
            NSColor(red:0.24,green:0.59,blue:1,alpha:0.95).cgColor
        ]
        glow.locations = [0,0.25,0.48,0.79,1]
        glow.startPoint = CGPoint(x:0.5,y:0.5)
        glow.endPoint = CGPoint(x:1,y:0.5)
        layer?.addSublayer(glow)
        layer?.mask = feather
        setAccessibilityElement(false)
    }
    required init?(coder:NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layout() {
        super.layout()
        guard bounds.width>0,bounds.height>0,bounds.size != maskSize else {return}
        maskSize=bounds.size
        let rect=CGRect(origin:.zero,size:maskSize)
        let radius=min(13,min(rect.width,rect.height)/2)
        let width=min(24,min(rect.width,rect.height)/5)
        let diagonal=hypot(rect.width,rect.height)+2
        CATransaction.begin();CATransaction.setDisableActions(true)
        glow.bounds=CGRect(x:0,y:0,width:diagonal,height:diagonal)
        glow.position=CGPoint(x:rect.midX,y:rect.midY)
        feather.frame=rect
        feather.sublayers=[]
        // Each disjoint 1pt ring has a smooth inward opacity falloff. The
        // center remains transparent; nothing can paint beyond the window.
        let steps=max(1,Int(ceil(width)))
        for i in 0..<steps {
            let a=CGFloat(i)*width/CGFloat(steps),b=CGFloat(i+1)*width/CGFloat(steps)
            let outer=rect.insetBy(dx:a,dy:a),inner=rect.insetBy(dx:b,dy:b)
            let path=CGMutablePath()
            path.addRoundedRect(in:outer,cornerWidth:max(0,radius-a),cornerHeight:max(0,radius-a))
            path.addRoundedRect(in:inner,cornerWidth:max(0,radius-b),cornerHeight:max(0,radius-b))
            let ring=CAShapeLayer();ring.frame=rect;ring.path=path;ring.fillRule = .evenOdd
            let fraction=(a+b)/(2*width)
            let alpha=0.74*pow(1-fraction,2.8)
            ring.fillColor=NSColor(white:1,alpha:alpha).cgColor
            feather.addSublayer(ring)
        }
        CATransaction.commit()
    }
    func setAnimating(_ visible:Bool) {
        guard visible,!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            glow.removeAnimation(forKey:"edge-flow");return
        }
        guard glow.animation(forKey:"edge-flow")==nil else{return}
        let rotation=CABasicAnimation(keyPath:"transform.rotation.z")
        rotation.fromValue=0;rotation.toValue=Double.pi*2;rotation.duration=8
        rotation.repeatCount = .infinity;rotation.timingFunction=CAMediaTimingFunction(name:.linear)
        glow.add(rotation,forKey:"edge-flow")
    }
}

private struct DesktopCUAPulseView: View {
    @ObservedObject var state: DesktopCUAFeedbackState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    var body: some View {
        ZStack {
            Circle().stroke(Color.cyan.opacity(0.65), lineWidth: 1.6)
                .frame(width: 26, height: 26)
                .scaleEffect(expanded && !reduceMotion ? 2.1 : 1)
                .opacity(expanded && !reduceMotion ? 0 : 0.85)
            Circle().fill(Color.blue.opacity(0.17)).frame(width: 23, height: 23)
            Circle().strokeBorder(.white.opacity(0.85), lineWidth: 1).frame(width: 12, height: 12)
            Circle().fill(Color.cyan).frame(width: 5, height: 5)
        }
        .frame(width: 68, height: 68)
        .onChange(of: state.pulseID, initial: true) { _, _ in
            expanded = false
            if !reduceMotion { withAnimation(.easeOut(duration: 0.48)) { expanded = true } }
        }
        .accessibilityHidden(true)
    }
}

@MainActor final class DesktopComputerUseFeedback {
    static let shared = DesktopComputerUseFeedback()
    private let state = DesktopCUAFeedbackState()
    private var island: DesktopCUAPanel?
    private var border: DesktopCUAPanel?
    private var pulse: DesktopCUAPanel?
    private var active: [String: (app: String, action: String)] = [:]
    private var requestOrder: [String] = []
    private var remoteSessions: Set<String> = []
    private var localSessions: Set<String> = []
    private var hasSession: Bool { !remoteSessions.isEmpty || !localSessions.isEmpty }
    // IT-1222-CU-PROBE (permission-coordinator.mjs). Keep the background
    // bridge responsive only while a Computer Use session is live. Allow sleep.
    private var sessionActivity: NSObjectProtocol?
    private func updateSessionActivity() {
        if hasSession {
            if sessionActivity == nil {
                sessionActivity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "iTalk Computer Use")
            }
        } else if let activity = sessionActivity {
            ProcessInfo.processInfo.endActivity(activity)
            sessionActivity = nil
        }
    }
    private var target: (pid: pid_t, window: UInt32)?
    private var targetFrame: CGRect?
    private var pulseHide: Task<Void, Never>?
    private var dismissTask: Task<Void, Never>?
    private var trackTask: Task<Void, Never>?
    private var railHoverStart: TimeInterval?

    private func actionName(_ action: String) -> String {
        switch action {
        case "open_app": "打开应用"
        case "focus_app": "切换窗口"
        case "observe", "observe_window", "find_controls", "capture", "screenshot": "观察屏幕"
        case "click", "click_at": "点击"
        case "double_click": "双击"
        case "right_click": "右键点击"
        case "type", "set_value": "输入文字"
        case "key", "global_key", "system_shortcut": "键盘操作"
        case "scroll", "scroll_at": "滚动"
        case "drag": "拖动"
        case "screen_vision": "理解画面"
        case "list_apps", "list_windows": "查找窗口"
        case "focus_element": "聚焦控件"
        case "window_action": "调整窗口"
        default: "电脑操作"
        }
    }
    func begin(id: String, app: String?, action: String) {
        dismissTask?.cancel(); dismissTask = nil
        let title = app.flatMap { id in
            NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.localizedName
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.deletingPathExtension().lastPathComponent
        } ?? ""
        if let app, app != "*", target != nil,
           NSRunningApplication(processIdentifier: target!.pid)?.bundleIdentifier != app {
            clearTarget()
        }
        active[id] = (title, actionName(action))
        requestOrder.removeAll { $0 == id }; requestOrder.append(id)
        if !title.isEmpty { state.app = title }
        state.action = actionName(action); state.active = true
        showIsland()
        startTracking()
    }
    func setRemoteSessions(_ ids: [String]) {
        let wasActive = hasSession
        remoteSessions = Set(ids)
        sessionChanged(wasActive: wasActive)
    }
    func beginLocalSession(id: String) {
        let wasActive = hasSession
        localSessions.insert(id)
        sessionChanged(wasActive: wasActive)
    }
    func endLocalSession(id: String) {
        let wasActive = hasSession
        localSessions.remove(id)
        sessionChanged(wasActive: wasActive)
    }
    private func sessionChanged(wasActive: Bool) {
        updateSessionActivity()
        if hasSession {
            dismissTask?.cancel(); dismissTask = nil
            if active.isEmpty {
                state.active = false
                state.action = wasActive ? "准备下一步" : "开始操作"
                if !wasActive { state.app = "" }
            }
            showIsland(); startTracking()
        } else if wasActive && active.isEmpty {
            hide()
        }
    }
    func end(id: String) {
        guard active.removeValue(forKey: id) != nil else { return }
        requestOrder.removeAll { $0 == id }
        if let next = requestOrder.last.flatMap({ active[$0] }) {
            if !next.app.isEmpty { state.app = next.app }
            state.action = next.action
            return
        }
        state.active = false
        state.action = "准备下一步"
        dismissTask?.cancel()
        if hasSession { return }
        // Retain a brief, truthful between-step indicator to avoid flashing
        // between individual tool calls. Never imply the task has completed.
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(2200))
            guard !Task.isCancelled, let self, self.active.isEmpty, !self.hasSession else { return }
            self.hide()
        }
    }
    func clear() {
        active.removeAll(); requestOrder.removeAll()
        remoteSessions.removeAll(); localSessions.removeAll()
        updateSessionActivity()
        dismissTask?.cancel(); dismissTask = nil
        hide()
    }
    private func hide() {
        trackTask?.cancel(); trackTask = nil
        pulseHide?.cancel(); pulseHide = nil
        island?.orderOut(nil); hideBorder(); pulse?.orderOut(nil)
        target = nil; targetFrame = nil
        state.active = false; state.app = ""; state.action = ""
        railHoverStart = nil; state.detailVisible = false; state.islandLayout = nil
        // No TimelineView animation/rendering or polling while idle.
        island = nil; border = nil; pulse = nil
    }
    private func clearTarget() {
        target = nil; targetFrame = nil
        hideBorder(); pulse?.orderOut(nil)
    }
    private func hideBorder() {
        (border?.contentView as? DesktopCUABorderView)?.setAnimating(false)
        border?.orderOut(nil)
    }
    /// Only call after the host has resolved an exact, validated window ID.
    func window(pid: pid_t, id: UInt32) {
        guard !active.isEmpty else { return }
        if target?.pid != pid || target?.window != id { targetFrame = nil; pulse?.orderOut(nil) }
        target = (pid, id)
        updateTarget()
    }
    /// The visual pulse is emitted only after the input has passed all target
    /// checks, immediately before actual dispatch. It is not a fake cursor.
    func inputPoint(_ point: CGPoint, action: String) {
        guard !active.isEmpty, let target, targetFrame != nil,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid,
              let primary = NSScreen.screens.first else { return }
        if pulse == nil {
            let p = DesktopCUAPanel(level: .normal, name: "iTalk Computer Use Action")
            p.contentView = NSHostingView(rootView: DesktopCUAPulseView(state: state))
            pulse = p
        }
        let center = CGPoint(x: point.x, y: primary.frame.maxY - point.y)
        let frame = CGRect(x: center.x - 34, y: center.y - 34, width: 68, height: 68)
        state.pulseAction = action; state.pulseID = UUID()
        pulse?.setFrame(frame, display: true)
        pulse?.order(.above, relativeTo: Int(target.window))
        pulseHide?.cancel()
        pulseHide = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(620))
            guard !Task.isCancelled else { return }
            self?.pulse?.orderOut(nil)
        }
    }
    /// Exact, process-owned click-through panel identity. The host still
    /// checks WindowServer ordering AND system AX hit ownership; never skip
    /// another process, a real application window, or a system permission UI.
    func ownsPassthroughWindow(number: UInt32, pid: pid_t) -> Bool {
        guard pid == ProcessInfo.processInfo.processIdentifier else { return false }
        return [island, border, pulse].compactMap { $0 }.contains {
            $0.windowNumber == Int(number) && $0.ignoresMouseEvents && !$0.canBecomeKey && !$0.canBecomeMain
        }
    }
    private func showIsland() {
        guard let screen = preferredScreen() else { return }
        if island == nil {
            let p = DesktopCUAPanel(level: NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 1), name: "iTalk Computer Use")
            p.contentView = NSHostingView(rootView: DesktopCUAIslandView(state: state))
            island = p
        }
        let notch = screen.safeAreaInsets.top
        let center: CGFloat, gap: CGFloat
        if notch > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            center = (left.maxX + right.minX) / 2
            gap = right.minX - left.maxX
        } else { center = screen.frame.midX; gap = notch > 0 ? 180 : 0 }
        let layout = DesktopCUAGeometry.islandLayout(screen: screen.frame, visible: screen.visibleFrame,
                                                   notchHeight: notch, notchCenter: center, notchWidth: gap)
        if state.islandLayout != layout {
            railHoverStart = nil
            state.detailVisible = false
            state.islandLayout = layout
        }
        // IT-1225-RAIL: sample during the existing session tick. The visual panel stays click-through.
        if layout.revealsDetail(at: NSEvent.mouseLocation, expanded: state.detailVisible) {
            let now = ProcessInfo.processInfo.systemUptime
            if let start = railHoverStart {
                if !state.detailVisible && now - start >= 0.24 { state.detailVisible = true }
            } else {
                railHoverStart = now
            }
        } else {
            railHoverStart = nil
            if state.detailVisible { state.detailVisible = false }
        }
        let frame = layout.frame
        if island?.frame != frame { island?.setFrame(frame, display: true) }
        if island?.isVisible == false {
            island?.alphaValue = 0
            island?.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.18
                island?.animator().alphaValue = 1
            }
        }
    }
    private func preferredScreen() -> NSScreen? {
        // Prefer the physical notch. External monitors/no-notch Macs fall
        // back to the screen containing the target, then the main display.
        if let notched = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) { return notched }
        if let targetFrame, let screen = NSScreen.screens.max(by: {
            let a = $0.frame.intersection(targetFrame), b = $1.frame.intersection(targetFrame)
            return a.width * a.height < b.width * b.height
        }) { return screen }
        return NSScreen.main ?? NSScreen.screens.first
    }
    private func startTracking() {
        guard trackTask == nil else { return }
        trackTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled, let self else { return }
                self.updateTarget()
                self.showIsland()
            }
        }
    }
    private func updateTarget() {
        guard let target, let primary = NSScreen.screens.first,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid,
              let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              // If focus moved to a different window of the same app, hide
              // the old highlight until the host verifies the new exact ID.
              let row = rows.first(where: { row in
                  guard row[kCGWindowOwnerPID as String] as? Int == Int(target.pid),row[kCGWindowLayer as String] as? Int == 0,
                        let bounds=row[kCGWindowBounds as String] as? [String:Any],let rect=CGRect(dictionaryRepresentation:bounds as CFDictionary) else{return false}
                  return rect.width>40 && rect.height>40
              }),row[kCGWindowNumber as String] as? UInt32 == target.window,
              row[kCGWindowIsOnscreen as String] as? Bool == true,
              let bounds = row[kCGWindowBounds as String] as? [String: Any],
              let cg = CGRect(dictionaryRepresentation: bounds as CFDictionary), cg.width > 40, cg.height > 40 else {
            hideBorder(); pulse?.orderOut(nil); targetFrame = nil
            return
        }
        let rect = DesktopCUAGeometry.appKitRect(cg, primaryTop: primary.frame.maxY)
        guard NSScreen.screens.contains(where: { $0.frame.intersects(rect) }) else { hideBorder(); targetFrame = nil; return }
        if border == nil {
            let p = DesktopCUAPanel(level: .normal, name: "iTalk Computer Use Window")
            let view=DesktopCUABorderView(frame:.zero)
            view.autoresizingMask=[.width,.height]
            p.contentView = view
            border = p
        }
        // Keep the panel exactly in the WindowServer's logical-point frame;
        // NSHostingView's content must not add padding or a second corner.
        let frame = rect
        if targetFrame != rect || border?.isVisible == false {
            targetFrame = rect
            border?.setFrame(frame, display: true, animate: false)
            border?.order(.above, relativeTo: Int(target.window))
        }
        (border?.contentView as? DesktopCUABorderView)?.setAnimating(true)
    }
}
