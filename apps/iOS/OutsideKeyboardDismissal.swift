import SwiftUI
import UIKit

@MainActor enum AppFeedback {
    private static let generator = UIImpactFeedbackGenerator(style: .medium)
    private static let soft = UIImpactFeedbackGenerator(style: .light)
    /// Touch-down confirmation for press-to-talk; deliberately not rate-limited with `medium`.
    static func light() {
        guard UIApplication.shared.applicationState == .active else { return }
        soft.impactOccurred(intensity: 0.7); soft.prepare()
    }
    private static var lastImpact = -Double.infinity
    static func medium(minimumInterval: Double = 0.08) {
        let now = ProcessInfo.processInfo.systemUptime
        guard UIApplication.shared.applicationState == .active, now - lastImpact >= minimumInterval else { return }
        lastImpact = now; generator.impactOccurred(); generator.prepare()
    }
}

struct AppInteractionFeedback: UIViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> OutsideKeyboardDismissal.ProbeView {
        let view = OutsideKeyboardDismissal.ProbeView(); view.isUserInteractionEnabled = false
        view.moved = { [weak coordinator = context.coordinator] in coordinator?.attach(to: $0) }
        return view
    }
    func updateUIView(_ view: OutsideKeyboardDismissal.ProbeView, context: Context) { context.coordinator.attach(to: view.window) }
    static func dismantleUIView(_ view: OutsideKeyboardDismissal.ProbeView, coordinator: Coordinator) { coordinator.attach(to: nil) }
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private weak var window: UIWindow?
        private lazy var tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        private lazy var adjustment = UIPanGestureRecognizer(target: self, action: #selector(adjusted(_:)))
        private lazy var press: UILongPressGestureRecognizer = {
            let gesture = UILongPressGestureRecognizer(target: self, action: #selector(pressed(_:)))
            gesture.minimumPressDuration = 0.5; return gesture
        }()
        func attach(to value: UIWindow?) {
            guard window !== value else { return }
            for gesture in [tap, press, adjustment] {
                window?.removeGestureRecognizer(gesture)
                gesture.cancelsTouchesInView = false; gesture.delaysTouchesBegan = false; gesture.delaysTouchesEnded = false
                gesture.delegate = self; value?.addGestureRecognizer(gesture)
            }
            window = value
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard gestureRecognizer === adjustment else { return true }
            var view = touch.view
            while let current = view {
                if current is UISlider || current is UISwitch || current is UIPickerView || current is UIDatePicker { return true }
                view = current.superview
            }
            return false
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
        @objc private func tapped() { AppFeedback.medium() }
        @objc private func pressed(_ gesture: UILongPressGestureRecognizer) {
            if gesture.state == .began { AppFeedback.medium(minimumInterval: 0.65) }
        }
        @objc private func adjusted(_ gesture: UIPanGestureRecognizer) {
            if gesture.state == .ended { AppFeedback.medium() }
        }
    }
}

struct OutsideKeyboardDismissal: UIViewRepresentable {
    var enabled: Bool
    var isSuppressed: () -> Bool = { false }
    var excluded: () -> CGRect
    var dismiss: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        view.moved = { [weak coordinator = context.coordinator] window in coordinator?.attach(to: window) }
        return view
    }
    func updateUIView(_ uiView: ProbeView, context: Context) {
        if context.coordinator.enabled && !enabled { uiView.window?.endEditing(true) }
        context.coordinator.enabled = enabled
        context.coordinator.isSuppressed = isSuppressed
        context.coordinator.excluded = excluded
        context.coordinator.dismiss = dismiss
        context.coordinator.attach(to: uiView.window)
    }
    static func dismantleUIView(_ uiView: ProbeView, coordinator: Coordinator) { coordinator.attach(to: nil) }

    final class ProbeView: UIView {
        var moved: ((UIWindow?) -> Void)?
        override func didMoveToWindow() { super.didMoveToWindow(); moved?(window) }
    }
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var enabled = false
        var isSuppressed: () -> Bool = { false }
        var excluded: () -> CGRect = { .zero }
        var dismiss: () -> Void = {}
        private weak var window: UIWindow?
        private lazy var recognizer: UITapGestureRecognizer = {
            let gesture = UITapGestureRecognizer(target: self, action: #selector(tapped))
            gesture.cancelsTouchesInView = false
            gesture.delaysTouchesBegan = false; gesture.delaysTouchesEnded = false
            gesture.delegate = self
            return gesture
        }()
        func attach(to value: UIWindow?) {
            guard window !== value else { return }
            window?.removeGestureRecognizer(recognizer)
            window = value
            value?.addGestureRecognizer(recognizer)
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard enabled, !isSuppressed(), !excluded().contains(touch.location(in: window)) else { return false }
            var view = touch.view
            while let current = view {
                if current is UITextField || current is UITextView || current is UIControl { return false }
                view = current.superview
            }
            return true
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }
        @objc private func tapped() { window?.endEditing(true); dismiss() }
    }
}

