import Foundation
import CoreGraphics

public enum PinnedAppAction: String, Codable, Equatable, Hashable {
    case launchOrActivate
    case newWindow
}

public enum TaskbarMiddleClickAction: String, Codable, CaseIterable, Equatable {
    case closeWindow
    case newWindow
}

public enum AppLanguage: String, Codable, CaseIterable, Equatable {
    case system
    case english
    case chineseSimplified
}

public enum DockOrientation: String, Codable, CaseIterable, Equatable {
    case bottom
    case left
    case right

    public init(defaultsValue: String?) {
        switch defaultsValue?.lowercased() {
        case "left": self = .left
        case "right": self = .right
        default: self = .bottom
        }
    }

    public var localizedLabel: String {
        switch self {
        case .bottom: return "底部"
        case .left: return "左侧"
        case .right: return "右侧"
        }
    }
}

public struct DockSnapshot: Codable, Equatable {
    public let orientation: DockOrientation
    public let autohide: Bool

    public init(orientation: DockOrientation, autohide: Bool) {
        self.orientation = orientation
        self.autohide = autohide
    }

    public var isRecommendedForLedge: Bool {
        (orientation == .left || orientation == .right) && autohide
    }

    public var statusSummary: String {
        let hideText = autohide ? "已自动隐藏" : "常驻显示"
        return "当前位于\(orientation.localizedLabel) · \(hideText)"
    }
}

public struct PinnedApp: Codable, Equatable, Hashable {
    public var bundleID: String
    public var action: PinnedAppAction

    public init(bundleID: String, action: PinnedAppAction = .launchOrActivate) {
        self.bundleID = bundleID
        self.action = action
    }
}

public struct TaskbarConfiguration: Codable, Equatable {
    public static let minBarHeight: CGFloat = 36
    public static let maxBarHeight: CGFloat = 56
    public static let defaultBarHeight: CGFloat = 44
    public static let appBundleID = "io.github.oeotyan.Ledge"

    public static let defaultPinnedApps: [PinnedApp] = [
        PinnedApp(bundleID: "com.apple.finder", action: .newWindow),
        PinnedApp(bundleID: "com.apple.Safari", action: .launchOrActivate),
        PinnedApp(bundleID: "com.apple.Terminal", action: .newWindow),
        PinnedApp(bundleID: "com.apple.systempreferences", action: .launchOrActivate)
    ]

    public static let defaultStartPinnedBundleIDs: [String] = [
        "com.apple.finder",
        "com.apple.Safari",
        "com.apple.Terminal",
        "com.apple.systempreferences",
        "com.apple.AppStore",
        "com.apple.Notes",
        "com.apple.calculator",
        "com.apple.ActivityMonitor",
        "com.apple.Preview",
        "com.apple.TextEdit"
    ]

    public static let defaultBlacklist: [String] = []

    public var enabled: Bool
    public var showWindowControls: Bool
    public var barHeight: CGFloat
    public var autoHide: Bool
    public var showStartButton: Bool
    public var showAppBadges: Bool
    public var showClock: Bool
    public var showClockSeconds: Bool
    public var showDesktopCorner: Bool
    public var showHiddenWindows: Bool
    public var showWindowsFromAllScreens: Bool
    public var constrainVisibleFrameWindows: Bool
    public var middleClickAction: TaskbarMiddleClickAction
    public var pinnedApps: [PinnedApp]
    public var startPinnedApps: [String]
    public var recentStartApps: [String]
    public var blacklistedBundleIDs: [String]
    public var lockScreen: LockScreenConfiguration
    public var hasCompletedOnboarding: Bool
    public var language: AppLanguage

    public var clampedBarHeight: CGFloat {
        min(max(round(barHeight), Self.minBarHeight), Self.maxBarHeight)
    }

