import AppKit
import CoreGraphics
import QuartzCore
import LedgeCore

private struct TaskbarRenderState: Equatable {
    let displays: [DisplayGeometry]
    let fullScreenDisplayIDs: Set<UInt32>
    let configuration: TaskbarConfiguration
    let plans: [TaskbarDisplayPlan]
    let startMenuOpen: Bool
}

final class TaskbarController {
    var onPerformCommand: ((WindowCommand, UInt64) -> Void)?
    var onActivateWindow: ((UInt64) -> Void)?
    var onActivateOrMinimize: ((UInt64, pid_t?) -> Void)?
    var onCloseAllWindows: ((String) -> Void)?
    var onToggleShowDesktop: ((UInt32?) -> Void)?
    var onQuitApplication: ((pid_t) -> Void)?
    var onApplicationLaunched: ((String?) -> Void)?
    var onOwnWindowIDsChanged: ((Set<CGWindowID>) -> Void)?
    var onLockScreen: (() -> Void)?
    var onHotkeyRecordingChanged: ((Bool) -> Void)?
    var onOpenOnboarding: (() -> Void)?
    var onQuitApp: (() -> Void)?

    private let store: TaskbarStore
    private var bars: [UInt32: TaskbarPanel] = [:]
    private var autoHideSensors: [UInt32: AutoHideSensorPanel] = [:]
    private let tooltip = TaskbarTooltipPanel()
    private let flyout = TaskbarFlyoutPanel()
    private let snapPreview = SnapPreviewPanel()
    private lazy var startMenu = StartMenuPanel(store: store)
    private lazy var settingsWindow = TaskbarSettingsWindow(store: store)
    private var lastSnapshot: ServiceSnapshot?
    private var lastRenderState: TaskbarRenderState?
    private var lastOwnWindowIDs = Set<CGWindowID>()
    private var hoverShowWork: DispatchWorkItem?
    private var hoverHideWork: DispatchWorkItem?
    private var hoverGuardTimer: Timer?
    private var hoveredGroupID: String?
    private var hoveredDisplayID: UInt32?
    private var pointerInFlyout = false
    private var autoHideVisibleDisplays = Set<UInt32>()
    private var autoHideTimers: [UInt32: DispatchWorkItem] = [:]

    init(store: TaskbarStore) {
        self.store = store
        flyout.onActivateWindow = { [weak self] id in self?.onActivateWindow?(id) }
        flyout.onCloseWindow = { [weak self] id in self?.onPerformCommand?(.close, id) }
        flyout.onWindowCommand = { [weak self] cmd, id in self?.onPerformCommand?(cmd, id) }
        flyout.onHoverChanged = { [weak self] inside in
            guard let self else { return }
            self.pointerInFlyout = inside
            if inside {
                self.hoverHideWork?.cancel()
                self.hoverHideWork = nil
            } else {
                self.scheduleFlyoutHide()
            }
        }
        flyout.onContextMenu = { [weak self] window, anchor in
            self?.showSingleWindowMenu(window, anchor: anchor)
        }
        startMenu.onOpenSettings = { [weak self] in self?.openSettings() }
        startMenu.onLockScreen = { [weak self] in self?.onLockScreen?() }
        startMenu.onAppLaunched = { [weak self] bundleID in self?.onApplicationLaunched?(bundleID) }
        startMenu.onDismissed = { [weak self] in
            self?.updateStartButtonActiveState(false)
            self?.scheduleAutoHideForAll()
        }
        settingsWindow.onLockScreenNow = { [weak self] in self?.onLockScreen?() }
        settingsWindow.onHotkeyRecordingChanged = { [weak self] recording in self?.onHotkeyRecordingChanged?(recording) }
        settingsWindow.onOpenOnboarding = { [weak self] in self?.onOpenOnboarding?() }
    }

    var ownWindowIDs: Set<CGWindowID> {
        var ids = Set<CGWindowID>()
        for panel in bars.values { if let id = CGWindowID(exactly: panel.windowNumber), id > 0 { ids.insert(id) } }
        for sensor in autoHideSensors.values { if let id = CGWindowID(exactly: sensor.windowNumber), id > 0 { ids.insert(id) } }
        if let id = CGWindowID(exactly: tooltip.windowNumber), id > 0 { ids.insert(id) }
        if let id = CGWindowID(exactly: flyout.windowNumber), id > 0 { ids.insert(id) }
        if let id = CGWindowID(exactly: snapPreview.windowNumber), id > 0 { ids.insert(id) }
        ids.formUnion(startMenu.ownWindowIDs)
        return ids
    }

    func openSettings() {
        hideHoverPopups()
        startMenu.dismiss()
        settingsWindow.present()
    }

    func updateSnapPreview(_ target: WindowSnapTarget?, displays: [DisplayGeometry]) {
        snapPreview.update(target: target, displays: displays)
    }

    func configurationChanged() {
        settingsWindow.syncFromStore()
        lastRenderState = nil
        if !store.configuration.enabled {
            hideAll()
            return
        }
        if let snapshot = lastSnapshot {
            apply(snapshot)
        }
    }

    func hideAll() {
        hoverShowWork?.cancel()
        hoverHideWork?.cancel()
        hideHoverPopups()
        snapPreview.update(target: nil, displays: [])
        startMenu.dismiss()
        lastRenderState = nil
        for bar in bars.values { bar.orderOut(nil) }
        for sensor in autoHideSensors.values { sensor.orderOut(nil) }
        notifyOwnWindowIDs()
    }

    func apply(_ snapshot: ServiceSnapshot) {
        lastSnapshot = snapshot
        snapPreview.update(target: snapshot.snapPreview, displays: snapshot.displays)
        let config = store.configuration
        guard config.enabled else {
            hideAll()
            return
        }

        let windowInputs = snapshot.windows.map(\.taskbarInput)
        let plans = snapshot.displays.map { display in
            TaskbarPlanner.plan(
                displayID: display.id,
                windows: windowInputs,
                badges: snapshot.badges,
                configuration: config
            )
        }
        let nextState = TaskbarRenderState(
            displays: snapshot.displays,
            fullScreenDisplayIDs: snapshot.fullScreenDisplayIDs,
            configuration: config,
            plans: plans,
            startMenuOpen: startMenu.isVisible
        )
        if nextState == lastRenderState {
            return
        }
        lastRenderState = nextState

        let activeDisplayIDs = Set(snapshot.displays.map(\.id))
        for id in bars.keys.filter({ !activeDisplayIDs.contains($0) }) {
            bars.removeValue(forKey: id)?.close()
        }
        for id in autoHideSensors.keys.filter({ !activeDisplayIDs.contains($0) }) {
            autoHideSensors.removeValue(forKey: id)?.close()
        }

        for (display, plan) in zip(snapshot.displays, plans) {
            guard let screen = screen(for: display.id) else { continue }
            let isFullScreen = snapshot.fullScreenDisplayIDs.contains(display.id)
            let barFrameCG = TaskbarGeometry.barFrame(on: display, configuration: config)
            let barFrameCocoa = CGRect(
                x: round(screen.frame.minX + barFrameCG.minX - display.bounds.minX),
                y: round(screen.frame.maxY - (barFrameCG.minY - display.bounds.minY) - barFrameCG.height),
                width: round(barFrameCG.width),
                height: round(barFrameCG.height)
            )

            let bar = bars[display.id] ?? makeBar(displayID: display.id)
            bar.update(plan: plan, configuration: config, frame: barFrameCocoa, startMenuOpen: startMenu.isVisible)

            if isFullScreen {
                bar.orderOut(nil)
                autoHideSensors[display.id]?.orderOut(nil)
                if hoveredDisplayID == display.id { hideHoverPopups() }
                continue
            }

            if config.autoHide {
                let sensor = autoHideSensors[display.id] ?? makeSensor(displayID: display.id)
                let sensorFrame = CGRect(x: barFrameCocoa.minX, y: barFrameCocoa.minY, width: barFrameCocoa.width, height: 3)
                if sensor.frame != sensorFrame { sensor.setFrame(sensorFrame, display: false) }
                if !sensor.isVisible { sensor.orderFrontRegardless() }
                if autoHideVisibleDisplays.contains(display.id) || startMenu.isVisible || flyout.isVisible {
                    if !bar.isVisible { bar.orderFrontRegardless() }
                } else {
                    bar.orderOut(nil)
                }
            } else {
                autoHideSensors.removeValue(forKey: display.id)?.close()
                autoHideVisibleDisplays.remove(display.id)
                if !bar.isVisible { bar.orderFrontRegardless() }
            }

            // Keep an already-open flyout live-updated when window titles/states change.
            if flyout.isVisible, hoveredDisplayID == display.id, let activeFlyoutID = flyout.currentGroupID {
                if let updatedGroup = plan.groups.first(where: { $0.id == activeFlyoutID }),
                   !updatedGroup.windows.isEmpty,
                   let tileRect = bar.screenRect(forGroupID: activeFlyoutID) {
                    flyout.show(group: updatedGroup, anchorScreenRect: tileRect, barTopY: bar.frame.maxY, on: screen)
                } else {
                    flyout.hide()
                }
            }
        }
        notifyOwnWindowIDs()
    }

