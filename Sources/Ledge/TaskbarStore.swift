import AppKit
import Foundation
import LedgeCore

struct InstalledAppInfo: Equatable {
    let bundleID: String
    let name: String
    let englishName: String
    let url: URL
}

struct RecentFileItem: Equatable {
    let url: URL
    let name: String
    let folderLabel: String
    let modifiedAt: Date
}

final class AppRegistry {
    static let shared = AppRegistry()
    private var iconCache: [String: NSImage] = [:]
    private var nameCache: [String: String] = [:]
    private var urlCache: [String: URL] = [:]
    private var installedCache: [InstalledAppInfo] = []
    private var lastScanTime: CFAbsoluteTime = 0
    private var recentFilesCache: [RecentFileItem] = []
    private var lastRecentFilesScan: CFAbsoluteTime = 0
    private let scanQueue = DispatchQueue(
        label: "\(Bundle.main.bundleIdentifier ?? TaskbarConfiguration.appBundleID).appScan",
        qos: .utility
    )

    func appURL(forBundleID bundleID: String) -> URL? {
        let key = bundleID.lowercased()
        guard !key.isEmpty else { return nil }
        if let cached = urlCache[key] { return cached }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            urlCache[key] = url
            return url
        }
        return nil
    }

    func displayName(forBundleID bundleID: String, fallback: String = "") -> String {
        let key = bundleID.lowercased()
        if !key.isEmpty, let cached = nameCache[key], !cached.isEmpty { return cached }
        if !fallback.isEmpty {
            if !key.isEmpty { nameCache[key] = fallback }
            return fallback
        }
        if let url = appURL(forBundleID: bundleID) {
            let raw = FileManager.default.displayName(atPath: url.path)
            let cleaned = raw.hasSuffix(".app") ? String(raw.dropLast(4)) : raw
            if !cleaned.isEmpty {
                if !key.isEmpty { nameCache[key] = cleaned }
                return cleaned
            }
        }
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first,
           let name = running.localizedName, !name.isEmpty {
            if !key.isEmpty { nameCache[key] = name }
            return name
        }
        return bundleID.split(separator: ".").last.map(String.init) ?? "App"
    }

    func icon(forBundleID bundleID: String, pid: pid_t? = nil) -> NSImage {
        let key = bundleID.lowercased()
        if !key.isEmpty, let cached = iconCache[key] { return cached }
        var image: NSImage?
        if let pid, let running = NSRunningApplication(processIdentifier: pid), let appIcon = running.icon {
            image = appIcon
        } else if !key.isEmpty, let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first,
                  let appIcon = running.icon {
            image = appIcon
        } else if let url = appURL(forBundleID: bundleID) {
            image = NSWorkspace.shared.icon(forFile: url.path)
        }
        let resolved = (image?.copy() as? NSImage) ?? NSWorkspace.shared.icon(for: .applicationBundle)
        let raster = rasterizeIcon(resolved, pointSize: 36)
        if !key.isEmpty { iconCache[key] = raster }
        return raster
    }

    func icon(forURL url: URL) -> NSImage {
        let key = "url:\(url.path)"
        if let cached = iconCache[key] { return cached }
        let resolved = (NSWorkspace.shared.icon(forFile: url.path).copy() as? NSImage)
            ?? NSWorkspace.shared.icon(for: .applicationBundle)
        let raster = rasterizeIcon(resolved, pointSize: 36)
        iconCache[key] = raster
        return raster
    }

    private func rasterizeIcon(_ source: NSImage, pointSize: CGFloat) -> NSImage {
        let pixelDim = Int(pointSize * 2)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelDim,
            pixelsHigh: pixelDim,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            source.size = NSSize(width: pointSize, height: pointSize)
            return source
        }
        rep.size = NSSize(width: pointSize, height: pointSize)
        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            ctx.imageInterpolation = .high
            source.draw(
                in: NSRect(x: 0, y: 0, width: pointSize, height: pointSize),
                from: .zero,
                operation: .sourceOver,
                fraction: 1.0
            )
        }
        NSGraphicsContext.restoreGraphicsState()
        let out = NSImage(size: NSSize(width: pointSize, height: pointSize))
        out.addRepresentation(rep)
        return out
    }

    func recentFiles(limit: Int = 6, forceRefresh: Bool = false, completion: @escaping ([RecentFileItem]) -> Void) {
        let now = CFAbsoluteTimeGetCurrent()
        if !forceRefresh, !recentFilesCache.isEmpty, now - lastRecentFilesScan < 30 {
            completion(Array(recentFilesCache.prefix(limit)))
            return
        }
        scanQueue.async { [weak self] in
            let scanned = Self.scanRecentFiles(limit: max(limit, 8))
            DispatchQueue.main.async {
                guard let self else { return }
                self.recentFilesCache = scanned
                self.lastRecentFilesScan = CFAbsoluteTimeGetCurrent()
                completion(Array(scanned.prefix(limit)))
            }
        }
    }

    func installedApps(forceRefresh: Bool = false, completion: @escaping ([InstalledAppInfo]) -> Void) {
        let now = CFAbsoluteTimeGetCurrent()
        if !forceRefresh, !installedCache.isEmpty, now - lastScanTime < 60 {
            completion(installedCache)
            return
        }
        scanQueue.async { [weak self] in
            let scanned = Self.scanInstalledApps()
            DispatchQueue.main.async {
                guard let self else { return }
                self.installedCache = scanned
                self.lastScanTime = CFAbsoluteTimeGetCurrent()
                for app in scanned where !app.bundleID.isEmpty {
                    self.urlCache[app.bundleID.lowercased()] = app.url
                    self.nameCache[app.bundleID.lowercased()] = app.name
                }
                completion(scanned)
            }
        }
    }

    func launch(bundleID: String, action: PinnedAppAction) {
        guard !bundleID.isEmpty else { return }
        let lower = bundleID.lowercased()
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first

        if action == .newWindow {
            switch lower {
            case "com.apple.finder":
                runOpen(arguments: ["-a", "Finder", NSHomeDirectory()])
                return
            case "com.apple.terminal":
                runOpen(arguments: ["-a", "Terminal", NSHomeDirectory()])
                return
            case "com.google.chrome":
                if running != nil {
                    runOpen(arguments: ["-na", "Google Chrome", "--args", "--new-window"])
                    return
                }
            case "com.microsoft.vscode":
                if running != nil, let url = appURL(forBundleID: bundleID) {
                    runOpen(arguments: ["-a", url.path, "--args", "--new-window"])
                    return
                }
            default:
                break
            }
        }

        if let url = appURL(forBundleID: bundleID) {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            config.createsNewApplicationInstance = false
            NSWorkspace.shared.openApplication(at: url, configuration: config) { [weak self] _, error in
                if error != nil { self?.runOpen(arguments: ["-a", url.path]) }
            }
        } else if let running {
            if running.isHidden { running.unhide() }
            running.activate(options: [.activateIgnoringOtherApps])
        } else {
            runOpen(arguments: ["-b", bundleID])
        }
    }

    func launch(url: URL) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { [weak self] _, error in
            if error != nil { self?.runOpen(arguments: ["-a", url.path]) }
        }
    }

    func openItem(url: URL) {
        if url.pathExtension.lowercased() == "app" {
            launch(url: url)
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    private static func scanRecentFiles(limit: Int) -> [RecentFileItem] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let folders: [(URL, String)] = [
            (home.appendingPathComponent("Desktop", isDirectory: true), "Desktop"),
            (home.appendingPathComponent("Downloads", isDirectory: true), "Downloads"),
            (home.appendingPathComponent("Documents", isDirectory: true), "Documents")
        ]
        var collected: [RecentFileItem] = []
        for (folderURL, label) in folders {
            guard let items = try? fm.contentsOfDirectory(
                at: folderURL,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for url in items {
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
                guard values?.isRegularFile == true, let date = values?.contentModificationDate else { continue }
                collected.append(RecentFileItem(url: url, name: url.lastPathComponent, folderLabel: label, modifiedAt: date))
            }
        }
        collected.sort { $0.modifiedAt > $1.modifiedAt }
        return Array(collected.prefix(limit))
    }

    private func runOpen(arguments: [String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = arguments
        try? process.run()
    }

    private static func scanInstalledApps() -> [InstalledAppInfo] {
        let fm = FileManager.default
        let roots: [URL] = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications/Utilities", isDirectory: true),
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        ]
        var seenBundles = Set<String>()
        var seenPaths = Set<String>()
        var results: [InstalledAppInfo] = []

        func visit(_ dir: URL, depth: Int) {
            guard depth <= 2,
                  let items = try? fm.contentsOfDirectory(
                      at: dir,
                      includingPropertiesForKeys: [.isDirectoryKey, .isHiddenKey],
                      options: [.skipsHiddenFiles]
                  ) else { return }
            for item in items {
                let ext = item.pathExtension.lowercased()
                if ext == "app" {
                    let resolvedPath = item.resolvingSymlinksInPath().path
                    guard seenPaths.insert(resolvedPath).inserted else { continue }
                    let bundle = Bundle(url: item)
                    let bundleID = bundle?.bundleIdentifier ?? ""
                    if !bundleID.isEmpty {
                        let lower = bundleID.lowercased()
                        let selfID = (Bundle.main.bundleIdentifier ?? TaskbarConfiguration.appBundleID).lowercased()
                        if lower == selfID || lower == TaskbarConfiguration.appBundleID.lowercased() { continue }
                        if !seenBundles.insert(lower).inserted { continue }
                    }
                    let rawDisplay = fm.displayName(atPath: item.path)
                    let display = rawDisplay.hasSuffix(".app") ? String(rawDisplay.dropLast(4)) : rawDisplay
                    let english = item.deletingPathExtension().lastPathComponent
                    results.append(InstalledAppInfo(
                        bundleID: bundleID,
                        name: display.isEmpty ? english : display,
                        englishName: english,
                        url: item
                    ))
                } else if depth == 0,
                          (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                          item.lastPathComponent != "Utilities" {
                    visit(item, depth: depth + 1)
                }
            }
        }

        for root in roots { visit(root, depth: 0) }
        return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

enum PermissionHelper {
    static func openPrivacyPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
        activateSystemSettings()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            activateSystemSettings()
        }
    }

    static func activateSystemSettings() {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first {
            if app.isHidden { app.unhide() }
            app.activate(options: [.activateIgnoringOtherApps])
        }
    }

    static func revealAppInFinder() {
        let installed = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications/Ledge.app")
        let target = FileManager.default.fileExists(atPath: installed.path) ? installed : Bundle.main.bundleURL
        NSWorkspace.shared.activateFileViewerSelecting([target])
    }

    static func requestCommonPermissions() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            let home = fm.homeDirectoryForCurrentUser
            for folder in ["Desktop", "Documents", "Downloads"] {
                let url = home.appendingPathComponent(folder, isDirectory: true)
                _ = try? fm.contentsOfDirectory(atPath: url.path)
            }
            // Trigger in-process Automation consent attributed directly to Ledge.
            DispatchQueue.main.async {
                var errorInfo: NSDictionary?
                let script = NSAppleScript(source: "tell application \"System Events\" to get name of first process")
                _ = script?.executeAndReturnError(&errorInfo)
                openPrivacyPane("Privacy_AllFiles")
            }
        }
    }

    static func hasFullDiskAccess() -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [
            home.appendingPathComponent("Library/Application Support/com.apple.TCC/TCC.db").path,
            home.appendingPathComponent("Library/Safari/Bookmarks.plist").path,
            "/Library/Application Support/com.apple.TCC/TCC.db"
        ]
        for path in candidates {
            if FileManager.default.isReadableFile(atPath: path) { return true }
        }
        return false
    }

    static func isNativeEdgeTilingDisabled() -> Bool {
        let domain = "com.apple.WindowManager" as CFString
        CFPreferencesAppSynchronize(domain)
        let edge = (CFPreferencesCopyAppValue("EnableTilingByEdgeDrag" as CFString, domain) as? Bool) ?? true
        let top = (CFPreferencesCopyAppValue("EnableTopTilingByEdgeDrag" as CFString, domain) as? Bool) ?? true
        return !edge && !top
    }

    static func setNativeEdgeTilingDisabled(_ disabled: Bool, completion: (() -> Void)? = nil) {
        let value = disabled ? "false" : "true"
        DispatchQueue.global(qos: .userInitiated).async {
            for key in ["EnableTilingByEdgeDrag", "EnableTopTilingByEdgeDrag", "EnableTilingOptionAccelerator"] {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
                p.arguments = ["write", "com.apple.WindowManager", key, "-bool", value]
                try? p.run()
                p.waitUntilExit()
            }
            let reload = Process()
            reload.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
            reload.arguments = ["WindowManager"]
            try? reload.run()
            reload.waitUntilExit()
            if let completion {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { completion() }
            }
        }
    }
}

