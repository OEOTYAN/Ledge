import AppKit
import ApplicationServices
import CoreGraphics
import LedgeCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var service: WindowService?
    private var panels: [UInt64: WindowControlsPanel] = [:]
    private let taskbarStore = TaskbarStore()
    private lazy var taskbarController = TaskbarController(store: taskbarStore)
    private lazy var lockScreenController = LockScreenController(store: taskbarStore)
    private lazy var onboardingWindow = OnboardingWindow(store: taskbarStore)
    private var statusItem: NSStatusItem?
    private var promptedOnboardingThisSession = false
    private var permissionTimer: Timer?
    private var maintenanceTimer: Timer?
    private var notificationTokens: [NSObjectProtocol] = []
    private let mouseObservation = MouseInputObservation()
    private var trusted = false
    private var fixtureWindows: [NSWindow] = []
    private var fixtureClickCount = 0
    private var instanceLock: Int32 = -1

    func applicationDidFinishLaunching(_ notification: Notification) {
        if ProcessInfo.processInfo.arguments.contains("--fixture") {
            startFixture()
            return
        }
        let lockPath = FileManager.default.temporaryDirectory.appendingPathComponent("Ledge.instance.lock").path
        instanceLock = open(lockPath, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard instanceLock >= 0, flock(instanceLock, LOCK_EX | LOCK_NB) == 0 else {
            NSApp.terminate(nil)
            return
        }
        NSApp.setActivationPolicy(.accessory)
        configureStatusItem()
        let diagnosticsURL = argument(after: "--diagnostics").map { URL(fileURLWithPath: $0) }
        let service = WindowService(diagnosticsURL: diagnosticsURL, taskbarConfiguration: taskbarStore.configuration)
        service.onSnapshot = { [weak self] snapshot in self?.apply(snapshot) }
        service.onDragFrame = { [weak self] windowID, frame, snap in
            self?.applyDragFrame(windowID: windowID, frame: frame, snap: snap)
        }
        service.onActionResult = { [weak self] _, success in
            if !success { NSSound.beep() }
            self?.service?.requestStackRefresh()
        }
        self.service = service
        configureTaskbar()
        configureLockScreen()
        configureOnboarding()
        installNotifications()
        let permissionTimer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.checkPermission() }
        self.permissionTimer = permissionTimer
        RunLoop.main.add(permissionTimer, forMode: .common)
        checkPermission()
    }

    func applicationWillTerminate(_ notification: Notification) {
        service?.stop()
        lockScreenController.stop()
        taskbarController.hideAll()
        maintenanceTimer?.invalidate()
        permissionTimer?.invalidate()
        mouseObservation.stop()
        for token in notificationTokens { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        if instanceLock >= 0 { close(instanceLock) }
    }

    private func checkPermission() {
        let allowed = AXIsProcessTrusted()
        guard allowed != trusted || (!allowed && !onboardingWindow.isVisible) else { return }
        trusted = allowed
        configureStatusMenu()
        lockScreenController.setTrusted(allowed)
        if allowed {
            if taskbarStore.configuration.hasCompletedOnboarding {
                onboardingWindow.dismissAndStop()
                NSApp.setActivationPolicy(.accessory)
            } else if !promptedOnboardingThisSession {
                promptedOnboardingThisSession = true
                onboardingWindow.present()
            } else if !onboardingWindow.isVisible {
                NSApp.setActivationPolicy(.accessory)
            }
            service?.start(environment: .capture())
            if maintenanceTimer == nil {
                let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
                    guard let self else { return }
                    if !self.lockScreenController.isLocked && self.taskbarStore.configuration.showWindowControls {
                        for panel in self.panels.values { panel.ensurePresentedIfNeeded() }
                    }
                    self.service?.update(environment: .capture())
                }
                maintenanceTimer = timer
                RunLoop.main.add(timer, forMode: .common)
            }
            installMouseObservation()
        } else {
            service?.stop()
            maintenanceTimer?.invalidate()
            maintenanceTimer = nil
            mouseObservation.stop()
            for panel in panels.values { panel.hide() }
            taskbarController.hideAll()
            promptedOnboardingThisSession = true
            onboardingWindow.present()
        }
    }

    private func installNotifications() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didHideApplicationNotification,
                     NSWorkspace.didUnhideApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            notificationTokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                guard let self, self.trusted else { return }
                let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                if name == NSWorkspace.activeSpaceDidChangeNotification {
                    if !self.lockScreenController.isLocked && self.taskbarStore.configuration.showWindowControls {
                        for panel in self.panels.values { panel.ensurePresentedIfNeeded() }
                    }
                }
                self.service?.update(environment: .capture(), changedPID: application?.processIdentifier)
            })
        }
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    @objc private func screensChanged() {
        guard trusted else { return }
        lockScreenController.screensChanged()
        service?.update(environment: .capture(), force: true)
    }

    private func installMouseObservation() {
        mouseObservation.onDown = { [weak self] point, id in
            guard let self, !self.lockScreenController.isLocked else { return }
            self.service?.mouseDown(at: point, eventWindowID: id)
        }
        mouseObservation.onManagedDown = { [weak self] id, point in
            guard let self, !self.lockScreenController.isLocked else { return }
            self.service?.mouseDown(at: point, managedWindowID: id)
        }
        mouseObservation.onDrag = { [weak self] point in
            guard let self, !self.lockScreenController.isLocked else { return }
            self.service?.mouseDragged(at: point)
        }
        mouseObservation.onUp = { [weak self] point in
            guard let self, !self.lockScreenController.isLocked else { return }
            self.service?.mouseUp(at: point)
        }
        mouseObservation.onCancel = { [weak self] in self?.service?.cancelDrag() }
        mouseObservation.onContextClick = { [weak self] in
            guard let self, !self.lockScreenController.isLocked else { return }
            self.service?.requestStackRefresh()
        }
        service?.inputObservationReady(mouseObservation.start())
    }

    private func configureLockScreen() {
        lockScreenController.onStateChanged = { [weak self] phase in
            guard let self else { return }
            if phase != .unlocked {
                self.service?.cancelDrag()
                for panel in self.panels.values { panel.hide() }
                self.taskbarController.hideAll()
                self.updateOwnWindowIDs()
            } else {
                if let snapshot = self.lastSnapshot {
                    self.apply(snapshot)
                }
                self.service?.update(environment: .capture(), force: true)
            }
        }
    }

    private func configureOnboarding() {
        onboardingWindow.onOpenSettings = { [weak self] in
            self?.taskbarController.openSettings()
        }
        onboardingWindow.onComplete = { [weak self] in
            guard let self else { return }
            if self.trusted, let snapshot = self.lastSnapshot {
                self.apply(snapshot)
            }
        }
    }

    private func configureTaskbar() {
        taskbarStore.onChange = { [weak self] config in
            guard let self else { return }
            self.service?.updateTaskbarConfiguration(config)
            self.taskbarController.configurationChanged()
            self.lockScreenController.configurationChanged()
            if !config.showWindowControls {
                for panel in self.panels.values { panel.hide() }
            } else if let snapshot = self.lastSnapshot {
                self.apply(snapshot)
            }
            self.configureStatusMenu()
        }
        taskbarController.onPerformCommand = { [weak self] command, windowID in
            self?.service?.perform(command, windowID: windowID)
        }
        taskbarController.onActivateWindow = { [weak self] windowID in
            self?.service?.activate(windowID: windowID)
        }
        taskbarController.onActivateOrMinimize = { [weak self] windowID, frontmostPID in
            self?.service?.activateOrMinimize(windowID: windowID, frontmostPID: frontmostPID)
        }
        taskbarController.onCloseAllWindows = { [weak self] bundleID in
            self?.service?.closeAllWindows(bundleID: bundleID)
        }
        taskbarController.onToggleShowDesktop = { [weak self] displayID in
            self?.service?.toggleShowDesktop(displayID: displayID)
        }
        taskbarController.onQuitApplication = { [weak self] pid in
            self?.service?.quitApplication(pid: pid)
        }
        taskbarController.onApplicationLaunched = { [weak self] bundleID in
            guard let self else { return }
            for delay in [0.35, 1.0, 2.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    self?.service?.requestApplicationRefresh(bundleID: bundleID)
                }
            }
        }
        taskbarController.onOwnWindowIDsChanged = { [weak self] ids in
            self?.updateOwnWindowIDs(taskbarIDs: ids)
        }
        taskbarController.onLockScreen = { [weak self] in
            self?.lockScreenController.lock()
        }
        taskbarController.onHotkeyRecordingChanged = { [weak self] recording in
            self?.lockScreenController.isRecordingHotkey = recording
        }
        taskbarController.onOpenOnboarding = { [weak self] in
            self?.openOnboarding()
        }
        taskbarController.onQuitApp = { [weak self] in
            self?.quit()
        }
    }

    private func updateOwnWindowIDs(taskbarIDs: Set<CGWindowID>? = nil) {
        var ids = taskbarIDs ?? taskbarController.ownWindowIDs
        for panel in panels.values {
            if let id = CGWindowID(exactly: panel.windowNumber), id > 0 {
                ids.insert(id)
            }
        }
        ids.formUnion(lockScreenController.ownWindowIDs)
        mouseObservation.updateOwnWindowIDs(ids)
    }

    private var lastDisplays: [DisplayGeometry] = []
    private var lastSnapshot: ServiceSnapshot?

    private func applyDragFrame(windowID: UInt64, frame: CGRect, snap: WindowSnapTarget?) {
        guard !lockScreenController.isLocked else { return }
        taskbarController.updateSnapPreview(snap, displays: lastDisplays)
        guard taskbarStore.configuration.showWindowControls else { return }
        guard let panel = panels[windowID] else { return }
        let controls = WindowGeometry.controlsFrame(in: frame)
        guard let display = WindowGeometry.display(for: controls, among: lastDisplays),
              let screen = NSScreen.screens.first(where: {
                  ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display.id
              }) else { return }
        let origin = CGPoint(x: round(screen.frame.minX + controls.minX - display.bounds.minX),
                             y: round(screen.frame.maxY - (controls.minY - display.bounds.minY) - controls.height))
        if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
    }

    private func apply(_ snapshot: ServiceSnapshot) {
        lastSnapshot = snapshot
        lastDisplays = snapshot.displays
        mouseObservation.update(snapshot)
        if lockScreenController.isLocked {
            for panel in panels.values { panel.hide() }
            taskbarController.hideAll()
            updateOwnWindowIDs()
            return
        }
        let showControls = taskbarStore.configuration.showWindowControls
        let active = Set(snapshot.windows.map(\.id))
        for id in panels.keys.filter({ !active.contains($0) }) {
            panels.removeValue(forKey: id)?.close()
        }
        if showControls {
            for target in snapshot.windows {
                guard target.visible || panels[target.id] != nil else { continue }
                let panel: WindowControlsPanel
                if let existing = panels[target.id] {
                    panel = existing
                } else {
                    panel = WindowControlsPanel(targetID: target.id)
                    panel.onCommand = { [weak self] command in self?.service?.perform(command, windowID: target.id) }
                    panels[target.id] = panel
                }
                let controls = WindowGeometry.controlsFrame(in: target.frame)
                guard let display = WindowGeometry.display(for: controls, among: snapshot.displays),
                      let screen = NSScreen.screens.first(where: {
                          ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display.id
                      }) else { panel.hide(); continue }
                let origin = CGPoint(x: round(screen.frame.minX + controls.minX - display.bounds.minX),
                                     y: round(screen.frame.maxY - (controls.minY - display.bounds.minY) - controls.height))
                panel.update(target, origin: origin)
            }
        } else {
            for panel in panels.values { panel.hide() }
        }
        taskbarController.apply(snapshot)
        updateOwnWindowIDs()
    }

    private func configureStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem?.button?.image = Self.makeMenuBarIcon()
        statusItem?.button?.toolTip = "Ledge"
        configureStatusMenu()
    }

    /// Minimalist monochrome template status-bar icon matching Ledge's window + bottom-ledge silhouette.
    private static func makeMenuBarIcon() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            NSColor.black.setStroke()
            NSColor.black.setFill()

            let frameRect = CGRect(x: 2.0, y: 3.0, width: 14.0, height: 12.0)
            let framePath = NSBezierPath(roundedRect: frameRect, xRadius: 3.0, yRadius: 3.0)
            framePath.lineWidth = 1.4
            framePath.stroke()

            let ledgeRect = CGRect(x: 3.6, y: 4.5, width: 10.8, height: 2.4)
            NSBezierPath(roundedRect: ledgeRect, xRadius: 1.0, yRadius: 1.0).fill()

            let dotRect = CGRect(x: 11.4, y: 11.3, width: 2.2, height: 1.4)
            NSBezierPath(roundedRect: dotRect, xRadius: 0.7, yRadius: 0.7).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Ledge"
        return image
    }

    private func configureStatusMenu() {
        let menu = NSMenu()
        let permission = NSMenuItem(
            title: trusted ? L10n.t("辅助功能已开启", "Accessibility Enabled") : L10n.t("需要辅助功能权限", "Accessibility Required"),
            action: nil,
            keyEquivalent: ""
        )
        permission.isEnabled = false
        menu.addItem(permission)
        if !trusted {
            let item = NSMenuItem(title: L10n.t("打开辅助功能设置", "Open Accessibility Settings"), action: #selector(openAccessibility), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let toggleTaskbar = NSMenuItem(title: L10n.t("启用内置任务栏", "Enable Built-in Taskbar"), action: #selector(toggleTaskbarEnabled), keyEquivalent: "")
        toggleTaskbar.target = self
        toggleTaskbar.state = taskbarStore.configuration.enabled ? .on : .off
        menu.addItem(toggleTaskbar)
        let toggleControls = NSMenuItem(title: L10n.t("显示右上角窗口控制按钮", "Show Top-Right Window Controls"), action: #selector(toggleWindowControls), keyEquivalent: "")
        toggleControls.target = self
        toggleControls.state = taskbarStore.configuration.showWindowControls ? .on : .off
        menu.addItem(toggleControls)
        let settingsItem = NSMenuItem(title: L10n.t("Ledge 设置...", "Ledge Settings..."), action: #selector(openTaskbarSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)
        let lockHotkey = taskbarStore.configuration.lockScreen.hotkey.displayString
        let lockItem = NSMenuItem(title: L10n.t("隐私锁屏（\(lockHotkey)）", "Privacy Lock Screen (\(lockHotkey))"), action: #selector(triggerLockScreen), keyEquivalent: "")
        lockItem.target = self
        lockItem.isEnabled = trusted
        menu.addItem(lockItem)
        let permItem = NSMenuItem(title: L10n.t("申请系统权限 / 打开完全磁盘访问...", "Request Permissions / Full Disk Access..."), action: #selector(requestAllPermissions), keyEquivalent: "")
        permItem.target = self
        menu.addItem(permItem)
        let onboardingItem = NSMenuItem(title: L10n.t("初次使用引导 / 调整系统程序坞...", "Setup Guide / Adjust Native Dock..."), action: #selector(openOnboarding), keyEquivalent: "")
        onboardingItem.target = self
        menu.addItem(onboardingItem)
        let desktopItem = NSMenuItem(title: L10n.t("显示桌面", "Show Desktop"), action: #selector(toggleDesktop), keyEquivalent: "")
        desktopItem.target = self
        menu.addItem(desktopItem)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: L10n.t("退出 Ledge", "Quit Ledge"), action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        statusItem?.menu = menu
    }

    @objc private func openAccessibility() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    @objc private func toggleTaskbarEnabled() {
        taskbarStore.update { $0.enabled.toggle() }
    }

    @objc private func toggleWindowControls() {
        taskbarStore.update { $0.showWindowControls.toggle() }
    }

    @objc private func openTaskbarSettings() {
        taskbarController.openSettings()
    }

    @objc private func triggerLockScreen() {
        lockScreenController.lock()
    }

    @objc private func requestAllPermissions() {
        PermissionHelper.requestCommonPermissions()
    }

    @objc private func openOnboarding() {
        onboardingWindow.present()
    }

    @objc private func toggleDesktop() {
        service?.toggleShowDesktop(displayID: nil)
    }

    @objc private func quit() { NSApp.terminate(nil) }

    private func argument(after name: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: name), index + 1 < args.count else { return nil }
        return args[index + 1]
    }

    private func startFixture() {
        NSApp.setActivationPolicy(.regular)
        for (index, title) in ["Document", "Image"].enumerated() {
            let window = NSWindow(contentRect: CGRect(x: 240 + index * 170, y: 180 + index * 100, width: 760, height: 530),
                                  styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            window.title = "Ledge Test \(title)"
            window.minSize = CGSize(width: 280, height: 180)
            window.isReleasedWhenClosed = false
            let view = NSView()
            view.wantsLayer = true
            view.layer?.backgroundColor = (index == 0 ? NSColor.windowBackgroundColor : NSColor.controlBackgroundColor).cgColor
            window.contentView = view
            if index == 0 {
                let button = NSButton(title: "Native Clicks: 0", target: self, action: #selector(fixtureClicked(_:)))
                button.bezelStyle = .rounded
                let segments = NSSegmentedControl(labels: ["A", "B"], trackingMode: .selectOne, target: nil, action: nil)
                segments.selectedSegment = 0
                let raw = FixtureClickSurface(frame: CGRect(x: 0, y: 0, width: 170, height: 30))
                let spacer = NSView()
                let stack = NSStackView(views: [button, segments, raw, spacer])
                stack.orientation = .horizontal
                stack.spacing = 12
                stack.frame = CGRect(x: 0, y: 0, width: 600, height: 30)
                NSLayoutConstraint.activate([button.widthAnchor.constraint(equalToConstant: 120),
                                             segments.widthAnchor.constraint(equalToConstant: 80),
                                             raw.widthAnchor.constraint(equalToConstant: 170),
                                             raw.heightAnchor.constraint(equalToConstant: 30),
                                             spacer.widthAnchor.constraint(equalToConstant: 150)])
                let accessory = NSTitlebarAccessoryViewController()
                accessory.view = stack
                accessory.layoutAttribute = .right
                window.addTitlebarAccessoryViewController(accessory)
            }
            window.makeKeyAndOrderFront(nil)
            fixtureWindows.append(window)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func fixtureClicked(_ sender: NSButton) {
        fixtureClickCount += 1
        sender.title = "Native Clicks: \(fixtureClickCount)"
    }
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.run()