    private func makeBar(displayID: UInt32) -> TaskbarPanel {
        let bar = TaskbarPanel(displayID: displayID)
        bar.onStartClicked = { [weak self, weak bar] anchorRect in
            guard let self, let bar, let screen = self.screen(for: displayID) else { return }
            self.hideHoverPopups()
            self.startMenu.toggle(anchorScreenRect: anchorRect, on: screen)
            self.updateStartButtonActiveState(self.startMenu.isVisible)
            bar.updateStartActive(self.startMenu.isVisible)
            self.notifyOwnWindowIDs()
        }
        bar.onGroupLeftClick = { [weak self] group, shiftPressed, anchorRect in
            self?.handleGroupLeftClick(group: group, shiftPressed: shiftPressed, anchorRect: anchorRect, displayID: displayID)
        }
        bar.onGroupMiddleClick = { [weak self] group, anchorRect in
            self?.handleGroupMiddleClick(group: group, anchorRect: anchorRect, displayID: displayID)
        }
        bar.onGroupRightClick = { [weak self] group, anchorView in
            self?.showGroupMenu(group, anchor: anchorView)
        }
        bar.onGroupHover = { [weak self] group, inside, anchorRect in
            self?.handleGroupHover(group: group, inside: inside, anchorRect: anchorRect, displayID: displayID)
        }
        bar.onReorderPinnedToIndex = { [weak self] bundleID, targetIndex in
            self?.store.movePinnedApp(bundleID: bundleID, toIndex: targetIndex)
        }
        bar.onDragReorderStarted = { [weak self] in
            self?.hideHoverPopups()
        }
        bar.onSpringLoadActivate = { [weak self] windowID in
            self?.onActivateWindow?(windowID)
        }
        bar.onShowDesktop = { [weak self] in
            self?.hideHoverPopups()
            self?.startMenu.dismiss()
            self?.onToggleShowDesktop?(displayID)
        }
        bar.onBarHoverChanged = { [weak self] inside in
            guard let self, self.store.configuration.autoHide else { return }
            if inside {
                self.revealAutoHiddenBar(displayID: displayID)
            } else {
                self.scheduleAutoHide(displayID: displayID)
            }
        }
        bar.onBarContextMenu = { [weak self] anchor, point in
            self?.showBarContextMenu(displayID: displayID, anchor: anchor, at: point)
        }
        bars[displayID] = bar
        return bar
    }

    private func makeSensor(displayID: UInt32) -> AutoHideSensorPanel {
        let sensor = AutoHideSensorPanel()
        sensor.onEnter = { [weak self] in self?.revealAutoHiddenBar(displayID: displayID) }
        autoHideSensors[displayID] = sensor
        return sensor
    }

    private func revealAutoHiddenBar(displayID: UInt32) {
        autoHideTimers[displayID]?.cancel()
        autoHideTimers[displayID] = nil
        autoHideVisibleDisplays.insert(displayID)
        bars[displayID]?.orderFrontRegardless()
    }

    private func scheduleAutoHide(displayID: UInt32) {
        guard store.configuration.autoHide else { return }
        autoHideTimers[displayID]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.store.configuration.autoHide else { return }
            guard !self.startMenu.isVisible, !self.flyout.isVisible else { return }
            let mouse = NSEvent.mouseLocation
            if let bar = self.bars[displayID], bar.frame.contains(mouse) { return }
            self.autoHideVisibleDisplays.remove(displayID)
            self.bars[displayID]?.orderOut(nil)
        }
        autoHideTimers[displayID] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    private func scheduleAutoHideForAll() {
        for id in bars.keys { scheduleAutoHide(displayID: id) }
    }

    private func updateStartButtonActiveState(_ active: Bool) {
        for bar in bars.values { bar.updateStartActive(active) }
    }

    private func handleGroupLeftClick(group: TaskbarAppGroup, shiftPressed: Bool, anchorRect: CGRect, displayID: UInt32) {
        startMenu.dismiss()
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        switch TaskbarPlanner.decideAppClick(group: group, shiftPressed: shiftPressed) {
        case let .launch(bundleID, action):
            hideHoverPopups()
            AppRegistry.shared.launch(bundleID: bundleID, action: action)
            onApplicationLaunched?(bundleID)
        case let .activate(windowID):
            hideHoverPopups()
            onActivateOrMinimize?(windowID, frontPID)
        case let .minimize(windowID):
            hideHoverPopups()
            onActivateOrMinimize?(windowID, frontPID)
        case .toggleFlyout:
            if flyout.isVisible && flyout.currentGroupID == group.id {
                hideHoverPopups()
            } else if let screen = screen(for: displayID), let bar = bars[displayID] {
                tooltip.hide()
                hoveredGroupID = group.id
                hoveredDisplayID = displayID
                flyout.show(group: group, anchorScreenRect: anchorRect, barTopY: bar.frame.maxY, on: screen)
                ensureHoverGuardRunning()
                notifyOwnWindowIDs()
            }
        }
    }

    private func handleGroupMiddleClick(group: TaskbarAppGroup, anchorRect: CGRect, displayID: UInt32) {
        startMenu.dismiss()
        switch store.configuration.middleClickAction {
        case .newWindow:
            hideHoverPopups()
            AppRegistry.shared.launch(bundleID: group.bundleID, action: .newWindow)
            onApplicationLaunched?(group.bundleID)
        case .closeWindow:
            if group.windows.count == 1 {
                hideHoverPopups()
                onPerformCommand?(.close, group.windows[0].windowID)
            } else if group.windows.count > 1, let screen = screen(for: displayID), let bar = bars[displayID] {
                tooltip.hide()
                hoveredGroupID = group.id
                hoveredDisplayID = displayID
                flyout.show(group: group, anchorScreenRect: anchorRect, barTopY: bar.frame.maxY, on: screen)
                ensureHoverGuardRunning()
            } else if !group.bundleID.isEmpty {
                AppRegistry.shared.launch(bundleID: group.bundleID, action: .newWindow)
                onApplicationLaunched?(group.bundleID)
            }
        }
    }