enum DockHelper {
    private static let dockDomain = "com.apple.dock" as CFString
    private static let backupSavedKey = "ledge.dock.backup.saved"
    private static let backupOrientationKey = "ledge.dock.backup.orientation"
    private static let backupAutohideKey = "ledge.dock.backup.autohide"

    static func currentSnapshot() -> DockSnapshot {
        CFPreferencesAppSynchronize(dockDomain)
        let orientationRaw = CFPreferencesCopyAppValue("orientation" as CFString, dockDomain) as? String
        let autohideVal = CFPreferencesCopyAppValue("autohide" as CFString, dockDomain)
        let autohide: Bool
        if let b = autohideVal as? Bool {
            autohide = b
        } else if let n = autohideVal as? NSNumber {
            autohide = n.boolValue
        } else {
            autohide = false
        }
        return DockSnapshot(orientation: DockOrientation(defaultsValue: orientationRaw), autohide: autohide)
    }

    static var hasSavedBackup: Bool {
        UserDefaults.standard.bool(forKey: backupSavedKey)
    }

    static func moveToSideAndAutoHide(_ side: DockOrientation, completion: (() -> Void)? = nil) {
        let targetSide: DockOrientation = (side == .right) ? .right : .left
        saveBackupIfNeeded()
        apply(orientation: targetSide, autohide: true, completion: completion)
    }

