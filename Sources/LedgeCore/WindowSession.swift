import Foundation
import CoreGraphics

public enum WindowCommand: String, Codable {
    case minimize, maximize, restore, snap, close
}

public struct WindowOperation: Equatable {
    public let revision: UInt64
    public let command: WindowCommand
    public let before: CGRect
    public let requested: CGRect?
}

public struct WindowSession {
    public private(set) var restoreFrame: CGRect?
    public private(set) var maximizedFrame: CGRect?
    public private(set) var snappedFrame: CGRect?
    public private(set) var lastNormalFrame: CGRect?
    public private(set) var operation: WindowOperation?
    private var revision: UInt64 = 0

    public init() {}

    public var isSnapped: Bool { snappedFrame != nil }

    public mutating func observe(frame: CGRect, usableFrame: CGRect, visible: Bool, userDragging: Bool = false) {
        guard visible, operation == nil else { return }
        let isMax = WindowGeometry.hasMaximizedSize(frame, usableFrame)
        let matchesSnapped = snappedFrame.map { WindowGeometry.close(frame, to: $0, tolerance: 8) } ?? false
        let matchesMaximized = maximizedFrame.map { WindowGeometry.close(frame, to: $0, tolerance: 8) } ?? false

        if userDragging {
            if !isMax && !matchesSnapped {
                restoreFrame = nil
                maximizedFrame = nil
                snappedFrame = nil
                lastNormalFrame = frame
            }
            return
        }

        if matchesSnapped { return }
        if !isMax && !matchesMaximized {
            snappedFrame = nil
            lastNormalFrame = frame
            if restoreFrame.map({ WindowGeometry.close(frame, to: $0, tolerance: 4) }) == true {
                restoreFrame = nil
                maximizedFrame = nil
            }
        }
    }

    public func showsRestore(frame: CGRect, usableFrame: CGRect) -> Bool {
        if let operation { return operation.command == .maximize }
        if snappedFrame != nil { return false }
        return restoreFrame != nil || WindowGeometry.fillsUsableFrame(frame, usableFrame)
    }

    public func canDragRestore(frame: CGRect, usableFrame: CGRect, visibleFrame: CGRect? = nil) -> Bool {
        if showsRestore(frame: frame, usableFrame: usableFrame) { return true }
        if WindowGeometry.hasMaximizedSize(frame, usableFrame, visibleFrame: visibleFrame) { return true }
        if let snappedFrame, WindowGeometry.close(frame, to: snappedFrame, tolerance: 8) { return true }
        return false
    }

    public mutating func beginZoom(frame: CGRect, usableFrame: CGRect) -> WindowOperation? {
        guard operation == nil else { return nil }
        let restore = showsRestore(frame: frame, usableFrame: usableFrame)
        let requested: CGRect
        if restore {
            let candidate = normalFrame(in: usableFrame)
            requested = WindowGeometry.constrained(candidate, to: usableFrame)
        } else {
            if let snappedFrame, WindowGeometry.close(frame, to: snappedFrame, tolerance: 8) {
                if restoreFrame == nil {
                    restoreFrame = normalFrame(in: usableFrame)
                }
            } else if !WindowGeometry.hasMaximizedSize(frame, usableFrame) {
                restoreFrame = frame
                lastNormalFrame = frame
            }
            snappedFrame = nil
            requested = usableFrame
        }
        revision &+= 1
        let result = WindowOperation(revision: revision, command: restore ? .restore : .maximize,
                                     before: frame, requested: requested)
        operation = result
        return result
    }

    public mutating func beginDragRestore(initial: CGRect, current: CGRect, mouseDown: CGPoint,
                                          usableFrame: CGRect, visibleFrame: CGRect? = nil) -> WindowOperation? {
        guard operation == nil,
              canDragRestore(frame: initial, usableFrame: usableFrame, visibleFrame: visibleFrame),
              WindowGeometry.movedWithoutResizing(from: initial, to: current) else { return nil }
        var normal = normalFrame(in: usableFrame)
        if WindowGeometry.hasMaximizedSize(normal, usableFrame, visibleFrame: visibleFrame) {
            normal = WindowGeometry.defaultRestoreFrame(in: usableFrame)
        }
        let requested = WindowGeometry.dragRestoreFrame(initial: initial, current: current, mouseDown: mouseDown,
                                                        restoredSize: normal.size, within: usableFrame)
        revision &+= 1
        let result = WindowOperation(revision: revision, command: .restore, before: current, requested: requested)
        operation = result
        return result
    }