    private func handleGroupHover(group: TaskbarAppGroup, inside: Bool, anchorRect: CGRect, displayID: UInt32) {
        guard !startMenu.isVisible else { return }
        if inside {
            hoverHideWork?.cancel()
            hoverHideWork = nil
            hoverShowWork?.cancel()
            hoveredGroupID = group.id
            hoveredDisplayID = displayID
            let alreadyShowing = flyout.isVisible || tooltip.isVisible
            let delay: TimeInterval = alreadyShowing ? 0.0 : 0.14
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.hoveredGroupID == group.id,
                      !self.startMenu.isVisible,
                      let screen = self.screen(for: displayID),
                      let bar = self.bars[displayID] else { return }
                if group.windows.isEmpty {
                    self.flyout.hide()
                    let name = AppRegistry.shared.displayName(forBundleID: group.bundleID, fallback: group.appName)
                    self.tooltip.show(text: name, groupID: group.id, anchorScreenRect: anchorRect, barTopY: bar.frame.maxY, on: screen)
                } else {
                    self.tooltip.hide()
                    self.flyout.show(group: group, anchorScreenRect: anchorRect, barTopY: bar.frame.maxY, on: screen)
                }
                self.ensureHoverGuardRunning()
                self.notifyOwnWindowIDs()
            }
            hoverShowWork = work
            if delay == 0 {
                work.perform()
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            }
        } else {
            hoverShowWork?.cancel()
            hoverShowWork = nil
            if hoveredGroupID == group.id { hoveredGroupID = nil }
            scheduleFlyoutHide()
        }
    }

    private func scheduleFlyoutHide() {
        hoverHideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.pointerInFlyout || self.hoveredGroupID != nil { return }
            let mouse = NSEvent.mouseLocation
            if self.flyout.isVisible && self.flyout.frame.insetBy(dx: -4, dy: -12).contains(mouse) { return }
            self.hideHoverPopups()
            self.scheduleAutoHideForAll()
        }
        hoverHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: work)
    }

    private func ensureHoverGuardRunning() {
        guard hoverGuardTimer == nil else { return }
        let timer = Timer(timeInterval: 0.15, repeats: true) { [weak self] _ in
            self?.checkHoverGuard()
        }
        hoverGuardTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func checkHoverGuard() {
        guard tooltip.isVisible || flyout.isVisible else {
            hoverGuardTimer?.invalidate()
            hoverGuardTimer = nil
            return
        }
        let mouse = NSEvent.mouseLocation
        let overFlyout = flyout.isVisible && flyout.frame.insetBy(dx: -4, dy: -12).contains(mouse)
        if overFlyout { return }
        if let displayID = hoveredDisplayID, let bar = bars[displayID], bar.frame.contains(mouse) {
            let activeID = flyout.currentGroupID ?? tooltip.currentGroupID
            if let activeID, let tileRect = bar.screenRect(forGroupID: activeID), tileRect.insetBy(dx: -3, dy: -4).contains(mouse) {
                return
            }
        }
        hoveredGroupID = nil
        pointerInFlyout = false
        hideHoverPopups()
        scheduleAutoHideForAll()
    }

    private func hideHoverPopups() {
        hoverShowWork?.cancel()
        hoverShowWork = nil
        hoverHideWork?.cancel()
        hoverHideWork = nil
        tooltip.hide()
        flyout.hide()
        hoverGuardTimer?.invalidate()
        hoverGuardTimer = nil
    }

    private func showGroupMenu(_ group: TaskbarAppGroup, anchor: NSView) {
        hideHoverPopups()
        startMenu.dismiss()
        let menu = NSMenu()
        let appName = AppRegistry.shared.displayName(forBundleID: group.bundleID, fallback: group.appName)

        if !group.windows.isEmpty {
            for window in group.windows {
                let suffix = window.minimized
                    ? L10n.t("（已最小化）", " (Minimized)")
                    : (window.appHidden ? L10n.t("（已隐藏）", " (Hidden)") : "")
                let title = String(window.title.prefix(48)) + suffix
                let item = NSMenuItem(title: title, action: #selector(MenuActionTarget.invoke(_:)), keyEquivalent: "")
                item.state = window.active ? .on : .off
                let box = MenuActionTarget { [weak self] in self?.onActivateWindow?(window.windowID) }
                item.target = box
                item.representedObject = box
                menu.addItem(item)
            }
            menu.addItem(.separator())
        }

        if !group.bundleID.isEmpty {
            menu.addItem(makeMenuItem(title: group.isRunning ? L10n.t("新建窗口", "New Window") : L10n.t("打开 \(appName)", "Open \(appName)")) {
                AppRegistry.shared.launch(bundleID: group.bundleID, action: group.isRunning ? .newWindow : group.launchAction)
                self.onApplicationLaunched?(group.bundleID)
            })
        }

        if let single = group.windows.first, group.windows.count == 1 {
            if single.canMinimize && !single.minimized {
                menu.addItem(makeMenuItem(title: L10n.t("最小化", "Minimize")) { [weak self] in
                    self?.onPerformCommand?(.minimize, single.windowID)
                })
            }
            if single.canResize && !single.minimized {
                menu.addItem(makeMenuItem(title: single.restore ? L10n.t("还原大小", "Restore Size") : L10n.t("最大化", "Maximize")) { [weak self] in
                    self?.onPerformCommand?(single.restore ? .restore : .maximize, single.windowID)
                })
            }
        }

        if !group.bundleID.isEmpty {
            menu.addItem(makeMenuItem(title: group.pinned ? L10n.t("从任务栏取消固定", "Unpin from Taskbar") : L10n.t("固定到任务栏", "Pin to Taskbar")) { [weak self] in
                self?.store.togglePin(bundleID: group.bundleID)
            })
            let inStart = store.isStartPinned(group.bundleID)
            menu.addItem(makeMenuItem(title: inStart ? L10n.t("从“开始”屏幕取消固定", "Unpin from Launcher") : L10n.t("固定到“开始”屏幕", "Pin to Launcher")) { [weak self] in
                self?.store.toggleStartPin(bundleID: group.bundleID)
            })
            if group.pinned {
                let pins = store.configuration.pinnedApps
                if let idx = pins.firstIndex(where: { $0.bundleID.lowercased() == group.bundleID.lowercased() }) {
                    if idx > 0 {
                        menu.addItem(makeMenuItem(title: L10n.t("向左移动", "Move Left")) { [weak self] in
                            self?.store.movePinnedApp(bundleID: group.bundleID, by: -1)
                        })
                    }
                    if idx < pins.count - 1 {
                        menu.addItem(makeMenuItem(title: L10n.t("向右移动", "Move Right")) { [weak self] in
                            self?.store.movePinnedApp(bundleID: group.bundleID, by: 1)
                        })
                    }
                }
            }
        }

        if group.isRunning {
            menu.addItem(.separator())
            if group.windows.count == 1, let only = group.windows.first, only.canClose {
                menu.addItem(makeMenuItem(title: L10n.t("关闭窗口", "Close Window")) { [weak self] in
                    self?.onPerformCommand?(.close, only.windowID)
                })
            } else if group.windows.count > 1 {
                menu.addItem(makeMenuItem(title: L10n.t("关闭全部窗口 (\(group.windows.count))", "Close All Windows (\(group.windows.count))")) { [weak self] in
                    self?.onCloseAllWindows?(group.bundleID)
                })
            }
            if let pid = group.windows.first?.pid {
                menu.addItem(makeMenuItem(title: L10n.t("退出 \(appName)", "Quit \(appName)")) { [weak self] in
                    self?.onQuitApplication?(pid)
                })
            }
        }

        popUpAbove(menu, anchor: anchor, x: 0)
    }

    private func showSingleWindowMenu(_ window: TaskbarWindowSummary, anchor: NSView) {
        let menu = NSMenu()
        menu.addItem(makeMenuItem(title: window.minimized ? L10n.t("还原窗口", "Restore Window") : L10n.t("切换至此窗口", "Switch to Window")) { [weak self] in
            self?.flyout.hide()
            self?.onActivateWindow?(window.windowID)
        })
        if window.canMinimize && !window.minimized {
            menu.addItem(makeMenuItem(title: L10n.t("最小化", "Minimize")) { [weak self] in
                self?.flyout.hide()
                self?.onPerformCommand?(.minimize, window.windowID)
            })
        }
        if window.canResize && !window.minimized {
            menu.addItem(makeMenuItem(title: window.restore ? L10n.t("还原大小", "Restore Size") : L10n.t("最大化", "Maximize")) { [weak self] in
                self?.onPerformCommand?(window.restore ? .restore : .maximize, window.windowID)
            })
        }
        if window.canClose {
            menu.addItem(.separator())
            menu.addItem(makeMenuItem(title: L10n.t("关闭窗口", "Close Window")) { [weak self] in
                self?.onPerformCommand?(.close, window.windowID)
            })
        }
        popUpAbove(menu, anchor: anchor, x: 8)
    }

    private func showBarContextMenu(displayID: UInt32, anchor: NSView, at point: NSPoint) {
        hideHoverPopups()
        startMenu.dismiss()
        let config = store.configuration
        let menu = NSMenu()
        menu.addItem(makeMenuItem(title: L10n.t("显示桌面", "Show Desktop")) { [weak self] in
            self?.onToggleShowDesktop?(displayID)
        })
        menu.addItem(.separator())

        let autoHideItem = makeMenuItem(title: L10n.t("自动隐藏任务栏", "Auto-Hide Taskbar")) { [weak self] in
            self?.store.update { $0.autoHide.toggle() }
        }
        autoHideItem.state = config.autoHide ? .on : .off
        menu.addItem(autoHideItem)

        let clockItem = makeMenuItem(title: L10n.t("右侧显示时间日期", "Show Clock & Date")) { [weak self] in
            self?.store.update { $0.showClock.toggle() }
        }
        clockItem.state = config.showClock ? .on : .off
        menu.addItem(clockItem)

        let secondsItem = makeMenuItem(title: L10n.t("时间显示秒", "Show Seconds in Clock")) { [weak self] in
            self?.store.update { $0.showClockSeconds.toggle() }
        }
        secondsItem.state = config.showClockSeconds ? .on : .off
        secondsItem.isEnabled = config.showClock
        menu.addItem(secondsItem)

        let controlsItem = makeMenuItem(title: L10n.t("显示右上角窗口控制按钮", "Show Top-Right Window Controls")) { [weak self] in
            self?.store.update { $0.showWindowControls.toggle() }
        }
        controlsItem.state = config.showWindowControls ? .on : .off
        menu.addItem(controlsItem)

        menu.addItem(.separator())
        menu.addItem(makeMenuItem(title: L10n.t("Ledge 设置...", "Ledge Settings...")) { [weak self] in
            self?.openSettings()
        })
        menu.addItem(.separator())
        menu.addItem(makeMenuItem(title: L10n.t("退出 Ledge", "Quit Ledge")) { [weak self] in
            self?.onQuitApp?()
        })
        popUpAbove(menu, anchor: anchor, x: point.x)
    }

    private func popUpAbove(_ menu: NSMenu, anchor: NSView, x: CGFloat) {
        menu.update()
        let menuSize = menu.size
        guard let win = anchor.window else {
            let y = anchor.bounds.height + 6 + menuSize.height
            menu.popUp(positioning: nil, at: NSPoint(x: x, y: y), in: anchor)
            return
        }
        let anchorScreen = win.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let screenFrame = (win.screen ?? NSScreen.main)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let rawX = anchorScreen.minX + x
        let screenX = min(max(rawX, screenFrame.minX + 8), max(screenFrame.minX + 8, screenFrame.maxX - menuSize.width - 8))
        let topY = min(anchorScreen.maxY + 8 + menuSize.height, screenFrame.maxY - 8)
        menu.popUp(positioning: nil, at: NSPoint(x: round(screenX), y: round(topY)), in: nil)
    }

    private func makeMenuItem(title: String, action: @escaping () -> Void) -> NSMenuItem {
        let box = MenuActionTarget(action)
        let item = NSMenuItem(title: title, action: #selector(MenuActionTarget.invoke(_:)), keyEquivalent: "")
        item.target = box
        item.representedObject = box
        return item
    }

    private func screen(for displayID: UInt32) -> NSScreen? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        }
    }

    private func notifyOwnWindowIDs() {
        let current = ownWindowIDs
        guard current != lastOwnWindowIDs else { return }
        lastOwnWindowIDs = current
        onOwnWindowIDsChanged?(current)
    }
}