    static func restoreOriginalOrBottom(completion: (() -> Void)? = nil) {
        let defaults = UserDefaults.standard
        let orientation: DockOrientation
        let autohide: Bool
        if defaults.bool(forKey: backupSavedKey) {
            orientation = DockOrientation(defaultsValue: defaults.string(forKey: backupOrientationKey))
            autohide = defaults.bool(forKey: backupAutohideKey)
        } else {
            orientation = .bottom
            autohide = false
        }
        apply(orientation: orientation, autohide: autohide, completion: completion)
    }

    private static func saveBackupIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: backupSavedKey) else { return }
        let current = currentSnapshot()
        defaults.set(current.orientation.rawValue, forKey: backupOrientationKey)
        defaults.set(current.autohide, forKey: backupAutohideKey)
        defaults.set(true, forKey: backupSavedKey)
    }

    private static func apply(orientation: DockOrientation, autohide: Bool, completion: (() -> Void)?) {
        DispatchQueue.global(qos: .userInitiated).async {
            let p1 = Process()
            p1.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
            p1.arguments = ["write", "com.apple.dock", "orientation", "-string", orientation.rawValue]
            try? p1.run()
            p1.waitUntilExit()

            let p2 = Process()
            p2.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
            p2.arguments = ["write", "com.apple.dock", "autohide", "-bool", autohide ? "true" : "false"]
            try? p2.run()
            p2.waitUntilExit()

            let reload = Process()
            reload.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
            reload.arguments = ["Dock"]
            try? reload.run()
            reload.waitUntilExit()

            if let completion {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { completion() }
            }
        }
    }
}

