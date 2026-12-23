import XCTest
import CoreGraphics
@testable import LedgeCore

final class WindowBehaviorTests: XCTestCase {
    private let bounds = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    private let usable = CGRect(x: 0, y: 30, width: 1920, height: 1011)

    func testTaskbarSharesBottomReservationWithDockWithoutDoubleCounting() {
        let screen = DisplayGeometry(id: 1, bounds: bounds,
                                     visibleFrame: CGRect(x: 0, y: 30, width: 1920, height: 1030))
        let taskbar = CGRect(x: 0, y: 1041, width: 1920, height: 39)
        XCTAssertEqual(screen.usableFrame(reserving: [taskbar]), usable)
        XCTAssertEqual(screen.usableFrame(reserving: [taskbar, taskbar]), usable)
    }

    func testTaskbarOnAnotherMonitorDoesNotShrinkCurrentMonitor() {
        let screen = DisplayGeometry(id: 1, bounds: bounds, visibleFrame: usable)
        XCTAssertEqual(screen.usableFrame(reserving: [CGRect(x: 1920, y: 1041, width: 1920, height: 39)]), usable)
    }

    func testSideTaskbarAndNegativeDisplayCoordinates() {
        let screen = DisplayGeometry(id: 2, bounds: CGRect(x: -1440, y: -200, width: 1440, height: 900),
                                     visibleFrame: CGRect(x: -1440, y: -170, width: 1440, height: 870))
        XCTAssertEqual(screen.usableFrame(reserving: [CGRect(x: -1440, y: -200, width: 60, height: 900)]),
                       CGRect(x: -1380, y: -170, width: 1380, height: 870))
    }

    func testRestoreKeepsOriginalSizeAndNonzeroPosition() {
        let normal = CGRect(x: 460, y: 210, width: 1000, height: 710)
        var session = WindowSession()
        let maximize = session.beginZoom(frame: normal, usableFrame: usable)!
        session.finish(maximize, actual: usable, succeeded: true)
        let restore = session.beginZoom(frame: usable, usableFrame: usable)!
        XCTAssertEqual(restore.command, .restore)
        XCTAssertEqual(restore.requested, normal)
    }

    func testMinimizeAndReappearNeverCreatesAFrameOperation() {
        let normal = CGRect(x: 492, y: 252, width: 1064, height: 775)
        var session = WindowSession()
        session.observe(frame: normal, usableFrame: usable, visible: true)
        let minimize = session.begin(.minimize, frame: normal)
        session.suspend()
        session.observe(frame: normal, usableFrame: usable, visible: false)
        session.observe(frame: normal, usableFrame: usable, visible: true)
        XCTAssertNil(session.operation)
        XCTAssertFalse(session.accepts(minimize))
        XCTAssertFalse(session.showsRestore(frame: normal, usableFrame: usable))
    }

    func testSuspendedMaximizeCannotCompleteAfterWindowRestores() {
        let normal = CGRect(x: 250, y: 140, width: 1100, height: 700)
        var session = WindowSession()
        let oldOperation = session.beginZoom(frame: normal, usableFrame: usable)!
        session.suspend()
        let current = session.begin(.minimize, frame: normal)
        session.finish(oldOperation, actual: usable, succeeded: true)
        XCTAssertEqual(session.operation, current)
        XCTAssertNil(session.maximizedFrame)
    }

    func testTwoWindowsNeverShareRestoreState() {
        var first = WindowSession()
        var second = WindowSession()
        let normal = CGRect(x: 100, y: 100, width: 1100, height: 750)
        _ = first.beginZoom(frame: normal, usableFrame: usable)
        second.observe(frame: normal, usableFrame: usable, visible: true)
        XCTAssertNil(second.restoreFrame)
        XCTAssertNil(second.operation)
    }

    func testShrinkingUsesSizeFirstAndGrowingUsesPositionFirst() {
        let normal = CGRect(x: 400, y: 200, width: 1000, height: 700)
        XCTAssertTrue(WindowGeometry.resizeFirst(from: usable, to: normal, within: usable))
        XCTAssertFalse(WindowGeometry.resizeFirst(from: normal, to: usable, within: usable))
    }

    func testDraggingMaximizedWindowRestoresSizeUnderSameGrabPoint() {
        let normal = CGRect(x: 460, y: 210, width: 1000, height: 710)
        var session = WindowSession()
        let maximize = session.beginZoom(frame: normal, usableFrame: usable)!
        session.finish(maximize, actual: usable, succeeded: true)
        let moved = CGRect(x: 100, y: 130, width: usable.width, height: usable.height)
        let restore = session.beginDragRestore(initial: usable, current: moved,
                                               mouseDown: CGPoint(x: 960, y: 45), usableFrame: usable)!
        XCTAssertEqual(restore.command, .restore)
        XCTAssertEqual(restore.requested, CGRect(x: 560, y: 130, width: 1000, height: 710))
        session.finish(restore, actual: restore.requested!, succeeded: true)
        XCTAssertFalse(session.showsRestore(frame: restore.requested!, usableFrame: usable))
    }