private final class MenuActionTarget: NSObject {
    private let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @objc func invoke(_ sender: Any?) { handler() }
}

final class TaskbarPanel: NSPanel {
    let displayID: UInt32
    var onStartClicked: ((CGRect) -> Void)?
    var onGroupLeftClick: ((TaskbarAppGroup, Bool, CGRect) -> Void)?
    var onGroupMiddleClick: ((TaskbarAppGroup, CGRect) -> Void)?
    var onGroupRightClick: ((TaskbarAppGroup, NSView) -> Void)?
    var onGroupHover: ((TaskbarAppGroup, Bool, CGRect) -> Void)?
    var onReorderPinnedToIndex: ((String, Int) -> Void)?
    var onDragReorderStarted: (() -> Void)?
    var onSpringLoadActivate: ((UInt64) -> Void)?
    var onShowDesktop: (() -> Void)?
    var onBarHoverChanged: ((Bool) -> Void)?
    var onBarContextMenu: ((NSView, NSPoint) -> Void)?

    private let effectView = NSVisualEffectView()
    private let surfaceTint = NSView()
    private let topHairline = NSView()
    private let hostView = BarHostView()
    private let dockScrollView = NSScrollView()
    private let dockRow = NSStackView()
    private let startButton = LauncherTileView()
    private let rightTray = NSStackView()
    private let clockView = TaskbarClockView()
    private let showDesktopSliver = ShowDesktopSliverView()

    private struct PinnedReorderSession {
        let bundleID: String
        let startIndex: Int
        var currentIndex: Int
        let startWindowX: CGFloat
        let pinnedTiles: [TaskbarAppTileView]
        let pitch: CGFloat
    }

    private var tileViewsByID: [String: TaskbarAppTileView] = [:]
    private var orderedGroupIDs: [String] = []
    private var currentConfig = TaskbarConfiguration()
    private var currentLayout = TaskbarTileLayout(tileWidth: 42, tileHeight: 38, iconSize: 32, spacing: 3, scrollable: false)
    private var reorderSession: PinnedReorderSession?
    private var dockLeadingConstraint: NSLayoutConstraint?
    private var dockWidthConstraint: NSLayoutConstraint?
    private var dockRowWidthConstraint: NSLayoutConstraint?

    init(displayID: UInt32) {
        self.displayID = displayID
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 1200, height: 44),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .statusBar
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        title = "Ledge Taskbar \(displayID)"
        setAccessibilityTitle("Ledge Taskbar")
        buildUI()
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func updateStartActive(_ active: Bool) {
        startButton.setActive(active)
    }

    func screenRect(forGroupID id: String) -> CGRect? {
        guard let tile = tileViewsByID[id] else { return nil }
        return convertToScreen(tile.visualCardRectInWindow())
    }

    func update(plan: TaskbarDisplayPlan, configuration: TaskbarConfiguration, frame targetFrame: CGRect, startMenuOpen: Bool) {
        if reorderSession != nil { return }
        currentConfig = configuration
        if frame != targetFrame { setFrame(targetFrame, display: true) }

        clockView.configure(visible: configuration.showClock, showSeconds: configuration.showClockSeconds)
        showDesktopSliver.isHidden = !configuration.showDesktopCorner

        let clockWidth: CGFloat = configuration.showClock ? (configuration.showClockSeconds ? 112 : 94) : 0
        let rightReserve: CGFloat = clockWidth + (configuration.showDesktopCorner ? 16 : 0) + 16
        let leftReserve: CGFloat = 6
        let maxDockWidth = max(targetFrame.width - leftReserve - rightReserve, 120)
        let barHeight = targetFrame.height

        let totalTiles = plan.groups.count + (configuration.showStartButton ? 1 : 0)
        let layout = TaskbarGeometry.tileLayout(count: totalTiles, availableWidth: maxDockWidth, barHeight: barHeight)
        currentLayout = layout

        // Zero inter-tile gaps: each tile absorbs half the spacing + full bar height so Fitts's Law edge/corner clicks never miss.
        dockRow.spacing = 0
        dockLeadingConstraint?.constant = configuration.showStartButton ? 0 : leftReserve
        startButton.isHidden = !configuration.showStartButton
        startButton.setLayout(layout, barHeight: barHeight, leftEdgePadding: leftReserve)
        startButton.setActive(startMenuOpen)

        let newIDs = plan.groups.map(\.id)
        let needsRebuild = newIDs != orderedGroupIDs

        if needsRebuild {
            let keepSet = Set(newIDs)
            for (id, existing) in tileViewsByID where !keepSet.contains(id) {
                dockRow.removeArrangedSubview(existing)
                existing.removeFromSuperview()
                tileViewsByID.removeValue(forKey: id)
            }
            for (index, group) in plan.groups.enumerated() {
                let tile: TaskbarAppTileView
                if let existing = tileViewsByID[group.id] {
                    tile = existing
                } else {
                    tile = makeTile(for: group)
                    tileViewsByID[group.id] = tile
                }
                tile.update(group: group, layout: layout, barHeight: barHeight)
                let desiredIndex = index + 1
                let currentViews = dockRow.arrangedSubviews
                if desiredIndex < currentViews.count && currentViews[desiredIndex] === tile {
                    continue
                }
                if tile.superview === dockRow {
                    dockRow.removeArrangedSubview(tile)
                }
                dockRow.insertArrangedSubview(tile, at: min(desiredIndex, dockRow.arrangedSubviews.count))
            }
            orderedGroupIDs = newIDs
        } else {
            for group in plan.groups {
                tileViewsByID[group.id]?.update(group: group, layout: layout, barHeight: barHeight)
            }
        }

        let startExtra: CGFloat = configuration.showStartButton ? leftReserve : 0
        let contentWidth = startExtra + CGFloat(totalTiles) * (layout.tileWidth + layout.spacing)
        let extraMultiWidth = CGFloat(plan.groups.filter(\.hasMultipleWindows).count) * 3
        let totalContentWidth = contentWidth + extraMultiWidth
        let maxVisibleDockWidth = maxDockWidth + startExtra
        let fittedWidth = min(totalContentWidth, maxVisibleDockWidth)
        dockRowWidthConstraint?.constant = max(totalContentWidth, fittedWidth)
        dockWidthConstraint?.constant = max(fittedWidth, layout.tileWidth + startExtra)
        updateBarAppearance()
    }