    public init(
        enabled: Bool = true,
        showWindowControls: Bool = true,
        barHeight: CGFloat = defaultBarHeight,
        autoHide: Bool = false,
        showStartButton: Bool = true,
        showAppBadges: Bool = true,
        showClock: Bool = false,
        showClockSeconds: Bool = true,
        showDesktopCorner: Bool = true,
        showHiddenWindows: Bool = true,
        showWindowsFromAllScreens: Bool = false,
        constrainVisibleFrameWindows: Bool = true,
        middleClickAction: TaskbarMiddleClickAction = .closeWindow,
        pinnedApps: [PinnedApp] = defaultPinnedApps,
        startPinnedApps: [String] = defaultStartPinnedBundleIDs,
        recentStartApps: [String] = [],
        blacklistedBundleIDs: [String] = defaultBlacklist,
        lockScreen: LockScreenConfiguration = LockScreenConfiguration(),
        hasCompletedOnboarding: Bool = false,
        language: AppLanguage = .system
    ) {
        self.enabled = enabled
        self.showWindowControls = showWindowControls
        self.barHeight = barHeight
        self.autoHide = autoHide
        self.showStartButton = showStartButton
        self.showAppBadges = showAppBadges
        self.showClock = showClock
        self.showClockSeconds = showClockSeconds
        self.showDesktopCorner = showDesktopCorner
        self.showHiddenWindows = showHiddenWindows
        self.showWindowsFromAllScreens = showWindowsFromAllScreens
        self.constrainVisibleFrameWindows = constrainVisibleFrameWindows
        self.middleClickAction = middleClickAction
        self.pinnedApps = pinnedApps
        self.startPinnedApps = startPinnedApps
        self.recentStartApps = recentStartApps
        self.blacklistedBundleIDs = blacklistedBundleIDs
        self.lockScreen = lockScreen
        self.hasCompletedOnboarding = hasCompletedOnboarding
        self.language = language
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, showWindowControls, barHeight, autoHide
        case showStartButton, showAppBadges, showClock, showClockSeconds, showDesktopCorner
        case showHiddenWindows, showWindowsFromAllScreens, constrainVisibleFrameWindows, middleClickAction
        case pinnedApps, startPinnedApps, recentStartApps, blacklistedBundleIDs, lockScreen, hasCompletedOnboarding, language
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        showWindowControls = try container.decodeIfPresent(Bool.self, forKey: .showWindowControls) ?? true
        barHeight = try container.decodeIfPresent(CGFloat.self, forKey: .barHeight) ?? Self.defaultBarHeight
        autoHide = try container.decodeIfPresent(Bool.self, forKey: .autoHide) ?? false
        showStartButton = try container.decodeIfPresent(Bool.self, forKey: .showStartButton) ?? true
        showAppBadges = try container.decodeIfPresent(Bool.self, forKey: .showAppBadges) ?? true
        showClock = try container.decodeIfPresent(Bool.self, forKey: .showClock) ?? false
        showClockSeconds = try container.decodeIfPresent(Bool.self, forKey: .showClockSeconds) ?? true
        showDesktopCorner = try container.decodeIfPresent(Bool.self, forKey: .showDesktopCorner) ?? true
        showHiddenWindows = try container.decodeIfPresent(Bool.self, forKey: .showHiddenWindows) ?? true
        showWindowsFromAllScreens = try container.decodeIfPresent(Bool.self, forKey: .showWindowsFromAllScreens) ?? false
        constrainVisibleFrameWindows = try container.decodeIfPresent(Bool.self, forKey: .constrainVisibleFrameWindows) ?? true
        middleClickAction = try container.decodeIfPresent(TaskbarMiddleClickAction.self, forKey: .middleClickAction) ?? .closeWindow
        pinnedApps = try container.decodeIfPresent([PinnedApp].self, forKey: .pinnedApps) ?? Self.defaultPinnedApps
        startPinnedApps = try container.decodeIfPresent([String].self, forKey: .startPinnedApps) ?? Self.defaultStartPinnedBundleIDs
        recentStartApps = try container.decodeIfPresent([String].self, forKey: .recentStartApps) ?? []
        blacklistedBundleIDs = try container.decodeIfPresent([String].self, forKey: .blacklistedBundleIDs) ?? Self.defaultBlacklist
        lockScreen = try container.decodeIfPresent(LockScreenConfiguration.self, forKey: .lockScreen) ?? LockScreenConfiguration()
        // Existing saved configs without this key come from prior versions, so treat them as already onboarded;
        // brand-new installs set hasCompletedOnboarding = false explicitly in buildInitialConfiguration().
        hasCompletedOnboarding = try container.decodeIfPresent(Bool.self, forKey: .hasCompletedOnboarding) ?? true
        language = try container.decodeIfPresent(AppLanguage.self, forKey: .language) ?? .system
    }
}

public enum TaskbarTitle {
    private static let invisibleScalars: Set<UInt32> = [
        0x200B, 0x200C, 0x200E, 0x200F,
        0x202A, 0x202B, 0x202C, 0x202D, 0x202E,
        0x2060, 0x2061, 0x2062, 0x2063, 0x2064,
        0x2066, 0x2067, 0x2068, 0x2069,
        0xFEFF
    ]