    func testDraggingContentOrResizingDoesNotTriggerRestore() {
        var session = WindowSession()
        XCTAssertNil(session.beginDragRestore(initial: usable, current: usable,
                                               mouseDown: CGPoint(x: 500, y: 45), usableFrame: usable))
        let resized = CGRect(x: 0, y: 30, width: 1600, height: 900)
        XCTAssertNil(session.beginDragRestore(initial: usable, current: resized,
                                               mouseDown: CGPoint(x: 1900, y: 1030), usableFrame: usable))
    }

    func testDragRestoreAtLeftGrabPointDoesNotJumpToScreenOrigin() {
        var session = WindowSession()
        let normal = CGRect(x: 410, y: 238, width: 760, height: 562)
        let maximize = session.beginZoom(frame: normal, usableFrame: usable)!
        session.finish(maximize, actual: usable, succeeded: true)
        let pointerMovedFrame = usable.offsetBy(dx: 170, dy: 110)
        let restore = session.beginDragRestore(initial: usable, current: pointerMovedFrame,
                                               mouseDown: CGPoint(x: 410, y: 45), usableFrame: usable)!
        XCTAssertEqual(restore.requested?.size, normal.size)
        XCTAssertEqual(restore.requested!.minY, 140)
        XCTAssertEqual(restore.requested!.minX, 580 - 760 * (410.0 / 1920.0), accuracy: 0.1)
    }

    func testMaximizedFrameWithFivePixelOffsetStillRestores() {
        var session = WindowSession()
        let offsetMaximized = usable.offsetBy(dx: 0, dy: 5)
        session.observe(frame: offsetMaximized, usableFrame: usable, visible: true)
        XCTAssertNil(session.lastNormalFrame)
        XCTAssertTrue(session.showsRestore(frame: offsetMaximized, usableFrame: usable))
        let moved = offsetMaximized.offsetBy(dx: 40, dy: 70)
        let restore = session.beginDragRestore(initial: offsetMaximized, current: moved,
                                               mouseDown: CGPoint(x: 800, y: 50), usableFrame: usable)!
        XCTAssertLessThan(restore.requested!.width, usable.width)
        XCTAssertLessThan(restore.requested!.height, usable.height)
    }

    func testDragOutToNonMaximizedThenBackToMaximizedPreservesWindowSize() {
        let custom = CGRect(x: 320, y: 180, width: 920, height: 610)
        var session = WindowSession()
        session.observe(frame: custom, usableFrame: usable, visible: true)

        // 1. Snap to top edge (maximize) saves pre-drag custom frame.
        let maxTarget = WindowSnapTarget(zone: .maximize, displayID: 1, frame: usable)
        let maxOp = session.beginSnap(frame: custom.offsetBy(dx: 0, dy: -150), preDragFrame: custom, target: maxTarget, usableFrame: usable)!
        session.finish(maxOp, actual: usable, usableFrame: usable, succeeded: true)
        XCTAssertEqual(session.restoreFrame, custom)

        // 2. Drag out from maximized restores custom size.
        let dragged = usable.offsetBy(dx: 20, dy: 60)
        let dragRestore = session.beginDragRestore(initial: usable, current: dragged, mouseDown: CGPoint(x: 800, y: 45), usableFrame: usable)!
        XCTAssertEqual(dragRestore.requested!.size, custom.size)
        session.finish(dragRestore, actual: dragRestore.requested!, usableFrame: usable, succeeded: true)

        // 3. Resize to a brand new non-fullscreen size and drag back to top edge.
        let resized = CGRect(x: 240, y: 140, width: 780, height: 520)
        session.observe(frame: resized, usableFrame: usable, visible: true, userDragging: true)
        let reMaxOp = session.beginSnap(frame: resized.offsetBy(dx: 0, dy: -110), preDragFrame: resized, target: maxTarget, usableFrame: usable)!
        session.finish(reMaxOp, actual: usable, usableFrame: usable, succeeded: true)
        XCTAssertEqual(session.restoreFrame, resized)

        // 4. Restoring again must recover the latest resized non-fullscreen size (780x520).
        let finalRestore = session.beginZoom(frame: usable, usableFrame: usable)!
        XCTAssertEqual(finalRestore.requested, resized)
    }