    private func buildUI() {
        effectView.material = .hudWindow
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.autoresizingMask = [.width, .height]
        effectView.frame = CGRect(x: 0, y: 0, width: 1200, height: 40)

        surfaceTint.wantsLayer = true
        surfaceTint.autoresizingMask = [.width, .height]
        surfaceTint.frame = effectView.bounds

        topHairline.wantsLayer = true
        topHairline.translatesAutoresizingMaskIntoConstraints = false

        hostView.autoresizingMask = [.width, .height]
        hostView.frame = effectView.bounds
        hostView.onHoverChanged = { [weak self] inside in self?.onBarHoverChanged?(inside) }
        hostView.onAppearanceChanged = { [weak self] in self?.updateBarAppearance() }
        hostView.onRightClick = { [weak self, weak hostView] point in
            guard let self, let hostView else { return }
            self.onBarContextMenu?(hostView, point)
        }
        hostView.leftEdgeFallbackTarget = { [weak self] in
            guard let self else { return nil }
            if !self.startButton.isHidden { return self.startButton }
            return self.dockRow.arrangedSubviews.first(where: { !$0.isHidden })
        }

        startButton.onClick = { [weak self, weak startButton] in
            guard let self, let startButton else { return }
            self.onStartClicked?(self.convertToScreen(startButton.visualCardRectInWindow()))
        }

        dockRow.orientation = .horizontal
        dockRow.alignment = .top
        dockRow.spacing = 0
        dockRow.addArrangedSubview(startButton)
        dockRow.translatesAutoresizingMaskIntoConstraints = false

        dockScrollView.drawsBackground = false
        dockScrollView.borderType = .noBorder
        dockScrollView.hasHorizontalScroller = false
        dockScrollView.hasVerticalScroller = false
        dockScrollView.documentView = dockRow
        dockScrollView.translatesAutoresizingMaskIntoConstraints = false
        let rowWidth = dockRow.widthAnchor.constraint(greaterThanOrEqualToConstant: 40)
        dockRowWidthConstraint = rowWidth
        NSLayoutConstraint.activate([
            dockRow.leadingAnchor.constraint(equalTo: dockScrollView.contentView.leadingAnchor),
            dockRow.topAnchor.constraint(equalTo: dockScrollView.contentView.topAnchor),
            dockRow.bottomAnchor.constraint(equalTo: dockScrollView.contentView.bottomAnchor),
            dockRow.heightAnchor.constraint(equalTo: dockScrollView.contentView.heightAnchor),
            rowWidth
        ])

        showDesktopSliver.onClick = { [weak self] in self?.onShowDesktop?() }

        rightTray.orientation = .horizontal
        rightTray.alignment = .centerY
        rightTray.spacing = 4
        rightTray.addArrangedSubview(clockView)
        rightTray.addArrangedSubview(showDesktopSliver)
        rightTray.translatesAutoresizingMaskIntoConstraints = false

        hostView.addSubview(topHairline)
        hostView.addSubview(dockScrollView)
        hostView.addSubview(rightTray)

        effectView.addSubview(surfaceTint)
        effectView.addSubview(hostView)
        contentView = effectView

        let leading = dockScrollView.leadingAnchor.constraint(equalTo: hostView.leadingAnchor, constant: 0)
        let width = dockScrollView.widthAnchor.constraint(equalToConstant: 400)
        dockLeadingConstraint = leading
        dockWidthConstraint = width

        NSLayoutConstraint.activate([
            topHairline.topAnchor.constraint(equalTo: hostView.topAnchor),
            topHairline.leadingAnchor.constraint(equalTo: hostView.leadingAnchor),
            topHairline.trailingAnchor.constraint(equalTo: hostView.trailingAnchor),
            topHairline.heightAnchor.constraint(equalToConstant: 1),

            leading,
            dockScrollView.topAnchor.constraint(equalTo: hostView.topAnchor),
            dockScrollView.bottomAnchor.constraint(equalTo: hostView.bottomAnchor),
            width,

            rightTray.trailingAnchor.constraint(equalTo: hostView.trailingAnchor),
            rightTray.topAnchor.constraint(equalTo: hostView.topAnchor),
            rightTray.bottomAnchor.constraint(equalTo: hostView.bottomAnchor),
            showDesktopSliver.heightAnchor.constraint(equalTo: rightTray.heightAnchor)
        ])
        updateBarAppearance()
    }

    private func makeTile(for initialGroup: TaskbarAppGroup) -> TaskbarAppTileView {
        let tile = TaskbarAppTileView(group: initialGroup)
        tile.onLeftClick = { [weak self, weak tile] group, shiftPressed in
            guard let self, let tile else { return }
            self.onGroupLeftClick?(group, shiftPressed, self.convertToScreen(tile.visualCardRectInWindow()))
        }
        tile.onMiddleClick = { [weak self, weak tile] group in
            guard let self, let tile else { return }
            self.onGroupMiddleClick?(group, self.convertToScreen(tile.visualCardRectInWindow()))
        }
        tile.onRightClick = { [weak self, weak tile] group in
            guard let self, let tile else { return }
            self.onGroupRightClick?(group, tile)
        }
        tile.onHover = { [weak self, weak tile] group, inside in
            guard let self, let tile else { return }
            self.onGroupHover?(group, inside, self.convertToScreen(tile.visualCardRectInWindow()))
        }
        tile.onBeginDragReorder = { [weak self, weak tile] bundleID, windowX in
            guard let self, let tile else { return }
            self.beginPinnedReorder(bundleID: bundleID, draggedTile: tile, startWindowX: windowX)
        }
        tile.onUpdateDragReorder = { [weak self] windowX in
            self?.updatePinnedReorder(windowX: windowX)
        }
        tile.onEndDragReorder = { [weak self] commit in
            self?.endPinnedReorder(commit: commit)
        }
        tile.onSpringLoadActivate = { [weak self] windowID in
            self?.onSpringLoadActivate?(windowID)
        }
        return tile
    }

    private func beginPinnedReorder(bundleID: String, draggedTile: TaskbarAppTileView, startWindowX: CGFloat) {
        let pinnedTiles = dockRow.arrangedSubviews.compactMap { $0 as? TaskbarAppTileView }.filter(\.isPinnedGroup)
        guard pinnedTiles.count > 1,
              let startIndex = pinnedTiles.firstIndex(where: { $0 === draggedTile }) else { return }
        onDragReorderStarted?()
        let pitch = currentLayout.tileWidth + currentLayout.spacing
        reorderSession = PinnedReorderSession(
            bundleID: bundleID,
            startIndex: startIndex,
            currentIndex: startIndex,
            startWindowX: startWindowX,
            pinnedTiles: pinnedTiles,
            pitch: pitch
        )
        draggedTile.layer?.zPosition = 50
        draggedTile.setDraggingElevated(true)
    }

    private func updatePinnedReorder(windowX: CGFloat) {
        guard var session = reorderSession else { return }
        let count = session.pinnedTiles.count
        let minDX = -CGFloat(session.startIndex) * session.pitch
        let maxDX = CGFloat(count - 1 - session.startIndex) * session.pitch
        let dx = min(max(windowX - session.startWindowX, minDX), maxDX)

        let dragged = session.pinnedTiles[session.startIndex]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let cx = dragged.bounds.midX
        let cy = dragged.bounds.midY
        var t = CATransform3DIdentity
        t = CATransform3DTranslate(t, dx + cx, cy, 0)
        t = CATransform3DScale(t, 1.07, 1.07, 1)
        t = CATransform3DTranslate(t, -cx, -cy, 0)
        dragged.layer?.transform = t
        CATransaction.commit()

        let offsetSlots = Int(round(dx / session.pitch))
        let targetIndex = min(max(session.startIndex + offsetSlots, 0), count - 1)
        if targetIndex != session.currentIndex {
            session.currentIndex = targetIndex
            reorderSession = session
            animateNeighborSlots(session: session)
        }
    }

    private func animateNeighborSlots(session: PinnedReorderSession) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.18)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        for (idx, tile) in session.pinnedTiles.enumerated() where idx != session.startIndex {
            var shift: CGFloat = 0
            if session.currentIndex > session.startIndex, idx > session.startIndex, idx <= session.currentIndex {
                shift = -session.pitch
            } else if session.currentIndex < session.startIndex, idx >= session.currentIndex, idx < session.startIndex {
                shift = session.pitch
            }
            tile.layer?.transform = CATransform3DMakeTranslation(shift, 0, 0)
        }
        CATransaction.commit()
    }

    private func endPinnedReorder(commit: Bool) {
        guard let session = reorderSession else { return }
        let dragged = session.pinnedTiles[session.startIndex]
        let finalIndex = commit ? session.currentIndex : session.startIndex
        let settleDX = CGFloat(finalIndex - session.startIndex) * session.pitch

        dragged.setDraggingElevated(false)
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.14)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        CATransaction.setCompletionBlock { [weak self] in
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for tile in session.pinnedTiles {
                tile.layer?.transform = CATransform3DIdentity
                tile.layer?.zPosition = 0
            }
            CATransaction.commit()
            self?.reorderSession = nil
            if commit && finalIndex != session.startIndex {
                self?.onReorderPinnedToIndex?(session.bundleID, finalIndex)
            }
        }
        dragged.layer?.transform = CATransform3DMakeTranslation(settleDX, 0, 0)
        if !commit {
            for (idx, tile) in session.pinnedTiles.enumerated() where idx != session.startIndex {
                tile.layer?.transform = CATransform3DIdentity
            }
        }
        CATransaction.commit()
    }

    private func updateBarAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            surfaceTint.layer?.backgroundColor = (isDark
                ? NSColor(white: 0.10, alpha: 0.42)
                : NSColor(white: 0.96, alpha: 0.48)).cgColor
            topHairline.layer?.backgroundColor = (isDark
                ? NSColor.white.withAlphaComponent(0.06)
                : NSColor.black.withAlphaComponent(0.07)).cgColor
        }
    }
}

