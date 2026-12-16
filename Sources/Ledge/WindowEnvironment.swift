import AppKit
import ApplicationServices
import CoreGraphics
import LedgeCore

struct ApplicationInfo {
    let pid: pid_t
    let bundleID: String
    let name: String
    let hidden: Bool
    let regular: Bool
    let launchTime: TimeInterval
}

struct WindowStackEntry: Equatable {
    let id: CGWindowID
    let pid: pid_t
    let owner: String
    let layer: Int
    var frame: CGRect
}

struct WindowEnvironment {
    let displays: [DisplayGeometry]
    let applications: [ApplicationInfo]
    let assistiveTechnologyEnabled: Bool
    let frontmostPID: pid_t?

    static func capture() -> WindowEnvironment {
        let displays = NSScreen.screens.compactMap { screen -> DisplayGeometry? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let bounds = CGDisplayBounds(number.uint32Value)
            let visible = screen.visibleFrame
            let frame = CGRect(x: bounds.minX + visible.minX - screen.frame.minX,
                               y: bounds.minY + screen.frame.maxY - visible.maxY,
                               width: visible.width, height: visible.height)
            return DisplayGeometry(id: number.uint32Value, bounds: bounds, visibleFrame: frame)
        }
        return WindowEnvironment(displays: displays, applications: [],
                                 assistiveTechnologyEnabled: NSWorkspace.shared.isVoiceOverEnabled || NSWorkspace.shared.isSwitchControlEnabled,
                                 frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier)
    }

    static func applications() -> [ApplicationInfo] {
        var seen = Set<pid_t>()
        let selfPID = getpid()
        return NSWorkspace.shared.runningApplications.compactMap { app in
            let pid = app.processIdentifier
            guard pid > 0, pid != selfPID, !app.isTerminated, seen.insert(pid).inserted else { return nil }
            return ApplicationInfo(pid: pid, bundleID: app.bundleIdentifier ?? "",
                                   name: app.localizedName ?? "Window", hidden: app.isHidden,
                                   regular: app.activationPolicy == .regular,
                                   launchTime: app.launchDate?.timeIntervalSince1970 ?? 0)
        }
    }

    static func windowStack() -> [WindowStackEntry] {
        let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return entries(raw)
    }

    static func frame(of windowID: CGWindowID) -> CGRect? {
        let raw = CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [[String: Any]] ?? []
        return entries(raw).first?.frame
    }

    private static var cachedURLBundleIDs: [String: String] = [:]

    static func dockBadges() -> [String: String] {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
            return [:]
        }
        let axDock = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(axDock, 0.08)
        var result: [String: String] = [:]

        func walk(_ element: AXUIElement, depth: Int) {
            guard depth <= 3 else { return }
            if let attrs = AXAccess.values(element, [kAXRoleAttribute, "AXStatusLabel", kAXTitleAttribute, kAXURLAttribute]) {
                let role = attrs[0] as? String ?? ""
                if role == "AXDockItem",
                   let status = attrs[1] as? String,
                   !status.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let trimmed = status.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let url = attrs[3] as? URL {
                        let path = url.path
                        let bundleID: String
                        if let cached = cachedURLBundleIDs[path] {
                            bundleID = cached
                        } else {
                            bundleID = Bundle(url: url)?.bundleIdentifier ?? ""
                            cachedURLBundleIDs[path] = bundleID
                        }
                        if !bundleID.isEmpty { result[bundleID] = trimmed }
                    }
                    if let title = attrs[2] as? String, !title.isEmpty {
                        result["name:\(title)"] = trimmed
                    }
                    return
                }
            }
            guard let children = AXAccess.value(element, kAXChildrenAttribute) as? [AXUIElement] else { return }
            for child in children { walk(child, depth: depth + 1) }
        }

        walk(axDock, depth: 0)
        return result
    }

    private static func entries(_ raw: [[String: Any]]) -> [WindowStackEntry] {
        raw.compactMap { item in
            guard let id = (item[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let pid = (item[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  pid != getpid(),
                  let layer = (item[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  layer >= 0,
                  ((item[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) > 0,
                  let rawBounds = item[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: rawBounds),
                  frame.width >= 8, frame.height >= 8 else { return nil }
            let owner = item[kCGWindowOwnerName as String] as? String ?? ""
            return WindowStackEntry(id: id, pid: pid,
                                    owner: owner,
                                    layer: layer, frame: frame)
        }
    }
}

struct ControlSnapshot: Equatable {
    let id: UInt64
    let windowID: CGWindowID?
    let pid: pid_t
    let bundleID: String
    let appName: String
    let title: String
    let subrole: String
    let regularApp: Bool
    let frame: CGRect
    let usableFrame: CGRect
    let displayID: UInt32
    let visible: Bool
    let onScreen: Bool
    let minimized: Bool
    let appHidden: Bool
    let fullScreen: Bool
    let active: Bool
    let restore: Bool
    let snapped: Bool
    let busy: Bool
    let canMinimize: Bool
    let canResize: Bool
    let canClose: Bool

    var taskbarInput: TaskbarWindowInput {
        TaskbarWindowInput(
            id: id,
            cgWindowID: windowID,
            pid: pid,
            bundleID: bundleID,
            appName: appName,
            title: title,
            displayID: displayID,
            subrole: subrole,
            regularApp: regularApp,
            onScreen: onScreen,
            minimized: minimized,
            appHidden: appHidden,
            fullScreen: fullScreen,
            active: active,
            restore: restore,
            canMinimize: canMinimize,
            canResize: canResize,
            canClose: canClose
        )
    }
}

struct ServiceSnapshot: Equatable {
    let windows: [ControlSnapshot]
    let displays: [DisplayGeometry]
    let badges: [String: String]
    let fullScreenDisplayIDs: Set<UInt32>
    let snapPreview: WindowSnapTarget?
}