    func testSnapToHalfScreenThenMaximizePreservesOriginalNormalSize() {
        let normal = CGRect(x: 360, y: 190, width: 980, height: 640)
        let leftHalf = CGRect(x: 0, y: 30, width: 960, height: 1011)
        var session = WindowSession()
        session.observe(frame: normal, usableFrame: usable, visible: true)

        // 1. Snap to left half-screen.
        let halfTarget = WindowSnapTarget(zone: .leftHalf, displayID: 1, frame: leftHalf)
        let halfOp = session.beginSnap(frame: normal.offsetBy(dx: -360, dy: 0), preDragFrame: normal, target: halfTarget, usableFrame: usable)!
        session.finish(halfOp, actual: leftHalf, usableFrame: usable, succeeded: true)
        XCTAssertTrue(session.isSnapped)
        XCTAssertEqual(session.restoreFrame, normal)

        // Observing the snapped window must not overwrite lastNormalFrame with half-screen bounds.
        session.observe(frame: leftHalf, usableFrame: usable, visible: true)
        XCTAssertEqual(session.lastNormalFrame, normal)

        // 2. Dragging snapped window out restores original normal size.
        let dragOut = session.beginDragRestore(initial: leftHalf, current: leftHalf.offsetBy(dx: 80, dy: 40),
                                               mouseDown: CGPoint(x: 400, y: 45), usableFrame: usable)!
        XCTAssertEqual(dragOut.requested!.size, normal.size)
        session.finish(dragOut, actual: dragOut.requested!, usableFrame: usable, succeeded: true)
        XCTAssertFalse(session.isSnapped)

        // 3. Re-snap to half-screen, then snap straight to maximize -> restoring still returns original normal size.
        let halfOp2 = session.beginSnap(frame: normal, preDragFrame: normal, target: halfTarget, usableFrame: usable)!
        session.finish(halfOp2, actual: leftHalf, usableFrame: usable, succeeded: true)
        let maxTarget = WindowSnapTarget(zone: .maximize, displayID: 1, frame: usable)
        let maxOp = session.beginSnap(frame: leftHalf, preDragFrame: leftHalf, target: maxTarget, usableFrame: usable)!
        session.finish(maxOp, actual: usable, usableFrame: usable, succeeded: true)
        let restored = session.beginZoom(frame: usable, usableFrame: usable)!
        XCTAssertEqual(restored.requested?.size, normal.size)
    }

    func testSelfMaximizedOverTaskbarWindowNeverPollutesRestoreFrame() {
        let usable = CGRect(x: 0, y: 30, width: 1920, height: 1006)
        let visible = CGRect(x: 0, y: 30, width: 1920, height: 1050)
        let normal = CGRect(x: 274, y: 98, width: 1377, height: 881)

        // Case A: Window had a known normal size, then self-maximized to full visibleFrame over the taskbar.
        var session = WindowSession()
        session.observe(frame: normal, usableFrame: usable, visible: true)
        XCTAssertEqual(session.lastNormalFrame, normal)

        // Observing full visibleFrame (1920x1050) must NEVER overwrite lastNormalFrame.
        session.observe(frame: visible, usableFrame: usable, visible: true)
        XCTAssertEqual(session.lastNormalFrame, normal)

        // Constraining visibleFrame down to usableFrame (1920x1006) must preserve normal as restoreFrame.
        let maxTarget = WindowSnapTarget(zone: .maximize, displayID: 1, frame: usable)
        let clampOp = session.beginSnap(frame: visible, preDragFrame: nil, target: maxTarget, usableFrame: usable)!
        session.finish(clampOp, actual: usable, usableFrame: usable, succeeded: true)
        XCTAssertEqual(session.restoreFrame, normal)

        // Dragging down from maximized restores to original normal size (1377x881), NOT 1920x1006.
        let dragOp = session.beginDragRestore(initial: usable, current: usable.offsetBy(dx: 0, dy: 40),
                                              mouseDown: CGPoint(x: 960, y: 46),
                                              usableFrame: usable, visibleFrame: visible)!
        XCTAssertEqual(dragOp.requested?.size, normal.size)

        // Case B: Window launched directly at full visibleFrame (no prior normal size).
        var fresh = WindowSession()
        fresh.observe(frame: visible, usableFrame: usable, visible: true)
        XCTAssertNil(fresh.lastNormalFrame)
        let freshClamp = fresh.beginSnap(frame: visible, preDragFrame: nil, target: maxTarget, usableFrame: usable)!
        fresh.finish(freshClamp, actual: usable, usableFrame: usable, succeeded: true)
        let freshDrag = fresh.beginDragRestore(initial: usable, current: usable.offsetBy(dx: 0, dy: 40),
                                               mouseDown: CGPoint(x: 960, y: 46),
                                               usableFrame: usable, visibleFrame: visible)!
        XCTAssertNotNil(freshDrag.requested)
        XCTAssertLessThan(freshDrag.requested!.width, usable.width)
        XCTAssertLessThan(freshDrag.requested!.height, usable.height)
    }
}