private final class AutoHideSensorPanel: NSPanel {
    var onEnter: (() -> Void)?

    init() {
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 1200, height: 3),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        let host = BarHostView(frame: CGRect(x: 0, y: 0, width: 1200, height: 3))
        host.autoresizingMask = [.width, .height]
        host.onHoverChanged = { [weak self] inside in if inside { self?.onEnter?() } }
        contentView = host
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class BarHostView: NSView {
    var onHoverChanged: ((Bool) -> Void)?
    var onRightClick: ((NSPoint) -> Void)?
    var onAppearanceChanged: (() -> Void)?
    var leftEdgeFallbackTarget: (() -> NSView?)?
    private var area: NSTrackingArea?

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.insetBy(dx: -1, dy: -1).contains(local) else { return nil }
        let hit = super.hitTest(point)
        if hit === self, local.x <= 8, let target = leftEdgeFallbackTarget?() {
            return target
        }
        return hit
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let next = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        area = next
        addTrackingArea(next)
    }

    override func mouseEntered(with event: NSEvent) { onHoverChanged?(true) }
    override func mouseExited(with event: NSEvent) { onHoverChanged?(false) }
    override func rightMouseDown(with event: NSEvent) {
        onRightClick?(convert(event.locationInWindow, from: nil))
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChanged?()
    }
}

private final class LauncherTileView: NSView {
    var onClick: (() -> Void)?
    private let cardSurface = NSView()
    private let glyphView = AppLauncherGlyphView()
    private var widthConstraint: NSLayoutConstraint?
    private var heightConstraint: NSLayoutConstraint?
    private var cardLeadingConstraint: NSLayoutConstraint?
    private var cardTrailingConstraint: NSLayoutConstraint?
    private var cardTopConstraint: NSLayoutConstraint?
    private var cardBottomConstraint: NSLayoutConstraint?
    private var glyphWidthConstraint: NSLayoutConstraint?
    private var glyphHeightConstraint: NSLayoutConstraint?
    private var area: NSTrackingArea?
    private var hovered = false
    private var pressed = false
    private var active = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        toolTip = L10n.t("应用启动器", "App Launcher")
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(L10n.t("应用启动器", "App Launcher"))

        cardSurface.wantsLayer = true
        cardSurface.layer?.cornerRadius = 7
        cardSurface.layer?.borderWidth = 0
        cardSurface.translatesAutoresizingMaskIntoConstraints = false

        glyphView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(cardSurface)
        cardSurface.addSubview(glyphView)
        let w = widthAnchor.constraint(equalToConstant: 50)
        let h = heightAnchor.constraint(equalToConstant: 44)
        let cl = cardSurface.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6)
        let cr = cardSurface.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2)
        let ct = cardSurface.topAnchor.constraint(equalTo: topAnchor, constant: 3)
        let cb = cardSurface.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3)
        let gw = glyphView.widthAnchor.constraint(equalToConstant: 26)
        let gh = glyphView.heightAnchor.constraint(equalToConstant: 26)
        widthConstraint = w
        heightConstraint = h
        cardLeadingConstraint = cl
        cardTrailingConstraint = cr
        cardTopConstraint = ct
        cardBottomConstraint = cb
        glyphWidthConstraint = gw
        glyphHeightConstraint = gh
        NSLayoutConstraint.activate([
            w, h,
            cl, cr, ct, cb,
            glyphView.centerXAnchor.constraint(equalTo: cardSurface.centerXAnchor),
            glyphView.centerYAnchor.constraint(equalTo: cardSurface.centerYAnchor, constant: 1),
            gw, gh
        ])
        updateStyle()
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { bounds.contains(convert(point, from: superview)) ? self : nil }

    func visualCardRectInWindow() -> CGRect {
        cardSurface.convert(cardSurface.bounds, to: nil)
    }

    func setLayout(_ layout: TaskbarTileLayout, barHeight: CGFloat, leftEdgePadding: CGFloat) {
        let rightGap = layout.spacing - floor(layout.spacing / 2)
        let vInset = max(2, floor((barHeight - layout.tileHeight) / 2))
        widthConstraint?.constant = leftEdgePadding + layout.tileWidth + rightGap
        heightConstraint?.constant = barHeight
        cardLeadingConstraint?.constant = leftEdgePadding
        cardTrailingConstraint?.constant = -rightGap
        cardTopConstraint?.constant = vInset
        cardBottomConstraint?.constant = -vInset
        let glyphDim = min(max(round(layout.iconSize * 0.82), 20), 30)
        glyphWidthConstraint?.constant = glyphDim
        glyphHeightConstraint?.constant = glyphDim
    }

    func setActive(_ active: Bool) {
        self.active = active
        updateStyle()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let next = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        area = next
        addTrackingArea(next)
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; updateStyle() }
    override func mouseExited(with event: NSEvent) { hovered = false; pressed = false; animateGlyph(scale: 1); updateStyle() }

    override func mouseDown(with event: NSEvent) {
        pressed = true
        animateGlyph(scale: 0.86)
        updateStyle()
    }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.insetBy(dx: -1, dy: -1).contains(convert(event.locationInWindow, from: nil))
        pressed = false
        animateGlyph(scale: 1.0)
        updateStyle()
        if inside { onClick?() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        glyphView.needsDisplay = true
        updateStyle()
    }

    private func animateGlyph(scale: CGFloat) {
        glyphView.wantsLayer = true
        guard let layer = glyphView.layer else { return }
        let cx = glyphView.bounds.midX
        let cy = glyphView.bounds.midY
        var t = CATransform3DIdentity
        t = CATransform3DTranslate(t, cx, cy, 0)
        t = CATransform3DScale(t, scale, scale, 1)
        t = CATransform3DTranslate(t, -cx, -cy, 0)
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.11)
        layer.transform = t
        CATransaction.commit()
    }

    private func updateStyle() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let tint = isDark ? NSColor.white : NSColor.black
            if active {
                cardSurface.layer?.backgroundColor = tint.withAlphaComponent(0.11).cgColor
                cardSurface.layer?.borderColor = tint.withAlphaComponent(0.06).cgColor
            } else if pressed {
                cardSurface.layer?.backgroundColor = tint.withAlphaComponent(0.12).cgColor
                cardSurface.layer?.borderColor = NSColor.clear.cgColor
            } else if hovered {
                cardSurface.layer?.backgroundColor = tint.withAlphaComponent(0.07).cgColor
                cardSurface.layer?.borderColor = NSColor.clear.cgColor
            } else {
                cardSurface.layer?.backgroundColor = NSColor.clear.cgColor
                cardSurface.layer?.borderColor = NSColor.clear.cgColor
            }
        }
    }
}

private final class AppLauncherGlyphView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let side = min(bounds.width, bounds.height)
        let squircleRect = CGRect(
            x: (bounds.width - side) / 2,
            y: (bounds.height - side) / 2,
            width: side,
            height: side
        ).insetBy(dx: 0.5, dy: 0.5)
        let corner = side * 0.24
        let bgPath = NSBezierPath(roundedRect: squircleRect, xRadius: corner, yRadius: corner)
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let topColor = isDark
            ? NSColor(calibratedWhite: 0.30, alpha: 0.96)
            : NSColor(calibratedWhite: 0.96, alpha: 0.96)
        let bottomColor = isDark
            ? NSColor(calibratedWhite: 0.18, alpha: 0.96)
            : NSColor(calibratedWhite: 0.84, alpha: 0.96)
        NSGradient(starting: topColor, ending: bottomColor)?.draw(in: bgPath, angle: -90)

        let rimColor = isDark
            ? NSColor.white.withAlphaComponent(0.14)
            : NSColor.black.withAlphaComponent(0.12)
        rimColor.setStroke()
        bgPath.lineWidth = 0.8
        bgPath.stroke()

        let inset = side * 0.22
        let gridSpan = side - inset * 2
        let gap = max(side * 0.07, 1.6)
        let dot = (gridSpan - gap * 2) / 3
        let dotRadius = max(dot * 0.32, 1.0)
        let dotColor = isDark
            ? NSColor.white.withAlphaComponent(0.92)
            : NSColor(calibratedWhite: 0.18, alpha: 0.90)
        dotColor.setFill()
        for row in 0..<3 {
            for col in 0..<3 {
                let x = squircleRect.minX + inset - 0.5 + CGFloat(col) * (dot + gap)
                let y = squircleRect.minY + inset - 0.5 + CGFloat(row) * (dot + gap)
                NSBezierPath(roundedRect: CGRect(x: x, y: y, width: dot, height: dot), xRadius: dotRadius, yRadius: dotRadius).fill()
            }
        }
    }
}