final class TaskbarStore {
    private static let storageKey = "taskbar.configuration.v1"
    private let defaults: UserDefaults
    private(set) var configuration: TaskbarConfiguration
    var onChange: ((TaskbarConfiguration) -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode(TaskbarConfiguration.self, from: data) {
            self.configuration = decoded
        } else {
            self.configuration = Self.buildInitialConfiguration()
            persist()
        }
        L10n.language = self.configuration.language
    }

    func update(_ transform: (inout TaskbarConfiguration) -> Void) {
        var next = configuration
        transform(&next)
        next.barHeight = next.clampedBarHeight
        guard next != configuration else { return }
        configuration = next
        L10n.language = configuration.language
        persist()
        onChange?(configuration)
    }

    func isPinned(_ bundleID: String) -> Bool {
        let key = bundleID.lowercased()
        return configuration.pinnedApps.contains { $0.bundleID.lowercased() == key }
    }

    func togglePin(bundleID: String) {
        guard !bundleID.isEmpty else { return }
        let key = bundleID.lowercased()
        update { config in
            if let idx = config.pinnedApps.firstIndex(where: { $0.bundleID.lowercased() == key }) {
                config.pinnedApps.remove(at: idx)
            } else {
                let action: PinnedAppAction = ["com.apple.finder", "com.apple.terminal"].contains(key)
                    ? .newWindow : .launchOrActivate
                config.pinnedApps.append(PinnedApp(bundleID: bundleID, action: action))
            }
        }
    }

