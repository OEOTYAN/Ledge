import XCTest
import CoreGraphics
@testable import LedgeCore

final class TaskbarCoreTests: XCTestCase {
    private let primary = DisplayGeometry(
        id: 1,
        bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080),
        visibleFrame: CGRect(x: 0, y: 30, width: 1920, height: 1050)
    )

    func testBottomTaskbarReservesDisplayUsableFrame() {
        let config = TaskbarConfiguration(enabled: true, barHeight: 44, autoHide: false)
        let bar = TaskbarGeometry.barFrame(on: primary, configuration: config)
        XCTAssertEqual(bar, CGRect(x: 0, y: 1036, width: 1920, height: 44))
        let overlays = TaskbarGeometry.reservationOverlays(for: [primary], configuration: config)
        XCTAssertEqual(primary.usableFrame(reserving: overlays), CGRect(x: 0, y: 30, width: 1920, height: 1006))
    }

    func testAutoHideOrDisabledTaskbarReservesNothing() {
        let autoHidden = TaskbarConfiguration(enabled: true, barHeight: 44, autoHide: true)
        XCTAssertTrue(TaskbarGeometry.reservationOverlays(for: [primary], configuration: autoHidden).isEmpty)
        let disabled = TaskbarConfiguration(enabled: false, barHeight: 44, autoHide: false)
        XCTAssertTrue(TaskbarGeometry.reservationOverlays(for: [primary], configuration: disabled).isEmpty)
    }

    func testSanitizeStripsZeroWidthCharactersAndFallsBackToAppName() {
        let noisyTitle = "\u{200C}\u{FEFF}\u{2062}\u{200B}\u{2061}Quarterly Report - Browser"
        XCTAssertEqual(
            TaskbarTitle.sanitize(noisyTitle, fallbackAppName: "Browser"),
            "Quarterly Report - Browser"
        )
        XCTAssertEqual(TaskbarTitle.sanitize("   \n\t  ", fallbackAppName: "Music"), "Music")
        XCTAssertEqual(TaskbarTitle.sanitize("", fallbackAppName: ""), "Window")
    }

    func testPlannerKeepsPinnedAppsInPlaceAndGroupsMultipleWindows() {
        let config = TaskbarConfiguration(
            showWindowsFromAllScreens: false,
            pinnedApps: [
                PinnedApp(bundleID: "com.apple.finder", action: .newWindow),
                PinnedApp(bundleID: "com.example.browser", action: .newWindow),
                PinnedApp(bundleID: "com.example.chat", action: .launchOrActivate)
            ],
            blacklistedBundleIDs: ["com.example.helper"]
        )
        let windows = [
            TaskbarWindowInput(id: 10, pid: 1, bundleID: "com.example.browser", appName: "Browser", title: "Tab 1", displayID: 1, active: true),
            TaskbarWindowInput(id: 12, pid: 1, bundleID: "com.example.browser", appName: "Browser", title: "Tab 2", displayID: 1, active: false),
            TaskbarWindowInput(id: 20, pid: 2, bundleID: "com.example.chat", appName: "Chat", title: "Chat", displayID: 1, onScreen: false, minimized: true),
            TaskbarWindowInput(id: 15, pid: 3, bundleID: "com.example.helper", appName: "Helper", title: "Helper", displayID: 1),
            TaskbarWindowInput(id: 25, pid: 5, bundleID: "com.example.music", appName: "Music", title: "", displayID: 1),
            TaskbarWindowInput(id: 30, pid: 4, bundleID: "com.apple.Terminal", appName: "Terminal", title: "zsh", displayID: 2)
        ]
        let plan = TaskbarPlanner.plan(
            displayID: 1,
            windows: windows,
            badges: ["com.example.chat": "5"],
            configuration: config
        )

        XCTAssertEqual(plan.groups.map(\.bundleID), [
            "com.apple.finder",
            "com.example.browser",
            "com.example.chat",
            "com.example.music"
        ])
        XCTAssertEqual(plan.groups[0].indicatorState, .none)
        XCTAssertEqual(plan.groups[1].indicatorState, .active)
        XCTAssertTrue(plan.groups[1].hasMultipleWindows)
        XCTAssertEqual(plan.groups[1].windows.map(\.windowID), [10, 12])
        XCTAssertEqual(plan.groups[2].indicatorState, .minimized)
        XCTAssertEqual(plan.groups[2].badge, "5")
        XCTAssertEqual(plan.groups[3].indicatorState, .running)
        XCTAssertEqual(plan.groups[3].windows.first?.title, "Music")
    }

    func testClickDecisionHandlesLaunchToggleAndMultiWindowFlyout() {
        let unlaunched = TaskbarAppGroup(
            id: "com.apple.finder", bundleID: "com.apple.finder", appName: "Finder",
            pinned: true, launchAction: .newWindow, windows: [], badge: nil
        )
        XCTAssertEqual(TaskbarPlanner.decideAppClick(group: unlaunched), .launch(bundleID: "com.apple.finder", action: .newWindow))

        let activeSingle = TaskbarAppGroup(
            id: "com.example.editor", bundleID: "com.example.editor", appName: "Editor",
            pinned: true, launchAction: .launchOrActivate,
            windows: [TaskbarWindowSummary(windowID: 4, cgWindowID: 236, pid: 100, bundleID: "com.example.editor",
                                           appName: "Editor", title: "Notes", minimized: false, appHidden: false,
                                           active: true, restore: true, canMinimize: true, canResize: true, canClose: true)],
            badge: nil
        )
        XCTAssertEqual(TaskbarPlanner.decideAppClick(group: activeSingle), .minimize(windowID: 4))
        XCTAssertEqual(TaskbarPlanner.decideAppClick(group: activeSingle, shiftPressed: true), .launch(bundleID: "com.example.editor", action: .newWindow))

        let minimizedSingle = TaskbarAppGroup(
            id: "com.example.chat", bundleID: "com.example.chat", appName: "Chat",
            pinned: true, launchAction: .launchOrActivate,
            windows: [TaskbarWindowSummary(windowID: 7, cgWindowID: 88, pid: 200, bundleID: "com.example.chat",
                                           appName: "Chat", title: "Chat", minimized: true, appHidden: false,
                                           active: false, restore: false, canMinimize: true, canResize: true, canClose: true)],
            badge: "5"
        )
        XCTAssertEqual(TaskbarPlanner.decideAppClick(group: minimizedSingle), .activate(windowID: 7))

        let multiWindow = TaskbarAppGroup(
            id: "com.example.browser", bundleID: "com.example.browser", appName: "Browser",
            pinned: true, launchAction: .newWindow,
            windows: [
                TaskbarWindowSummary(windowID: 10, cgWindowID: 370, pid: 300, bundleID: "com.example.browser",
                                     appName: "Browser", title: "A", minimized: false, appHidden: false,
                                     active: true, restore: true, canMinimize: true, canResize: true, canClose: true),
                TaskbarWindowSummary(windowID: 11, cgWindowID: 371, pid: 300, bundleID: "com.example.browser",
                                     appName: "Browser", title: "B", minimized: false, appHidden: false,
                                     active: false, restore: false, canMinimize: true, canResize: true, canClose: true)
            ],
            badge: nil
        )
        XCTAssertEqual(TaskbarPlanner.decideAppClick(group: multiWindow), .toggleFlyout(groupID: "com.example.browser"))
    }

    func testTileLayoutScalesSmoothlyAndScrollsOnOverflow() {
        let normal = TaskbarGeometry.tileLayout(count: 10, availableWidth: 1200, barHeight: 44)
        XCTAssertEqual(normal, TaskbarTileLayout(tileWidth: 42, tileHeight: 38, iconSize: 32, spacing: 3, scrollable: false))

        let tight = TaskbarGeometry.tileLayout(count: 24, availableWidth: 960, barHeight: 44)
        XCTAssertFalse(tight.scrollable)
        XCTAssertGreaterThanOrEqual(tight.tileWidth, 32)

        let overflow = TaskbarGeometry.tileLayout(count: 50, availableWidth: 960, barHeight: 44)
        XCTAssertTrue(overflow.scrollable)
        XCTAssertEqual(overflow.tileWidth, 32)
    }

    func testEdgeSnapTargetsRespectTaskbarUsableFrame() {
        let usable = CGRect(x: 0, y: 30, width: 1920, height: 1006)
        let top = WindowGeometry.snapTarget(at: CGPoint(x: 960, y: 2), among: [primary]) { _ in usable }
        XCTAssertEqual(top, WindowSnapTarget(zone: .maximize, displayID: 1, frame: usable))

        let left = WindowGeometry.snapTarget(at: CGPoint(x: 2, y: 540), among: [primary]) { _ in usable }
        XCTAssertEqual(left, WindowSnapTarget(zone: .leftHalf, displayID: 1, frame: CGRect(x: 0, y: 30, width: 960, height: 1006)))

        let right = WindowGeometry.snapTarget(at: CGPoint(x: 1918, y: 540), among: [primary]) { _ in usable }
        XCTAssertEqual(right, WindowSnapTarget(zone: .rightHalf, displayID: 1, frame: CGRect(x: 960, y: 30, width: 960, height: 1006)))

        let topRight = WindowGeometry.snapTarget(at: CGPoint(x: 1918, y: 40), among: [primary]) { _ in usable }
        XCTAssertEqual(topRight, WindowSnapTarget(zone: .topRight, displayID: 1, frame: CGRect(x: 960, y: 30, width: 960, height: 503)))

        let middle = WindowGeometry.snapTarget(at: CGPoint(x: 800, y: 400), among: [primary]) { _ in usable }
        XCTAssertNil(middle)
    }

    func testTaskbarPinsStartPinsAndNewTogglesPersistCleanly() throws {
        var config = TaskbarConfiguration(
            showWindowControls: false,
            showClock: true,
            showClockSeconds: false,
            pinnedApps: [PinnedApp(bundleID: "com.apple.finder")],
            startPinnedApps: ["com.apple.Notes", "com.apple.calculator"]
        )
        config.pinnedApps.removeAll()
        XCTAssertEqual(config.startPinnedApps, ["com.apple.Notes", "com.apple.calculator"])

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(TaskbarConfiguration.self, from: data)
        XCTAssertFalse(decoded.showWindowControls)
        XCTAssertTrue(decoded.showClock)
        XCTAssertFalse(decoded.showClockSeconds)
        XCTAssertEqual(decoded.startPinnedApps, ["com.apple.Notes", "com.apple.calculator"])
    }

    func testDragRestoreWorksForNativeVisibleFrameAndSlightHeightDelta() {
        let usable = CGRect(x: 0, y: 30, width: 1920, height: 1006)
        let visible = CGRect(x: 0, y: 30, width: 1920, height: 1050)

        var browserSession = WindowSession()
        let browserInitial = CGRect(x: 0, y: 30, width: 1920, height: 1012)
        let browserMoved = browserInitial.offsetBy(dx: 24, dy: 40)
        let browserRestore = browserSession.beginDragRestore(
            initial: browserInitial,
            current: browserMoved,
            mouseDown: CGPoint(x: 1200, y: 45),
            usableFrame: usable,
            visibleFrame: visible
        )
        XCTAssertNotNil(browserRestore)
        XCTAssertLessThan(browserRestore!.requested!.width, 1920)

        var nativeSession = WindowSession()
        let nativeMoved = visible.offsetBy(dx: 30, dy: 50)
        let nativeRestore = nativeSession.beginDragRestore(
            initial: visible,
            current: nativeMoved,
            mouseDown: CGPoint(x: 900, y: 45),
            usableFrame: usable,
            visibleFrame: visible
        )
        XCTAssertNotNil(nativeRestore)
        XCTAssertLessThan(nativeRestore!.requested!.height, usable.height)
    }

    func testDockSnapshotRecommendationAndOnboardingConfigPersistence() throws {
        let bottomVisible = DockSnapshot(orientation: DockOrientation(defaultsValue: nil), autohide: false)
        XCTAssertEqual(bottomVisible.orientation, .bottom)
        XCTAssertFalse(bottomVisible.isRecommendedForLedge)

        let bottomHidden = DockSnapshot(orientation: DockOrientation(defaultsValue: "bottom"), autohide: true)
        XCTAssertFalse(bottomHidden.isRecommendedForLedge)

        let leftHidden = DockSnapshot(orientation: DockOrientation(defaultsValue: "left"), autohide: true)
        XCTAssertTrue(leftHidden.isRecommendedForLedge)

        let rightVisible = DockSnapshot(orientation: DockOrientation(defaultsValue: "right"), autohide: false)
        XCTAssertFalse(rightVisible.isRecommendedForLedge)

        let rightHidden = DockSnapshot(orientation: DockOrientation(defaultsValue: "right"), autohide: true)
        XCTAssertTrue(rightHidden.isRecommendedForLedge)

        // Fresh config encodes hasCompletedOnboarding = false and round-trips cleanly
        let fresh = TaskbarConfiguration(hasCompletedOnboarding: false)
        let freshData = try JSONEncoder().encode(fresh)
        let freshDecoded = try JSONDecoder().decode(TaskbarConfiguration.self, from: freshData)
        XCTAssertFalse(freshDecoded.hasCompletedOnboarding)

        // Legacy config JSON missing hasCompletedOnboarding defaults to true (upgrade path)
        let legacyJSON = Data("{\"enabled\":true}".utf8)
        let legacyDecoded = try JSONDecoder().decode(TaskbarConfiguration.self, from: legacyJSON)
        XCTAssertTrue(legacyDecoded.hasCompletedOnboarding)
    }
}