private final class TaskbarAppTileView: NSView {
    var onLeftClick: ((TaskbarAppGroup, Bool) -> Void)?
    var onMiddleClick: ((TaskbarAppGroup) -> Void)?
    var onRightClick: ((TaskbarAppGroup) -> Void)?
    var onHover: ((TaskbarAppGroup, Bool) -> Void)?
    var onBeginDragReorder: ((String, CGFloat) -> Void)?
    var onUpdateDragReorder: ((CGFloat) -> Void)?
    var onEndDragReorder: ((Bool) -> Void)?
    var onSpringLoadActivate: ((UInt64) -> Void)?
    var isPinnedGroup: Bool { group.pinned && !group.bundleID.isEmpty }

    private var group: TaskbarAppGroup
    private var lastRenderedGroup: TaskbarAppGroup?
    private var lastRenderedLayout: TaskbarTileLayout?
    private var lastRenderedBarHeight: CGFloat = 0
    private var lastIconKey = ""
    private let multiWindowBackPlate = NSView()
    private let cardSurface = NSView()
    private let iconView = NSImageView()
    private let indicatorPill = NSView()
    private let badgePill = NSView()
    private let badgeLabel = NSTextField(labelWithString: "")

    private var widthConstraint: NSLayoutConstraint?
    private var heightConstraint: NSLayoutConstraint?
    private var cardLeadingConstraint: NSLayoutConstraint?
    private var cardTrailingConstraint: NSLayoutConstraint?
    private var cardTopConstraint: NSLayoutConstraint?
    private var cardBottomConstraint: NSLayoutConstraint?
    private var backLeadingConstraint: NSLayoutConstraint?
    private var backTrailingConstraint: NSLayoutConstraint?
    private var backTopConstraint: NSLayoutConstraint?
    private var backBottomConstraint: NSLayoutConstraint?
    private var iconWidthConstraint: NSLayoutConstraint?
    private var iconHeightConstraint: NSLayoutConstraint?
    private var pillWidthConstraint: NSLayoutConstraint?
    private var area: NSTrackingArea?
    private var hovered = false
    private var pressed = false
    private var dragStartX: CGFloat?
    private var didDragReorder = false
    private var springLoadWork: DispatchWorkItem?

    init(group: TaskbarAppGroup) {
        self.group = group
        super.init(frame: CGRect(x: 0, y: 0, width: 40, height: 40))
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        registerForDraggedTypes([.fileURL, .URL, .string])

        multiWindowBackPlate.wantsLayer = true
        multiWindowBackPlate.layer?.cornerRadius = 7
        multiWindowBackPlate.layer?.borderWidth = 0
        multiWindowBackPlate.translatesAutoresizingMaskIntoConstraints = false
        multiWindowBackPlate.isHidden = true

        cardSurface.wantsLayer = true
        cardSurface.layer?.cornerRadius = 7
        cardSurface.layer?.borderWidth = 0
        cardSurface.translatesAutoresizingMaskIntoConstraints = false

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false

        indicatorPill.wantsLayer = true
        indicatorPill.layer?.cornerRadius = 1.5
        indicatorPill.translatesAutoresizingMaskIntoConstraints = false

        badgePill.wantsLayer = true
        badgePill.layer?.cornerRadius = 6.5
        badgePill.layer?.backgroundColor = NSColor.systemRed.cgColor
        badgePill.layer?.borderWidth = 1
        badgePill.layer?.borderColor = NSColor.windowBackgroundColor.withAlphaComponent(0.75).cgColor
        badgePill.translatesAutoresizingMaskIntoConstraints = false
        badgePill.isHidden = true

        badgeLabel.font = .systemFont(ofSize: 8.5, weight: .bold)
        badgeLabel.textColor = .white
        badgeLabel.alignment = .center
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgePill.addSubview(badgeLabel)

        addSubview(multiWindowBackPlate)
        addSubview(cardSurface)
        cardSurface.addSubview(iconView)
        cardSurface.addSubview(indicatorPill)
        cardSurface.addSubview(badgePill)

        let w = widthAnchor.constraint(equalToConstant: 45)
        let h = heightAnchor.constraint(equalToConstant: 44)
        let cl = cardSurface.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1)
        let cr = cardSurface.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2)
        let ct = cardSurface.topAnchor.constraint(equalTo: topAnchor, constant: 3)
        let cb = cardSurface.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3)
        let bl = multiWindowBackPlate.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4)
        let br = multiWindowBackPlate.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2)
        let bt = multiWindowBackPlate.topAnchor.constraint(equalTo: topAnchor, constant: 5)
        let bb = multiWindowBackPlate.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5)
        let iw = iconView.widthAnchor.constraint(equalToConstant: 32)
        let ih = iconView.heightAnchor.constraint(equalToConstant: 32)
        let pw = indicatorPill.widthAnchor.constraint(equalToConstant: 8)
        widthConstraint = w
        heightConstraint = h
        cardLeadingConstraint = cl
        cardTrailingConstraint = cr
        cardTopConstraint = ct
        cardBottomConstraint = cb
        backLeadingConstraint = bl
        backTrailingConstraint = br
        backTopConstraint = bt
        backBottomConstraint = bb
        iconWidthConstraint = iw
        iconHeightConstraint = ih
        pillWidthConstraint = pw

        NSLayoutConstraint.activate([
            w, h,
            bl, br, bt, bb,
            cl, cr, ct, cb,

            iconView.centerXAnchor.constraint(equalTo: cardSurface.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: cardSurface.centerYAnchor, constant: 1),
            iw, ih,

            indicatorPill.centerXAnchor.constraint(equalTo: cardSurface.centerXAnchor),
            indicatorPill.bottomAnchor.constraint(equalTo: cardSurface.bottomAnchor, constant: -1.5),
            indicatorPill.heightAnchor.constraint(equalToConstant: 3),
            pw,

            badgePill.topAnchor.constraint(equalTo: cardSurface.topAnchor, constant: 1),
            badgePill.trailingAnchor.constraint(equalTo: cardSurface.trailingAnchor, constant: -1),
            badgePill.heightAnchor.constraint(equalToConstant: 13),
            badgePill.widthAnchor.constraint(greaterThanOrEqualToConstant: 13),
            badgeLabel.leadingAnchor.constraint(equalTo: badgePill.leadingAnchor, constant: 3),
            badgeLabel.trailingAnchor.constraint(equalTo: badgePill.trailingAnchor, constant: -3),
            badgeLabel.centerYAnchor.constraint(equalTo: badgePill.centerYAnchor)
        ])
        update(group: group, layout: TaskbarTileLayout(tileWidth: 42, tileHeight: 38, iconSize: 32, spacing: 3, scrollable: false), barHeight: 44)
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { bounds.contains(convert(point, from: superview)) ? self : nil }

    func visualCardRectInWindow() -> CGRect {
        cardSurface.convert(cardSurface.bounds, to: nil)
    }

    func update(group: TaskbarAppGroup, layout: TaskbarTileLayout, barHeight: CGFloat) {
        if lastRenderedGroup == group && lastRenderedLayout == layout && lastRenderedBarHeight == barHeight { return }
        self.group = group
        let layoutChanged = lastRenderedLayout != layout
            || lastRenderedBarHeight != barHeight
            || lastRenderedGroup?.hasMultipleWindows != group.hasMultipleWindows
        lastRenderedGroup = group
        lastRenderedLayout = layout
        lastRenderedBarHeight = barHeight

        if layoutChanged {
            let extraWidth: CGFloat = group.hasMultipleWindows ? 3 : 0
            let leftGap = floor(layout.spacing / 2)
            let rightGap = layout.spacing - leftGap
            let vInset = max(2, floor((barHeight - layout.tileHeight) / 2))
            widthConstraint?.constant = layout.tileWidth + layout.spacing + extraWidth
            heightConstraint?.constant = barHeight
            cardLeadingConstraint?.constant = leftGap
            cardTrailingConstraint?.constant = -(rightGap + extraWidth)
            cardTopConstraint?.constant = vInset
            cardBottomConstraint?.constant = -vInset
            backLeadingConstraint?.constant = leftGap + 3
            backTrailingConstraint?.constant = -rightGap
            backTopConstraint?.constant = vInset + 2
            backBottomConstraint?.constant = -(vInset + 2)
            iconWidthConstraint?.constant = layout.iconSize
            iconHeightConstraint?.constant = layout.iconSize
            multiWindowBackPlate.isHidden = !group.hasMultipleWindows
        }

        let iconKey = "\(group.bundleID)|\(group.windows.first?.pid ?? 0)"
        if iconKey != lastIconKey {
            lastIconKey = iconKey
            iconView.image = AppRegistry.shared.icon(forBundleID: group.bundleID, pid: group.windows.first?.pid)
            let appName = AppRegistry.shared.displayName(forBundleID: group.bundleID, fallback: group.appName)
            setAccessibilityLabel(appName)
        }

        if let badge = group.badge, !badge.isEmpty {
            badgePill.isHidden = false
            badgeLabel.stringValue = badge.count > 3 ? "99+" : badge
        } else {
            badgePill.isHidden = true
        }

        updateVisualState()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let next = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        area = next
        addTrackingArea(next)
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        updateVisualState()
        onHover?(group, true)
    }

    override func mouseExited(with event: NSEvent) {
        guard !didDragReorder else { return }
        hovered = false
        pressed = false
        dragStartX = nil
        animateIcon(scale: 1.0)
        updateVisualState()
        onHover?(group, false)
    }

    func setDraggingElevated(_ elevated: Bool) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if elevated {
                cardSurface.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.14).cgColor
                cardSurface.shadow = {
                    let s = NSShadow()
                    s.shadowColor = NSColor.black.withAlphaComponent(0.35)
                    s.shadowBlurRadius = 8
                    s.shadowOffset = NSSize(width: 0, height: -2)
                    return s
                }()
            } else {
                cardSurface.shadow = nil
                updateVisualState()
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        pressed = true
        didDragReorder = false
        dragStartX = event.locationInWindow.x
        animateIcon(scale: 0.86)
        updateVisualState()
    }

    override func mouseDragged(with event: NSEvent) {
        guard group.pinned, !group.bundleID.isEmpty, let startX = dragStartX else { return }
        let dx = event.locationInWindow.x - startX
        if !didDragReorder {
            guard abs(dx) >= 6 else { return }
            didDragReorder = true
            animateIcon(scale: 1.0)
            onBeginDragReorder?(group.bundleID, startX)
        }
        onUpdateDragReorder?(event.locationInWindow.x)
    }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.insetBy(dx: -1, dy: -1).contains(convert(event.locationInWindow, from: nil))
        let reordered = didDragReorder
        pressed = false
        dragStartX = nil
        didDragReorder = false
        animateIcon(scale: 1.0)
        if reordered {
            hovered = inside
            onEndDragReorder?(true)
            return
        }
        updateVisualState()
        guard inside else { return }
        let shift = event.modifierFlags.contains(.shift)
        onLeftClick?(group, shift)
    }

    override func otherMouseUp(with event: NSEvent) {
        guard event.buttonNumber == 2 else { return }
        guard bounds.insetBy(dx: -1, dy: -1).contains(convert(event.locationInWindow, from: nil)) else { return }
        onMiddleClick?(group)
    }

    override func rightMouseDown(with event: NSEvent) {
        onRightClick?(group)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        springLoadWork?.cancel()
        if let target = group.windows.first(where: { !$0.minimized }) ?? group.windows.first {
            let work = DispatchWorkItem { [weak self] in
                self?.onSpringLoadActivate?(target.windowID)
            }
            springLoadWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
        }
        return []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        springLoadWork?.cancel()
        springLoadWork = nil
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateVisualState()
    }

    private func animateIcon(scale: CGFloat) {
        iconView.wantsLayer = true
        guard let layer = iconView.layer else { return }
        let cx = iconView.bounds.midX
        let cy = iconView.bounds.midY
        var t = CATransform3DIdentity
        t = CATransform3DTranslate(t, cx, cy, 0)
        t = CATransform3DScale(t, scale, scale, 1)
        t = CATransform3DTranslate(t, -cx, -cy, 0)
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.11)
        layer.transform = t
        CATransaction.commit()
    }

    private func updateVisualState() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let tint = isDark ? NSColor.white : NSColor.black
            if group.isActive {
                cardSurface.layer?.backgroundColor = tint.withAlphaComponent(hovered ? 0.13 : 0.10).cgColor
                cardSurface.layer?.borderColor = tint.withAlphaComponent(0.06).cgColor
            } else if pressed {
                cardSurface.layer?.backgroundColor = tint.withAlphaComponent(0.12).cgColor
                cardSurface.layer?.borderColor = NSColor.clear.cgColor
            } else if hovered {
                cardSurface.layer?.backgroundColor = tint.withAlphaComponent(0.07).cgColor
                cardSurface.layer?.borderColor = NSColor.clear.cgColor
            } else {
                cardSurface.layer?.backgroundColor = NSColor.clear.cgColor
                cardSurface.layer?.borderColor = NSColor.clear.cgColor
            }

            multiWindowBackPlate.layer?.backgroundColor = tint.withAlphaComponent(group.isActive ? 0.06 : 0.04).cgColor
            multiWindowBackPlate.layer?.borderColor = tint.withAlphaComponent(0.05).cgColor

            badgePill.layer?.borderColor = NSColor.windowBackgroundColor.withAlphaComponent(0.8).cgColor

            switch group.indicatorState {
            case .none:
                indicatorPill.isHidden = true
            case .active:
                indicatorPill.isHidden = false
                pillWidthConstraint?.constant = 18
                indicatorPill.layer?.backgroundColor = (isDark
                    ? NSColor(calibratedRed: 0.30, green: 0.76, blue: 1.0, alpha: 1.0)
                    : NSColor.controlAccentColor).cgColor
            case .running:
                indicatorPill.isHidden = false
                pillWidthConstraint?.constant = 8
                indicatorPill.layer?.backgroundColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.88)
                    : NSColor.black.withAlphaComponent(0.62)).cgColor
            case .minimized:
                indicatorPill.isHidden = false
                pillWidthConstraint?.constant = 8
                indicatorPill.layer?.backgroundColor = (isDark
                    ? NSColor.white.withAlphaComponent(0.60)
                    : NSColor.black.withAlphaComponent(0.42)).cgColor
            }

            iconView.alphaValue = group.indicatorState == .minimized ? 0.94 : 1.0
        }
    }
}

