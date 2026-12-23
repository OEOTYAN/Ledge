import Foundation
import CoreGraphics

public struct DisplayGeometry: Equatable {
    public let id: UInt32
    public let bounds: CGRect
    public let visibleFrame: CGRect

    public init(id: UInt32, bounds: CGRect, visibleFrame: CGRect) {
        self.id = id
        self.bounds = bounds
        self.visibleFrame = visibleFrame
    }

    public func usableFrame(reserving overlays: [CGRect]) -> CGRect {
        var result = visibleFrame
        for overlay in overlays {
            let intersection = overlay.intersection(bounds)
            guard !intersection.isNull, !intersection.isEmpty else { continue }
            let horizontal = intersection.width >= bounds.width * 0.45
            let vertical = intersection.height >= bounds.height * 0.45
            if horizontal, abs(intersection.maxY - bounds.maxY) <= 8 || abs(intersection.maxY - visibleFrame.maxY) <= 8 {
                result.size.height = max(0, min(result.maxY, intersection.minY) - result.minY)
            } else if horizontal, abs(intersection.minY - bounds.minY) <= 8 || abs(intersection.minY - visibleFrame.minY) <= 8 {
                let bottom = result.maxY
                result.origin.y = max(result.minY, intersection.maxY)
                result.size.height = max(0, bottom - result.minY)
            } else if vertical, abs(intersection.minX - bounds.minX) <= 8 || abs(intersection.minX - visibleFrame.minX) <= 8 {
                let right = result.maxX
                result.origin.x = max(result.minX, intersection.maxX)
                result.size.width = max(0, right - result.minX)
            } else if vertical, abs(intersection.maxX - bounds.maxX) <= 8 || abs(intersection.maxX - visibleFrame.maxX) <= 8 {
                result.size.width = max(0, min(result.maxX, intersection.minX) - result.minX)
            }
        }
        return result.width >= 240 && result.height >= 180 ? result : visibleFrame
    }
}

public enum WindowGeometry {
    public static let controlsSize = CGSize(width: 126, height: 40)

    public static func controlsFrame(in window: CGRect) -> CGRect {
        CGRect(x: window.maxX - controlsSize.width - 6, y: window.minY + 4,
               width: controlsSize.width, height: controlsSize.height)
    }

    public static func display(for frame: CGRect, among displays: [DisplayGeometry]) -> DisplayGeometry? {
        displays.max { lhs, rhs in
            area(frame.intersection(lhs.bounds)) < area(frame.intersection(rhs.bounds))
        }
    }

    public static func close(_ lhs: CGRect, to rhs: CGRect, tolerance: CGFloat = 3) -> Bool {
        abs(lhs.minX - rhs.minX) <= tolerance && abs(lhs.minY - rhs.minY) <= tolerance
            && abs(lhs.width - rhs.width) <= tolerance && abs(lhs.height - rhs.height) <= tolerance
    }

    public static func fillsUsableFrame(_ frame: CGRect, _ usableFrame: CGRect) -> Bool {
        close(frame, to: usableFrame, tolerance: 8)
    }

    public static func hasMaximizedSize(_ frame: CGRect, _ usableFrame: CGRect,
                                        visibleFrame: CGRect? = nil) -> Bool {
        // Any window whose size already fills or exceeds usableFrame (for example, an app that
        // self-maximized to full display.visibleFrame over the bottom taskbar) is maximized-sized
        // and must never be recorded as a normal restore size.
        if frame.width >= usableFrame.width - 12 && frame.height >= usableFrame.height - 12 {
            return true
        }
        if let visibleFrame {
            return frame.width >= visibleFrame.width - 12
                && frame.height >= visibleFrame.height - 12
        }
        return false
    }

