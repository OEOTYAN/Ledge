import XCTest
import CoreGraphics
@testable import LedgeCore

final class TitlebarInputTests: XCTestCase {
    func testKnownTitlebarBackgroundRequiresWindowAncestor() {
        XCTAssertTrue(TitlebarHitPolicy.isDraggable([TitlebarElement(role: "AXWindow")]))
        XCTAssertTrue(TitlebarHitPolicy.isDraggable([TitlebarElement(role: "AXStaticText"),
                                                    TitlebarElement(role: "AXGroup"),
                                                    TitlebarElement(role: "AXWindow")]))
        XCTAssertFalse(TitlebarHitPolicy.isDraggable([]))
        XCTAssertFalse(TitlebarHitPolicy.isDraggable([TitlebarElement(role: "AXGroup")]))
    }

    func testTabsToolbarsAndUnknownElementsAreNotDragRegions() {
        for role in ["AXTab", "AXTabGroup", "AXToolbar", "AXButton", "AXCheckBox", "AXRadioButton",
                     "AXLink", "AXTextField", "AXTextArea", "AXComboBox", "AXPopUpButton", "AXUnknown"] {
            XCTAssertFalse(TitlebarHitPolicy.isDraggable([TitlebarElement(role: role),
                                                        TitlebarElement(role: "AXWindow")]), role)
        }
    }

    func testNestedControlsAndIncompleteAncestryFailOpen() {
        let passive = Array(repeating: TitlebarElement(role: "AXGroup"), count: 5)
        XCTAssertTrue(TitlebarHitPolicy.isDraggable(passive + [TitlebarElement(role: "AXWindow")]))
        XCTAssertFalse(TitlebarHitPolicy.isDraggable(passive))
        XCTAssertFalse(TitlebarHitPolicy.isDraggable(passive + [TitlebarElement(role: "AXTab"),
                                                              TitlebarElement(role: "AXWindow")]))
    }

    func testActionableGroupsAndMutableValuesAreNotDragRegions() {
        for element in [TitlebarElement(role: "AXGroup", actions: ["AXPress"]),
                        TitlebarElement(role: "AXStaticText", actions: ["AXConfirm"]),
                        TitlebarElement(role: "AXGroup", hasMutableValue: true)] {
            XCTAssertFalse(TitlebarHitPolicy.isDraggable([element, TitlebarElement(role: "AXWindow")]))
        }
    }

    func testChromeEmptyTabStripSpaceIsDraggableWhileTabsAreNot() {
        let chromeEmptySpace = [
            TitlebarElement(role: "AXGroup", hasChildren: false),
            TitlebarElement(role: "AXTabGroup"),
            TitlebarElement(role: "AXGroup"),
            TitlebarElement(role: "AXGroup", actions: ["AXShowMenu"]),
            TitlebarElement(role: "AXWindow")
        ]
        XCTAssertTrue(TitlebarHitPolicy.isDraggable(chromeEmptySpace))

        let chromeTabContainer = [
            TitlebarElement(role: "AXGroup", hasChildren: true),
            TitlebarElement(role: "AXTabGroup"),
            TitlebarElement(role: "AXWindow")
        ]
        XCTAssertFalse(TitlebarHitPolicy.isDraggable(chromeTabContainer))

        let chromeNestedTab = [
            TitlebarElement(role: "AXGroup", hasChildren: false),
            TitlebarElement(role: "AXGroup", hasChildren: true),
            TitlebarElement(role: "AXTabGroup"),
            TitlebarElement(role: "AXWindow")
        ]
        XCTAssertFalse(TitlebarHitPolicy.isDraggable(chromeNestedTab))
    }

    func testElectronWebTitlebarBackgroundIsDraggableWhileButtonsAreNot() {
        let electronDragRegion = [
            TitlebarElement(role: "AXGroup", actions: ["AXShowMenu", "AXScrollToVisible"]),
            TitlebarElement(role: "AXWebArea", actions: ["AXShowMenu", "AXScrollToVisible"]),
            TitlebarElement(role: "AXScrollArea"),
            TitlebarElement(role: "AXGroup"),
            TitlebarElement(role: "AXWindow")
        ]
        XCTAssertTrue(TitlebarHitPolicy.isDraggable(electronDragRegion))

        let electronScrollAreaDirectHit = [
            TitlebarElement(role: "AXScrollArea"),
            TitlebarElement(role: "AXGroup"),
            TitlebarElement(role: "AXWindow")
        ]
        XCTAssertTrue(TitlebarHitPolicy.isDraggable(electronScrollAreaDirectHit))

        let cefWebAreaDirectHit = [
            TitlebarElement(role: "AXWebArea", actions: ["AXShowMenu"]),
            TitlebarElement(role: "AXScrollArea"),
            TitlebarElement(role: "AXWindow")
        ]
        XCTAssertTrue(TitlebarHitPolicy.isDraggable(cefWebAreaDirectHit))

        let electronButton = [
            TitlebarElement(role: "AXButton", actions: ["AXPress", "AXShowMenu"]),
            TitlebarElement(role: "AXWebArea", actions: ["AXShowMenu"]),
            TitlebarElement(role: "AXScrollArea"),
            TitlebarElement(role: "AXWindow")
        ]
        XCTAssertFalse(TitlebarHitPolicy.isDraggable(electronButton))
    }

    func testSingleClickAndPointerJitterMustBeForwarded() {
        var gesture = TitlebarGesture(mouseDown: CGPoint(x: 400, y: 45))
        XCTAssertTrue(gesture.shouldForwardClick)
        XCTAssertEqual(gesture.move(to: CGPoint(x: 402, y: 47)), .pendingClick)
        XCTAssertTrue(gesture.shouldForwardClick)
        XCTAssertFalse(gesture.started)
    }

    func testDragOwnershipStartsOnceAndCannotBecomeAClickAgain() {
        var gesture = TitlebarGesture(mouseDown: CGPoint(x: 400, y: 45))
        XCTAssertEqual(gesture.move(to: CGPoint(x: 404, y: 45)), .beginDrag)
        XCTAssertFalse(gesture.shouldForwardClick)
        XCTAssertEqual(gesture.move(to: CGPoint(x: 450, y: 120)), .continueDrag)
        XCTAssertEqual(gesture.move(to: CGPoint(x: 400, y: 45)), .continueDrag)
        XCTAssertFalse(gesture.shouldForwardClick)
    }

}