private final class TaskbarClockView: NSView {
    private let timeLabel = NSTextField(labelWithString: "")
    private let dateLabel = NSTextField(labelWithString: "")
    private let timeWithSecondsFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
    private let timeShortFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
    private let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy/M/d"
        return f
    }()
    private var timer: Timer?
    private var showSeconds = true

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        timeLabel.textColor = .labelColor
        timeLabel.alignment = .right
        dateLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        dateLabel.textColor = .secondaryLabelColor
        dateLabel.alignment = .right

        let stack = NSStackView(views: [timeLabel, dateLabel])
        stack.orientation = .vertical
        stack.alignment = .trailing
        stack.spacing = 1
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }
    deinit { timer?.invalidate() }

    func configure(visible: Bool, showSeconds: Bool) {
        let intervalChanged = self.showSeconds != showSeconds
        self.showSeconds = showSeconds
        isHidden = !visible
        if !visible {
            timer?.invalidate()
            timer = nil
            return
        }
        refresh()
        if timer == nil || intervalChanged {
            timer?.invalidate()
            let interval: TimeInterval = showSeconds ? 1.0 : 10.0
            let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.refresh() }
            t.tolerance = showSeconds ? 0.1 : 1.0
            timer = t
            RunLoop.main.add(t, forMode: .common)
        }
    }

    private func refresh() {
        let now = Date()
        timeLabel.stringValue = (showSeconds ? timeWithSecondsFormatter : timeShortFormatter).string(from: now)
        dateLabel.stringValue = dateFormatter.string(from: now)
    }
}

private final class ShowDesktopSliverView: NSView {
    var onClick: (() -> Void)?
    private let hairline = NSView()
    private var area: NSTrackingArea?
    private var hovered = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        toolTip = L10n.t("显示桌面", "Show Desktop")
        hairline.wantsLayer = true
        hairline.layer?.cornerRadius = 0.5
        hairline.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hairline)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 14),
            hairline.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3),
            hairline.centerYAnchor.constraint(equalTo: centerYAnchor),
            hairline.widthAnchor.constraint(equalToConstant: 1),
            hairline.heightAnchor.constraint(equalToConstant: 18)
        ])
        updateStyle()
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { bounds.insetBy(dx: -1, dy: -1).contains(convert(point, from: superview)) ? self : nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let next = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        area = next
        addTrackingArea(next)
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; updateStyle() }
    override func mouseExited(with event: NSEvent) { hovered = false; updateStyle() }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.insetBy(dx: -1, dy: -1).contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    private func updateStyle() {
        hairline.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(hovered ? 0.45 : 0.16).cgColor
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(hovered ? 0.08 : 0.0).cgColor
    }
}