    public static func snapTarget(at cursor: CGPoint, among displays: [DisplayGeometry],
                                  usableFrameForDisplay: (UInt32) -> CGRect) -> WindowSnapTarget? {
        guard let display = displays.first(where: { $0.bounds.insetBy(dx: -2, dy: -2).contains(cursor) }) else {
            return nil
        }
        let bounds = display.bounds
        let usable = usableFrameForDisplay(display.id)
        let edgeThreshold: CGFloat = 5
        let cornerHeight: CGFloat = min(max(bounds.height * 0.16, 110), 180)

        let nearLeft = cursor.x <= bounds.minX + edgeThreshold
        let nearRight = cursor.x >= bounds.maxX - edgeThreshold
        let nearTop = cursor.y <= bounds.minY + edgeThreshold
        let nearTopCorner = cursor.y <= bounds.minY + cornerHeight
        let nearBottomCorner = cursor.y >= bounds.maxY - cornerHeight

        let leftWidth = floor(usable.width / 2)
        let rightWidth = usable.width - leftWidth
        let topHeight = floor(usable.height / 2)
        let bottomHeight = usable.height - topHeight

        if nearLeft {
            if nearTopCorner {
                return WindowSnapTarget(
                    zone: .topLeft,
                    displayID: display.id,
                    frame: CGRect(x: usable.minX, y: usable.minY, width: leftWidth, height: topHeight)
                )
            }
            if nearBottomCorner {
                return WindowSnapTarget(
                    zone: .bottomLeft,
                    displayID: display.id,
                    frame: CGRect(x: usable.minX, y: usable.minY + topHeight, width: leftWidth, height: bottomHeight)
                )
            }
            return WindowSnapTarget(
                zone: .leftHalf,
                displayID: display.id,
                frame: CGRect(x: usable.minX, y: usable.minY, width: leftWidth, height: usable.height)
            )
        }

        if nearRight {
            if nearTopCorner {
                return WindowSnapTarget(
                    zone: .topRight,
                    displayID: display.id,
                    frame: CGRect(x: usable.minX + leftWidth, y: usable.minY, width: rightWidth, height: topHeight)
                )
            }
            if nearBottomCorner {
                return WindowSnapTarget(
                    zone: .bottomRight,
                    displayID: display.id,
                    frame: CGRect(x: usable.minX + leftWidth, y: usable.minY + topHeight, width: rightWidth, height: bottomHeight)
                )
            }
            return WindowSnapTarget(
                zone: .rightHalf,
                displayID: display.id,
                frame: CGRect(x: usable.minX + leftWidth, y: usable.minY, width: rightWidth, height: usable.height)
            )
        }

        if nearTop {
            return WindowSnapTarget(zone: .maximize, displayID: display.id, frame: usable)
        }
        return nil
    }

    public static func constrained(_ frame: CGRect, to bounds: CGRect) -> CGRect {
        let size = CGSize(width: min(frame.width, bounds.width), height: min(frame.height, bounds.height))
        return CGRect(x: min(max(frame.minX, bounds.minX), bounds.maxX - size.width),
                      y: min(max(frame.minY, bounds.minY), bounds.maxY - size.height),
                      width: size.width, height: size.height)
    }

    public static func defaultRestoreFrame(in bounds: CGRect) -> CGRect {
        let size = CGSize(width: bounds.width * 0.72, height: bounds.height * 0.76)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                      width: size.width, height: size.height).integral
    }

    public static func resizeFirst(from before: CGRect, to requested: CGRect, within bounds: CGRect) -> Bool {
        let resized = CGRect(origin: before.origin, size: requested.size)
        let moved = CGRect(origin: requested.origin, size: before.size)
        let sizeOverflow = overflow(resized, outside: bounds)
        let moveOverflow = overflow(moved, outside: bounds)
        if abs(sizeOverflow - moveOverflow) > 1 { return sizeOverflow < moveOverflow }
        return requested.width <= before.width && requested.height <= before.height
    }

    public static func movedWithoutResizing(from initial: CGRect, to current: CGRect) -> Bool {
        abs(initial.width - current.width) <= 3 && abs(initial.height - current.height) <= 3
            && (abs(initial.minX - current.minX) >= 2 || abs(initial.minY - current.minY) >= 2)
    }

    public static func dragRestoreFrame(initial: CGRect, current: CGRect, mouseDown: CGPoint,
                                        restoredSize: CGSize, within bounds: CGRect) -> CGRect {
        let horizontalGrab = min(max((mouseDown.x - initial.minX) / max(initial.width, 1), 0), 1)
        let grabPoint = CGPoint(x: current.minX + mouseDown.x - initial.minX,
                                y: current.minY + mouseDown.y - initial.minY)
        let verticalGrab = min(max(mouseDown.y - initial.minY, 0), 48)
        let requested = CGRect(x: grabPoint.x - restoredSize.width * horizontalGrab,
                               y: grabPoint.y - verticalGrab,
                               width: restoredSize.width, height: restoredSize.height)
        return constrained(requested, to: bounds)
    }

    private static func overflow(_ frame: CGRect, outside bounds: CGRect) -> CGFloat {
        max(0, bounds.minX - frame.minX) + max(0, frame.maxX - bounds.maxX)
            + max(0, bounds.minY - frame.minY) + max(0, frame.maxY - bounds.maxY)
    }

    private static func area(_ rect: CGRect) -> CGFloat {
        rect.isNull || rect.isEmpty ? 0 : rect.width * rect.height
    }
}

public enum WindowSnapZone: String, Codable, Equatable {
    case maximize
    case leftHalf
    case rightHalf
    case topLeft
    case bottomLeft
    case topRight
    case bottomRight
}

public struct WindowSnapTarget: Equatable {
    public let zone: WindowSnapZone
    public let displayID: UInt32
    public let frame: CGRect

    public init(zone: WindowSnapZone, displayID: UInt32, frame: CGRect) {
        self.zone = zone
        self.displayID = displayID
        self.frame = frame
    }
}