    func isStartPinned(_ bundleID: String) -> Bool {
        let key = bundleID.lowercased()
        return configuration.startPinnedApps.contains { $0.lowercased() == key }
    }

    func toggleStartPin(bundleID: String) {
        guard !bundleID.isEmpty else { return }
        let key = bundleID.lowercased()
        update { config in
            if let idx = config.startPinnedApps.firstIndex(where: { $0.lowercased() == key }) {
                config.startPinnedApps.remove(at: idx)
            } else {
                config.startPinnedApps.append(bundleID)
            }
        }
    }

    func moveStartPinnedToTop(bundleID: String) {
        let key = bundleID.lowercased()
        update { config in
            guard let idx = config.startPinnedApps.firstIndex(where: { $0.lowercased() == key }), idx > 0 else { return }
            let item = config.startPinnedApps.remove(at: idx)
            config.startPinnedApps.insert(item, at: 0)
        }
    }

    func recordStartLaunch(bundleID: String?) {
        guard let bundleID, !bundleID.isEmpty else { return }
        let key = bundleID.lowercased()
        update { config in
            config.recentStartApps.removeAll { $0.lowercased() == key }
            config.recentStartApps.insert(bundleID, at: 0)
            if config.recentStartApps.count > 8 {
                config.recentStartApps = Array(config.recentStartApps.prefix(8))
            }
        }
    }

    func resetStartPinsToDefault() {
        update { config in
            config.startPinnedApps = Self.defaultInstalledStartPins()
        }
    }

    func movePinnedApp(bundleID: String, toIndex targetIndex: Int) {
        let key = bundleID.lowercased()
        update { config in
            guard let source = config.pinnedApps.firstIndex(where: { $0.bundleID.lowercased() == key }) else { return }
            let clamped = min(max(targetIndex, 0), config.pinnedApps.count - 1)
            guard source != clamped else { return }
            let item = config.pinnedApps.remove(at: source)
            config.pinnedApps.insert(item, at: clamped)
        }
    }

    func movePinnedApp(bundleID: String, by delta: Int) {
        let key = bundleID.lowercased()
        guard let source = configuration.pinnedApps.firstIndex(where: { $0.bundleID.lowercased() == key }) else { return }
        movePinnedApp(bundleID: bundleID, toIndex: source + delta)
    }

    func resetDefaults() {
        let fresh = Self.buildInitialConfiguration()
        configuration = fresh
        L10n.language = configuration.language
        persist()
        onChange?(configuration)
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(configuration) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }

    private static func buildInitialConfiguration() -> TaskbarConfiguration {
        var config = TaskbarConfiguration()
        config.pinnedApps = TaskbarConfiguration.defaultPinnedApps.filter {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.bundleID) != nil
        }
        config.startPinnedApps = defaultInstalledStartPins()
        config.blacklistedBundleIDs = []
        config.hasCompletedOnboarding = false
        return config
    }

    private static func defaultInstalledStartPins() -> [String] {
        TaskbarConfiguration.defaultStartPinnedBundleIDs.filter {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil
        }
    }
}
