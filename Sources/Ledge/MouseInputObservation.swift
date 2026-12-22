import AppKit
import CoreGraphics
import Foundation
import LedgeCore

final class MouseInputObservation {
    private final class CapturedGesture {
        let targetID: UInt64
        let eventWindowID: CGWindowID?
        let down: CGEvent
        var gesture: TitlebarGesture

        init(targetID: UInt64, eventWindowID: CGWindowID?, down: CGEvent) {
            self.targetID = targetID
            self.eventWindowID = eventWindowID
            self.down = down
            gesture = TitlebarGesture(mouseDown: down.location)
        }
    }

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var targets: [ControlSnapshot] = []
    private var displays: [DisplayGeometry] = []
    private var ownWindowIDs = Set<CGWindowID>()
    private var captured: CapturedGesture?
    private var suppressUntilMouseUp = false
    private var lastForwardedDragTime: CFTimeInterval = 0
    var onDown: ((CGPoint, CGWindowID?) -> Void)?
    var onManagedDown: ((UInt64, CGPoint) -> Void)?
    var onDrag: ((CGPoint) -> Void)?
    var onUp: ((CGPoint) -> Void)?
    var onCancel: (() -> Void)?
    var onContextClick: (() -> Void)?

    func update(_ snapshot: ServiceSnapshot) {
        targets = snapshot.windows
        displays = snapshot.displays
    }

    func updateOwnWindowIDs(_ ids: Set<CGWindowID>) {
        ownWindowIDs = ids
    }

    func start() -> Bool {
        guard tap == nil else { return true }
        let types: [CGEventType] = [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        let callback: CGEventTapCallBack = { proxy, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let observation = Unmanaged<MouseInputObservation>.fromOpaque(context).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let captured = observation.captured {
                    observation.captured = nil
                    if captured.gesture.shouldForwardClick {
                        captured.down.tapPostEvent(proxy)
                        observation.onDown?(captured.down.location, captured.eventWindowID)
                    } else {
                        observation.suppressUntilMouseUp = true
                        observation.onCancel?()
                    }
                }
                if let tap = observation.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            switch type {
            case .leftMouseDown:
                observation.suppressUntilMouseUp = false
                if let captured = observation.captured {
                    observation.captured = nil
                    if captured.gesture.shouldForwardClick { captured.down.tapPostEvent(proxy) }
                    observation.onCancel?()
                }
                let handled = event.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent)
                let underPointer = event.getIntegerValueField(.mouseEventWindowUnderMousePointer)
                let id = handled > 0 ? handled : underPointer
                let windowID = id > 0 ? CGWindowID(exactly: id) : nil
                if observation.isOwnWindow(windowID: windowID, at: event.location) {
                    return Unmanaged.passUnretained(event)
                }
                if let target = observation.managedTarget(at: event.location, windowID: windowID),
                   let down = event.copy() {
                    observation.captured = CapturedGesture(targetID: target.id, eventWindowID: windowID, down: down)
                    return nil
                }
                observation.onDown?(event.location, windowID)
            case .leftMouseDragged:
                if observation.suppressUntilMouseUp { return nil }
                if let captured = observation.captured {
                    switch captured.gesture.move(to: event.location) {
                    case .pendingClick:
                        return nil
                    case .beginDrag:
                        observation.onManagedDown?(captured.targetID, captured.down.location)
                        observation.lastForwardedDragTime = CFAbsoluteTimeGetCurrent()
                        observation.onDrag?(event.location)
                        return nil
                    case .continueDrag:
                        break
                    }
                    let now = CFAbsoluteTimeGetCurrent()
                    if now - observation.lastForwardedDragTime >= 1.0 / 60.0 {
                        observation.lastForwardedDragTime = now
                        observation.onDrag?(event.location)
                    }
                    return nil
                }
                let now = CFAbsoluteTimeGetCurrent()
                if now - observation.lastForwardedDragTime >= 1.0 / 60.0 {
                    observation.lastForwardedDragTime = now
                    observation.onDrag?(event.location)
                }
            case .leftMouseUp:
                if observation.suppressUntilMouseUp {
                    observation.suppressUntilMouseUp = false
                    return nil
                }
                if let captured = observation.captured {
                    observation.captured = nil
                    if captured.gesture.shouldForwardClick {
                        // Post the original down before returning this up, without re-entering our tap.
                        captured.down.tapPostEvent(proxy)
                        observation.onDown?(captured.down.location, captured.eventWindowID)
                    } else {
                        observation.onUp?(event.location)
                        return nil
                    }
                }
                observation.onUp?(event.location)
            case .rightMouseDown:
                observation.onContextClick?()
            default:
                break
            }
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgAnnotatedSessionEventTap, place: .headInsertEventTap,
                                         options: .defaultTap, eventsOfInterest: mask, callback: callback,
                                         userInfo: Unmanaged.passUnretained(self).toOpaque()),
              let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else { return false }
        self.tap = tap
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        if captured != nil { onCancel?() }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
        captured = nil
        suppressUntilMouseUp = false
        targets.removeAll()
    }

    private func isOwnWindow(windowID: CGWindowID?, at point: CGPoint) -> Bool {
        if let windowID {
            if ownWindowIDs.contains(windowID) { return true }
            // Covers all in-process AppKit windows dynamically (Settings, Onboarding, sheets, NSOpenPanel, popups).
            let targetNumber = Int(windowID)
            if NSApp.windows.contains(where: { $0.windowNumber == targetNumber }) {
                return true
            }
            if AXAccess.isOwnProcessWindow(windowID: windowID) { return true }
            return false
        }
        return AXAccess.isOwnProcessWindow(at: point)
    }

    private func managedTarget(at point: CGPoint, windowID: CGWindowID?) -> ControlSnapshot? {
        let candidates: [ControlSnapshot]
        if let exact = targets.first(where: { $0.windowID == windowID }) {
            candidates = [exact]
        } else {
            // Some apps place a transparent layer-0 child overlay CGWindow (with a different CGWindowID)
            // directly above their AXStandardWindow; fall back to on-screen targets under the pointer
            // and let AXUIElementCopyElementAtPosition verify exact PID and AXWindow CGWindowID.
            candidates = targets
                .filter { !$0.minimized && !$0.fullScreen && $0.onScreen && $0.frame.contains(point) }
                .sorted { lhs, rhs in
                    if lhs.active != rhs.active { return lhs.active }
                    return lhs.visible && !rhs.visible
                }
        }
        for target in candidates {
            guard !target.minimized, !target.fullScreen, !target.busy,
                  target.canResize else { continue }
            let visibleFrame = displays.first(where: { $0.id == target.displayID })?.visibleFrame
            let isRestorableByDrag = target.snapped
                || WindowGeometry.hasMaximizedSize(target.frame, target.usableFrame, visibleFrame: visibleFrame)
            let topInset: CGFloat = target.snapped && target.frame.minY > (visibleFrame?.minY ?? 0) + 8 ? 5 : 0
            guard isRestorableByDrag,
                  point.y >= target.frame.minY + topInset, point.y < target.frame.minY + 64,
                  point.x > target.frame.minX + 90, point.x < target.frame.maxX - 138,
                  AXAccess.isDraggableTitlebar(at: point, pid: target.pid, expectedWindowID: target.windowID) else { continue }
            return target
        }
        return nil
    }
}