    public static func sanitize(_ rawTitle: String, fallbackAppName: String) -> String {
        let cleaned = clean(rawTitle)
        if !cleaned.isEmpty { return cleaned }
        let fallback = clean(fallbackAppName)
        return fallback.isEmpty ? "Window" : fallback
    }

    private static func clean(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(text.unicodeScalars.count)
        var previousWasSpace = false
        for scalar in text.unicodeScalars {
            if invisibleScalars.contains(scalar.value) { continue }
            if CharacterSet.newlines.contains(scalar) || scalar == "\t" || scalar == " " {
                if !previousWasSpace {
                    scalars.append(" ")
                    previousWasSpace = true
                }
                continue
            }
            scalars.append(scalar)
            previousWasSpace = false
        }
        var result = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
        while result.unicodeScalars.first?.value == 0x200D { result.unicodeScalars.removeFirst() }
        while result.unicodeScalars.last?.value == 0x200D { result.unicodeScalars.removeLast() }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public struct TaskbarTileLayout: Equatable {
    public let tileWidth: CGFloat
    public let tileHeight: CGFloat
    public let iconSize: CGFloat
    public let spacing: CGFloat
    public let scrollable: Bool

    public init(tileWidth: CGFloat, tileHeight: CGFloat, iconSize: CGFloat, spacing: CGFloat, scrollable: Bool) {
        self.tileWidth = tileWidth
        self.tileHeight = tileHeight
        self.iconSize = iconSize
        self.spacing = spacing
        self.scrollable = scrollable
    }
}

public enum TaskbarGeometry {
    public static func barFrame(on display: DisplayGeometry, configuration: TaskbarConfiguration) -> CGRect {
        let height = configuration.clampedBarHeight
        return CGRect(
            x: display.bounds.minX,
            y: display.bounds.maxY - height,
            width: display.bounds.width,
            height: height
        )
    }

    public static func reservationOverlays(
        for displays: [DisplayGeometry],
        configuration: TaskbarConfiguration
    ) -> [CGRect] {
        guard configuration.enabled, !configuration.autoHide else { return [] }
        return displays.map { barFrame(on: $0, configuration: configuration) }
    }

    public static func tileLayout(
        count: Int,
        availableWidth: CGFloat,
        barHeight: CGFloat
    ) -> TaskbarTileLayout {
        let tileHeight = min(max(round(barHeight - 6), 30), 48)
        let preferredWidth = tileHeight + 4
        let minWidth: CGFloat = 32
        let spacing: CGFloat = 3
        let iconForWidth: (CGFloat) -> CGFloat = { width in
            min(max(round(min(width - 6, tileHeight * 0.84)), 22), 38)
        }
        guard count > 0 else {
            return TaskbarTileLayout(
                tileWidth: preferredWidth,
                tileHeight: tileHeight,
                iconSize: iconForWidth(preferredWidth),
                spacing: spacing,
                scrollable: false
            )
        }
        let totalSpacing = CGFloat(max(0, count - 1)) * spacing
        let ideal = (availableWidth - totalSpacing) / CGFloat(count)
        if ideal >= preferredWidth {
            return TaskbarTileLayout(
                tileWidth: preferredWidth,
                tileHeight: tileHeight,
                iconSize: iconForWidth(preferredWidth),
                spacing: spacing,
                scrollable: false
            )
        }
        if ideal >= minWidth {
            let fitted = floor(ideal)
            return TaskbarTileLayout(
                tileWidth: fitted,
                tileHeight: tileHeight,
                iconSize: iconForWidth(fitted),
                spacing: spacing,
                scrollable: false
            )
        }
        return TaskbarTileLayout(
            tileWidth: minWidth,
            tileHeight: tileHeight,
            iconSize: iconForWidth(minWidth),
            spacing: 2,
            scrollable: true
        )
    }
}

public struct TaskbarWindowInput: Equatable {
    public let id: UInt64
    public let cgWindowID: UInt32?
    public let pid: Int32
    public let bundleID: String
    public let appName: String
    public let title: String
    public let displayID: UInt32
    public let subrole: String
    public let regularApp: Bool
    public let onScreen: Bool
    public let minimized: Bool
    public let appHidden: Bool
    public let fullScreen: Bool
    public let active: Bool
    public let restore: Bool
    public let canMinimize: Bool
    public let canResize: Bool
    public let canClose: Bool

    public init(
        id: UInt64,
        cgWindowID: UInt32? = nil,
        pid: Int32,
        bundleID: String,
        appName: String,
        title: String,
        displayID: UInt32,
        subrole: String = "AXStandardWindow",
        regularApp: Bool = true,
        onScreen: Bool = true,
        minimized: Bool = false,
        appHidden: Bool = false,
        fullScreen: Bool = false,
        active: Bool = false,
        restore: Bool = false,
        canMinimize: Bool = true,
        canResize: Bool = true,
        canClose: Bool = true
    ) {
        self.id = id
        self.cgWindowID = cgWindowID
        self.pid = pid
        self.bundleID = bundleID
        self.appName = appName
        self.title = title
        self.displayID = displayID
        self.subrole = subrole
        self.regularApp = regularApp
        self.onScreen = onScreen
        self.minimized = minimized
        self.appHidden = appHidden
        self.fullScreen = fullScreen
        self.active = active
        self.restore = restore
        self.canMinimize = canMinimize
        self.canResize = canResize
        self.canClose = canClose
    }
}

public struct TaskbarWindowSummary: Equatable {
    public let windowID: UInt64
    public let cgWindowID: UInt32?
    public let pid: Int32
    public let bundleID: String
    public let appName: String
    public let title: String
    public let minimized: Bool
    public let appHidden: Bool
    public let active: Bool
    public let restore: Bool
    public let canMinimize: Bool
    public let canResize: Bool
    public let canClose: Bool

    public init(
        windowID: UInt64,
        cgWindowID: UInt32?,
        pid: Int32,
        bundleID: String,
        appName: String,
        title: String,
        minimized: Bool,
        appHidden: Bool,
        active: Bool,
        restore: Bool,
        canMinimize: Bool,
        canResize: Bool,
        canClose: Bool
    ) {
        self.windowID = windowID
        self.cgWindowID = cgWindowID
        self.pid = pid
        self.bundleID = bundleID
        self.appName = appName
        self.title = title
        self.minimized = minimized
        self.appHidden = appHidden
        self.active = active
        self.restore = restore
        self.canMinimize = canMinimize
        self.canResize = canResize
        self.canClose = canClose
    }
}

public enum TaskbarIndicatorState: Equatable {
    case none
    case active
    case running
    case minimized
}

public struct TaskbarAppGroup: Equatable {
    public let id: String
    public let bundleID: String
    public let appName: String
    public let pinned: Bool
    public let launchAction: PinnedAppAction
    public let windows: [TaskbarWindowSummary]
    public let badge: String?

    public var isRunning: Bool { !windows.isEmpty }
    public var isActive: Bool { windows.contains(where: \.active) }
    public var hasMultipleWindows: Bool { windows.count > 1 }
    public var allMinimizedOrHidden: Bool {
        isRunning && windows.allSatisfy { $0.minimized || $0.appHidden }
    }

    public var indicatorState: TaskbarIndicatorState {
        guard isRunning else { return .none }
        if isActive { return .active }
        if allMinimizedOrHidden { return .minimized }
        return .running
    }

    public init(
        id: String,
        bundleID: String,
        appName: String,
        pinned: Bool,
        launchAction: PinnedAppAction,
        windows: [TaskbarWindowSummary],
        badge: String?
    ) {
        self.id = id
        self.bundleID = bundleID
        self.appName = appName
        self.pinned = pinned
        self.launchAction = launchAction
        self.windows = windows
        self.badge = badge
    }
}

public struct TaskbarDisplayPlan: Equatable {
    public let displayID: UInt32
    public let groups: [TaskbarAppGroup]

    public init(displayID: UInt32, groups: [TaskbarAppGroup]) {
        self.displayID = displayID
        self.groups = groups
    }
}

public enum TaskbarAppClickDecision: Equatable {
    case launch(bundleID: String, action: PinnedAppAction)
    case activate(windowID: UInt64)
    case minimize(windowID: UInt64)
    case toggleFlyout(groupID: String)
}

public enum TaskbarPlanner {
    public static func decideAppClick(group: TaskbarAppGroup, shiftPressed: Bool = false) -> TaskbarAppClickDecision {
        if shiftPressed, !group.bundleID.isEmpty {
            return .launch(bundleID: group.bundleID, action: .newWindow)
        }
        guard !group.windows.isEmpty else {
            return .launch(bundleID: group.bundleID, action: group.launchAction)
        }
        if group.windows.count == 1 {
            let only = group.windows[0]
            if only.active && !only.minimized && !only.appHidden {
                return .minimize(windowID: only.windowID)
            }
            return .activate(windowID: only.windowID)
        }
        return .toggleFlyout(groupID: group.id)
    }

    public static func isEligibleTaskWindow(
        _ window: TaskbarWindowInput,
        configuration: TaskbarConfiguration,
        selfBundleID: String = TaskbarConfiguration.appBundleID
    ) -> Bool {
        let loweredBundle = window.bundleID.lowercased()
        if loweredBundle == selfBundleID.lowercased() || loweredBundle == TaskbarConfiguration.appBundleID.lowercased() {
            return false
        }
        if configuration.blacklistedBundleIDs.contains(where: { $0.lowercased() == loweredBundle }) {
            return false
        }
        if window.subrole == "AXFloatingWindow" { return false }
        if !window.regularApp {
            guard window.onScreen, window.subrole == "AXStandardWindow" else { return false }
        }
        if window.appHidden && !configuration.showHiddenWindows { return false }
        return window.onScreen || window.minimized || window.appHidden
    }

    public static func badge(
        forBundleID bundleID: String,
        appName: String? = nil,
        badges: [String: String],
        enabled: Bool
    ) -> String? {
        guard enabled else { return nil }
        if !bundleID.isEmpty, let value = badges[bundleID], !value.isEmpty { return value }
        if let appName, !appName.isEmpty, let value = badges["name:\(appName)"], !value.isEmpty {
            return value
        }
        return nil
    }

    public static func plan(
        displayID: UInt32,
        windows: [TaskbarWindowInput],
        badges: [String: String],
        configuration: TaskbarConfiguration
    ) -> TaskbarDisplayPlan {
        let eligible = windows
            .filter { isEligibleTaskWindow($0, configuration: configuration) }
            .sorted { $0.id < $1.id }

        let displayWindows = configuration.showWindowsFromAllScreens
            ? eligible
            : eligible.filter { $0.displayID == displayID }

        var windowsByGroupKey: [String: [TaskbarWindowInput]] = [:]
        var unpinnedOrder: [String] = []
        for window in displayWindows {
            let key = groupKey(for: window)
            if windowsByGroupKey[key] == nil {
                unpinnedOrder.append(key)
            }
            windowsByGroupKey[key, default: []].append(window)
        }

        var groups: [TaskbarAppGroup] = []
        var consumedKeys = Set<String>()

        // 1. Pinned apps stay in their fixed Windows 11 positions even while running.
        for pinned in configuration.pinnedApps {
            let key = pinned.bundleID.lowercased()
            guard !key.isEmpty, consumedKeys.insert(key).inserted else { continue }
            let matching = windowsByGroupKey[key] ?? []
            let summaries = matching.map(makeSummary)
            let resolvedName = matching.first?.appName ?? ""
            groups.append(TaskbarAppGroup(
                id: key,
                bundleID: pinned.bundleID,
                appName: resolvedName,
                pinned: true,
                launchAction: pinned.action,
                windows: summaries,
                badge: badge(forBundleID: pinned.bundleID, appName: resolvedName,
                             badges: badges, enabled: configuration.showAppBadges)
            ))
        }

        // 2. Unpinned running apps follow in stable first-opened order.
        for key in unpinnedOrder where !consumedKeys.contains(key) {
            consumedKeys.insert(key)
            guard let matching = windowsByGroupKey[key], let first = matching.first else { continue }
            let summaries = matching.map(makeSummary)
            groups.append(TaskbarAppGroup(
                id: key,
                bundleID: first.bundleID,
                appName: first.appName,
                pinned: false,
                launchAction: .launchOrActivate,
                windows: summaries,
                badge: badge(forBundleID: first.bundleID, appName: first.appName,
                             badges: badges, enabled: configuration.showAppBadges)
            ))
        }

        return TaskbarDisplayPlan(displayID: displayID, groups: groups)
    }

    private static func groupKey(for window: TaskbarWindowInput) -> String {
        let trimmed = window.bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? "pid:\(window.pid)" : trimmed
    }

    private static func makeSummary(_ window: TaskbarWindowInput) -> TaskbarWindowSummary {
        TaskbarWindowSummary(
            windowID: window.id,
            cgWindowID: window.cgWindowID,
            pid: window.pid,
            bundleID: window.bundleID,
            appName: window.appName,
            title: TaskbarTitle.sanitize(window.title, fallbackAppName: window.appName),
            minimized: window.minimized,
            appHidden: window.appHidden,
            active: window.active && !window.minimized && !window.appHidden,
            restore: window.restore,
            canMinimize: window.canMinimize,
            canResize: window.canResize,
            canClose: window.canClose
        )
    }
}