struct RevealSidebarPanGesture: UIViewRepresentable {
    var enabled: Bool
    var isSuppressed: () -> Bool = { false }
    var isOpen: () -> Bool
    var excludedComposer: () -> CGRect
    var onBegan: () -> Void
    var onChanged: (CGFloat) -> Void
    var onEnded: (CGFloat, CGFloat) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> OutsideKeyboardDismissal.ProbeView {
        let view = OutsideKeyboardDismissal.ProbeView()
        view.isUserInteractionEnabled = false
        view.moved = { [weak coordinator = context.coordinator] window in coordinator?.attach(to: window) }
        return view
    }

    func updateUIView(_ uiView: OutsideKeyboardDismissal.ProbeView, context: Context) {
        let c = context.coordinator
        c.enabled = enabled
        c.isSuppressed = isSuppressed
        c.isOpen = isOpen
        c.excludedComposer = excludedComposer
        c.onBegan = onBegan
        c.onChanged = onChanged
        c.onEnded = onEnded
        c.attach(to: uiView.window)
    }

    static func dismantleUIView(_ uiView: OutsideKeyboardDismissal.ProbeView, coordinator: Coordinator) {
        coordinator.attach(to: nil)
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var enabled = false
        var isSuppressed: () -> Bool = { false }
        var isOpen: () -> Bool = { false }
        var excludedComposer: () -> CGRect = { .zero }
        var onBegan: () -> Void = {}
        var onChanged: (CGFloat) -> Void = { _ in }
        var onEnded: (CGFloat, CGFloat) -> Void = { _, _ in }

        private weak var window: UIWindow?
        private lazy var pan: UIPanGestureRecognizer = {
            let gesture = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            gesture.maximumNumberOfTouches = 1
            gesture.cancelsTouchesInView = true
            gesture.delaysTouchesBegan = false
            gesture.delaysTouchesEnded = false
            gesture.delegate = self
            return gesture
        }()

        func attach(to value: UIWindow?) {
            guard window !== value else { return }
            window?.removeGestureRecognizer(pan)
            window = value
            value?.addGestureRecognizer(pan)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard enabled, !isSuppressed(), let window, window.rootViewController?.presentedViewController == nil else { return false }
            let open = isOpen()
            let point = touch.location(in: window)
            if !open && excludedComposer().contains(point) { return false }

            var current = touch.view
            while let view = current {
                if view is UISlider || view is UISwitch || view is UIPickerView || view is UIDatePicker { return false }
                if !open {
                    if view is UITextField { return false }
                    if let tv = view as? UITextView, tv.isEditable || tv.selectedRange.length > 0 { return false }
                    if point.x > 34, let sv = view as? UIScrollView, sv.isScrollEnabled,
                       sv.contentSize.width > sv.bounds.width + 2 {
                        return false
                    }
                }
                current = view.superview
            }
            return true
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === pan, enabled, !isSuppressed(), let window,
                  window.rootViewController?.presentedViewController == nil else { return false }
            let v = pan.velocity(in: window)
            let t = pan.translation(in: window)
            let useVelocity = abs(v.x) > 1 || abs(v.y) > 1
            let dx = useVelocity ? v.x : t.x
            let dy = useVelocity ? v.y : t.y
            guard abs(dx) > abs(dy) * 1.45 else { return false }
            return isOpen() ? (dx < 0) : (dx > 0)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            false
        }

        @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
            guard let window else { return }
            let tx = gesture.translation(in: window).x
            let vx = gesture.velocity(in: window).x
            switch gesture.state {
            case .began:
                onBegan()
                onChanged(tx)
            case .changed:
                onChanged(tx)
            case .ended, .cancelled, .failed:
                onEnded(tx, vx)
            default:
                break
            }
        }
    }
}