    public mutating func begin(_ command: WindowCommand, frame: CGRect) -> WindowOperation {
        revision &+= 1
        let result = WindowOperation(revision: revision, command: command, before: frame, requested: nil)
        operation = result
        return result
    }

    public mutating func beginSnap(frame: CGRect, preDragFrame: CGRect? = nil,
                                   target: WindowSnapTarget, usableFrame: CGRect) -> WindowOperation? {
        guard operation == nil else { return nil }
        let savedNormal = resolveNormalFrameToSave(current: frame, preDrag: preDragFrame, usableFrame: usableFrame)
        if let savedNormal {
            restoreFrame = savedNormal
            lastNormalFrame = savedNormal
        }
        if target.zone == .maximize {
            snappedFrame = nil
            revision &+= 1
            let result = WindowOperation(revision: revision, command: .maximize, before: frame, requested: target.frame)
            operation = result
            return result
        }
        maximizedFrame = nil
        revision &+= 1
        let result = WindowOperation(revision: revision, command: .snap, before: frame, requested: target.frame)
        operation = result
        return result
    }

    public func accepts(_ candidate: WindowOperation) -> Bool {
        operation?.revision == candidate.revision
    }

    public mutating func finish(_ candidate: WindowOperation, actual: CGRect, usableFrame: CGRect? = nil, succeeded: Bool) {
        guard accepts(candidate) else { return }
        operation = nil
        if candidate.command == .maximize {
            if succeeded {
                maximizedFrame = actual
                snappedFrame = nil
            } else if WindowGeometry.close(actual, to: candidate.before) {
                restoreFrame = nil
            }
        } else if candidate.command == .snap {
            if succeeded {
                snappedFrame = actual
                maximizedFrame = nil
            } else if WindowGeometry.close(actual, to: candidate.before) {
                snappedFrame = nil
            }
        } else if candidate.command == .restore, succeeded {
            restoreFrame = nil
            maximizedFrame = nil
            snappedFrame = nil
            if let usableFrame {
                if !WindowGeometry.hasMaximizedSize(actual, usableFrame) {
                    lastNormalFrame = actual
                }
            } else {
                lastNormalFrame = actual
            }
        }
    }

    public mutating func suspend() {
        revision &+= 1
        operation = nil
    }

    private func resolveNormalFrameToSave(current: CGRect, preDrag: CGRect?, usableFrame: CGRect) -> CGRect? {
        let isCurrentSnapped = snappedFrame.map { WindowGeometry.close(current, to: $0, tolerance: 8) } ?? false
        let isPreDragSnapped = preDrag.flatMap { candidate in
            snappedFrame.map { WindowGeometry.close(candidate, to: $0, tolerance: 8) }
        } ?? false

        if isCurrentSnapped || isPreDragSnapped {
            if let restoreFrame, !WindowGeometry.hasMaximizedSize(restoreFrame, usableFrame) { return restoreFrame }
            if let lastNormalFrame, !WindowGeometry.hasMaximizedSize(lastNormalFrame, usableFrame) { return lastNormalFrame }
            return nil
        }
        if let preDrag,
           !WindowGeometry.hasMaximizedSize(preDrag, usableFrame),
           WindowGeometry.close(CGRect(origin: .zero, size: preDrag.size),
                                to: CGRect(origin: .zero, size: current.size), tolerance: 8) {
            return preDrag
        }
        if !WindowGeometry.hasMaximizedSize(current, usableFrame) {
            return current
        }
        if let restoreFrame, !WindowGeometry.hasMaximizedSize(restoreFrame, usableFrame) { return restoreFrame }
        if let lastNormalFrame, !WindowGeometry.hasMaximizedSize(lastNormalFrame, usableFrame) { return lastNormalFrame }
        return nil
    }

    private func normalFrame(in usableFrame: CGRect) -> CGRect {
        if let restoreFrame, !WindowGeometry.hasMaximizedSize(restoreFrame, usableFrame) { return restoreFrame }
        if let lastNormalFrame, !WindowGeometry.hasMaximizedSize(lastNormalFrame, usableFrame) { return lastNormalFrame }
        return WindowGeometry.defaultRestoreFrame(in: usableFrame)
    }
}
