import AppKit
import UniformTypeIdentifiers
import LedgeCore

final class TaskbarSettingsWindow: NSWindow, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    var onLockScreenNow: (() -> Void)?
    var onHotkeyRecordingChanged: ((Bool) -> Void)?
    var onOpenOnboarding: (() -> Void)?

    private let store: TaskbarStore
    private let tabSelector = NSSegmentedControl(labels: ["外观", "窗口", "锁屏", "固定与权限"], trackingMode: .selectOne, target: nil, action: nil)
    private let tabView = NSTabView()

    // Tab 1: Appearance
    private let enabledSwitch = NSSwitch()
    private let windowControlsSwitch = NSSwitch()
    private let heightSlider = NSSlider(value: 44, minValue: 36, maxValue: 56, target: nil, action: nil)
    private let heightValueLabel = NSTextField(labelWithString: "44 pt")
    private let autoHideSwitch = NSSwitch()
    private let startButtonSwitch = NSSwitch()
    private let badgesSwitch = NSSwitch()
    private let clockSwitch = NSSwitch()
    private let clockSecondsSwitch = NSSwitch()
    private let showDesktopSwitch = NSSwitch()

    // Tab 2: Window & Behavior
    private let middleClickControl = NSSegmentedControl(labels: ["关闭窗口", "新建窗口"], trackingMode: .selectOne, target: nil, action: nil)
    private let hiddenWindowsSwitch = NSSwitch()
    private let allScreensSwitch = NSSwitch()
    private let constrainVisibleSwitch = NSSwitch()
    private let disableNativeTilingSwitch = NSSwitch()
    private let dockStatusLabel = NSTextField(labelWithString: "")
    private let dockRestoreButton = NSButton()

    // Tab 3: Lock Screen
    private let lockEnabledSwitch = NSSwitch()
    private let lockRequireAuthSwitch = NSSwitch()
    private let lockPreventSleepSwitch = NSSwitch()
    private let lockBgControl = NSSegmentedControl(labels: ["壁纸模糊（Windows 风格）", "深色极简"], trackingMode: .selectOne, target: nil, action: nil)
    private let lockHotkeyButton = NSButton(title: "⇧⌘L", target: nil, action: nil)
    private let lockMessageField = NSTextField()
    private var hotkeyMonitor: Any?
    private var recordingHotkey = false

    // Tab 4: Pinned & Permissions
    private let pinnedTable = NSTableView()
    private let accessibilityStatusLabel = NSTextField(labelWithString: "")
    private let fullDiskStatusLabel = NSTextField(labelWithString: "")

    private let contentWidth: CGFloat = 532

    init(store: TaskbarStore) {
        self.store = store
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 580, height: 496),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        delegate = self
        title = "Ledge 设置"
        isReleasedWhenClosed = false
        buildUI()
        syncFromStore()
    }

    func present() {
        stopRecordingHotkey()
        syncFromStore()
        center()
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
        orderFrontRegardless()
    }

    func windowWillClose(_ notification: Notification) {
        stopRecordingHotkey()
    }

    func syncFromStore() {
        let config = store.configuration
        enabledSwitch.state = config.enabled ? .on : .off
        windowControlsSwitch.state = config.showWindowControls ? .on : .off
        heightSlider.doubleValue = Double(config.clampedBarHeight)
        heightValueLabel.stringValue = "\(Int(config.clampedBarHeight)) pt"
        autoHideSwitch.state = config.autoHide ? .on : .off
        startButtonSwitch.state = config.showStartButton ? .on : .off
        badgesSwitch.state = config.showAppBadges ? .on : .off
        clockSwitch.state = config.showClock ? .on : .off
        clockSecondsSwitch.state = config.showClockSeconds ? .on : .off
        clockSecondsSwitch.isEnabled = config.showClock
        showDesktopSwitch.state = config.showDesktopCorner ? .on : .off

        middleClickControl.selectedSegment = config.middleClickAction == .closeWindow ? 0 : 1
        hiddenWindowsSwitch.state = config.showHiddenWindows ? .on : .off
        allScreensSwitch.state = config.showWindowsFromAllScreens ? .on : .off
        constrainVisibleSwitch.state = config.constrainVisibleFrameWindows ? .on : .off
        disableNativeTilingSwitch.state = PermissionHelper.isNativeEdgeTilingDisabled() ? .on : .off
        refreshDockStatus()

        let lock = config.lockScreen
        lockEnabledSwitch.state = lock.enabled ? .on : .off
        lockRequireAuthSwitch.state = lock.requireAuthentication ? .on : .off
        lockPreventSleepSwitch.state = lock.preventSleep ? .on : .off
        lockBgControl.selectedSegment = lock.backgroundStyle == .wallpaper ? 0 : 1
        if !recordingHotkey {
            lockHotkeyButton.title = lock.hotkey.displayString
        }
        if lockMessageField.stringValue != lock.customMessage {
            lockMessageField.stringValue = lock.customMessage
        }

        refreshPermissionStatus()
        pinnedTable.reloadData()
    }

    // MARK: - UI Construction (Clean 4-Tab Layout, Zero Scrolling Required)

    private func buildUI() {
        let root = NSView(frame: CGRect(x: 0, y: 0, width: 580, height: 496))

        tabSelector.selectedSegment = 0
        tabSelector.segmentStyle = .texturedRounded
        tabSelector.target = self
        tabSelector.action = #selector(tabChanged)
        tabSelector.translatesAutoresizingMaskIntoConstraints = false

        let topDivider = NSBox()
        topDivider.boxType = .separator
        topDivider.translatesAutoresizingMaskIntoConstraints = false

        tabView.tabViewType = .noTabsNoBorder
        tabView.translatesAutoresizingMaskIntoConstraints = false
        tabView.addTabViewItem(makeTabItem(id: "appearance", view: buildAppearanceTab()))
        tabView.addTabViewItem(makeTabItem(id: "window", view: buildWindowTab()))
        tabView.addTabViewItem(makeTabItem(id: "lock", view: buildLockTab()))
        tabView.addTabViewItem(makeTabItem(id: "pins", view: buildPinsAndPermissionsTab()))

        root.addSubview(tabSelector)
        root.addSubview(topDivider)
        root.addSubview(tabView)

        NSLayoutConstraint.activate([
            tabSelector.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            tabSelector.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            tabSelector.widthAnchor.constraint(equalToConstant: 420),

            topDivider.topAnchor.constraint(equalTo: tabSelector.bottomAnchor, constant: 12),
            topDivider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topDivider.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            tabView.topAnchor.constraint(equalTo: topDivider.bottomAnchor, constant: 6),
            tabView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            tabView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            tabView.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])

        contentView = root
    }

    private func makeTabItem(id: String, view: NSView) -> NSTabViewItem {
        let item = NSTabViewItem(identifier: id)
        item.view = view
        return item
    }

    private func makeTabStack() -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 24, bottom: 18, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    private func wrapTabStack(_ stack: NSStackView) -> NSView {
        let host = NSView()
        host.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: host.topAnchor),
            stack.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: host.trailingAnchor)
        ])
        return host
    }

    private func buildAppearanceTab() -> NSView {
        enabledSwitch.target = self; enabledSwitch.action = #selector(toggleChanged)
        windowControlsSwitch.target = self; windowControlsSwitch.action = #selector(toggleChanged)
        heightSlider.target = self; heightSlider.action = #selector(heightChanged)
        heightSlider.isContinuous = true
        autoHideSwitch.target = self; autoHideSwitch.action = #selector(toggleChanged)
        startButtonSwitch.target = self; startButtonSwitch.action = #selector(toggleChanged)
        badgesSwitch.target = self; badgesSwitch.action = #selector(toggleChanged)
        clockSwitch.target = self; clockSwitch.action = #selector(toggleChanged)
        clockSecondsSwitch.target = self; clockSecondsSwitch.action = #selector(toggleChanged)
        showDesktopSwitch.target = self; showDesktopSwitch.action = #selector(toggleChanged)

        let heightStack = NSStackView(views: [heightSlider, heightValueLabel])
        heightStack.orientation = .horizontal
        heightStack.spacing = 8
        heightSlider.widthAnchor.constraint(equalToConstant: 160).isActive = true
        heightValueLabel.widthAnchor.constraint(equalToConstant: 44).isActive = true
        heightValueLabel.alignment = .right
        heightValueLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)

        let stack = makeTabStack()
        let rows: [(String, NSView)] = [
            ("启用内置任务栏", enabledSwitch),
            ("显示右上角窗口控制按钮", windowControlsSwitch),
            ("任务栏高度", heightStack),
            ("自动隐藏任务栏", autoHideSwitch),
            ("显示应用启动器按钮", startButtonSwitch),
            ("显示未读角标", badgesSwitch),
            ("右侧显示时间日期", clockSwitch),
            ("时间显示秒", clockSecondsSwitch),
            ("右下角“显示桌面”热区", showDesktopSwitch)
        ]
        for (label, control) in rows {
            stack.addArrangedSubview(makeSettingRow(label: label, control: control))
        }
        return wrapTabStack(stack)
    }

    private func buildWindowTab() -> NSView {
        middleClickControl.target = self; middleClickControl.action = #selector(middleClickChanged)
        hiddenWindowsSwitch.target = self; hiddenWindowsSwitch.action = #selector(toggleChanged)
        allScreensSwitch.target = self; allScreensSwitch.action = #selector(toggleChanged)
        constrainVisibleSwitch.target = self; constrainVisibleSwitch.action = #selector(toggleChanged)
        disableNativeTilingSwitch.target = self; disableNativeTilingSwitch.action = #selector(nativeTilingToggled)

        let stack = makeTabStack()
        stack.spacing = 14
        let rows: [(String, NSView)] = [
            ("中键点击任务栏图标", middleClickControl),
            ("显示已隐藏应用的窗口", hiddenWindowsSwitch),
            ("多屏在每个屏幕显示全部窗口", allScreensSwitch),
            ("铺满屏幕的窗口自动避让底部任务栏", constrainVisibleSwitch),
            ("禁用 macOS 原生拖边平铺（避免冲突）", disableNativeTilingSwitch)
        ]
        for (label, control) in rows {
            stack.addArrangedSubview(makeSettingRow(label: label, control: control))
        }

        let tip = NSTextField(wrappingLabelWithString: "说明：当会议软件或应用自行铺满桌面并被任务栏遮挡底部工具栏时，开启“自动避让底部任务栏”会将其贴齐任务栏上沿；真正全屏（如视频全屏）会自动隐藏任务栏。")
        tip.font = .systemFont(ofSize: 12)
        tip.textColor = .secondaryLabelColor
        tip.translatesAutoresizingMaskIntoConstraints = false
        tip.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        stack.addArrangedSubview(tip)

        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        stack.addArrangedSubview(divider)

        let dockHeader = NSTextField(labelWithString: "macOS 原生程序坞（Dock）")
        dockHeader.font = .systemFont(ofSize: 12.5, weight: .semibold)
        dockStatusLabel.font = .systemFont(ofSize: 12)
        let dockHeaderRow = NSStackView(views: [dockHeader, NSView(), dockStatusLabel])
        dockHeaderRow.orientation = .horizontal
        dockHeaderRow.alignment = .centerY
        dockHeaderRow.translatesAutoresizingMaskIntoConstraints = false
        dockHeaderRow.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        stack.addArrangedSubview(dockHeaderRow)

        let dockLeftBtn = NSButton(title: "移到左侧隐藏", target: self, action: #selector(moveDockLeft))
        dockLeftBtn.bezelStyle = .rounded
        let dockRightBtn = NSButton(title: "移到右侧隐藏", target: self, action: #selector(moveDockRight))
        dockRightBtn.bezelStyle = .rounded
        dockRestoreButton.title = "恢复原状"
        dockRestoreButton.bezelStyle = .rounded
        dockRestoreButton.target = self
        dockRestoreButton.action = #selector(restoreDock)
        let guideBtn = NSButton(title: "初次使用引导...", target: self, action: #selector(openOnboardingClicked))
        guideBtn.bezelStyle = .rounded

        let dockActionRow = NSStackView(views: [dockLeftBtn, dockRightBtn, dockRestoreButton, NSView(), guideBtn])
        dockActionRow.orientation = .horizontal
        dockActionRow.spacing = 8
        dockActionRow.translatesAutoresizingMaskIntoConstraints = false
        dockActionRow.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        stack.addArrangedSubview(dockActionRow)
        return wrapTabStack(stack)
    }

    private func buildLockTab() -> NSView {
        lockEnabledSwitch.target = self; lockEnabledSwitch.action = #selector(lockSettingChanged)
        lockRequireAuthSwitch.target = self; lockRequireAuthSwitch.action = #selector(lockSettingChanged)
        lockPreventSleepSwitch.target = self; lockPreventSleepSwitch.action = #selector(lockSettingChanged)
        lockBgControl.target = self; lockBgControl.action = #selector(lockSettingChanged)
        lockHotkeyButton.bezelStyle = .rounded
        lockHotkeyButton.target = self; lockHotkeyButton.action = #selector(hotkeyButtonClicked)
        lockHotkeyButton.widthAnchor.constraint(equalToConstant: 124).isActive = true

        let resetHotkeyBtn = NSButton(title: "默认", target: self, action: #selector(resetLockHotkey))
        resetHotkeyBtn.bezelStyle = .rounded
        let hotkeyRow = NSStackView(views: [lockHotkeyButton, resetHotkeyBtn])
        hotkeyRow.orientation = .horizontal
        hotkeyRow.spacing = 6

        lockMessageField.placeholderString = "可选：例如 后台任务运行中，请勿关闭"
        lockMessageField.delegate = self
        lockMessageField.translatesAutoresizingMaskIntoConstraints = false
        lockMessageField.widthAnchor.constraint(equalToConstant: 290).isActive = true

        let stack = makeTabStack()
        stack.spacing = 13
        let rows: [(String, NSView)] = [
            ("启用 Windows 风格隐私锁屏", lockEnabledSwitch),
            ("全局锁屏快捷键", hotkeyRow),
            ("解锁需要触控 ID 或系统密码", lockRequireAuthSwitch),
            ("锁屏期间保持唤醒（防休眠/屏保）", lockPreventSleepSwitch),
            ("锁屏背景样式", lockBgControl),
            ("锁屏状态提示语", lockMessageField)
        ]
        for (label, control) in rows {
            stack.addArrangedSubview(makeSettingRow(label: label, control: control))
        }

        let lockNowBtn = NSButton(title: "立即锁屏", target: self, action: #selector(lockNowClicked))
        lockNowBtn.bezelStyle = .rounded
        lockNowBtn.keyEquivalent = ""

        let note = NSTextField(wrappingLabelWithString: "隐私锁屏会全屏遮挡桌面、拦截键鼠误触并阻止屏幕休眠，让 Agent / 编译 / 下载任务持续运行。解锁支持触控 ID 或系统密码。")
        note.font = .systemFont(ofSize: 12)
        note.textColor = .secondaryLabelColor
        note.translatesAutoresizingMaskIntoConstraints = false
        note.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true

        let actionRow = NSStackView(views: [lockNowBtn, NSView()])
        actionRow.orientation = .horizontal
        actionRow.translatesAutoresizingMaskIntoConstraints = false
        actionRow.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true

        stack.addArrangedSubview(note)
        stack.addArrangedSubview(actionRow)
        return wrapTabStack(stack)
    }

    private func buildPinsAndPermissionsTab() -> NSView {
        let stack = makeTabStack()
        stack.spacing = 10

        let pinHeader = NSTextField(labelWithString: "底部任务栏固定应用（与启动器固定列表独立，支持任务栏拖拽排序）")
        pinHeader.font = .systemFont(ofSize: 12.5, weight: .semibold)
        stack.addArrangedSubview(pinHeader)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("App"))
        column.width = contentWidth - 20
        pinnedTable.addTableColumn(column)
        pinnedTable.headerView = nil
        pinnedTable.rowHeight = 28
        pinnedTable.dataSource = self
        pinnedTable.delegate = self

        let tableScroll = NSScrollView()
        tableScroll.documentView = pinnedTable
        tableScroll.hasVerticalScroller = true
        tableScroll.borderType = .bezelBorder
        tableScroll.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            tableScroll.widthAnchor.constraint(equalToConstant: contentWidth),
            tableScroll.heightAnchor.constraint(equalToConstant: 170)
        ])
        stack.addArrangedSubview(tableScroll)

        let addBtn = NSButton(title: "添加应用...", target: self, action: #selector(addPinnedApp))
        let removeBtn = NSButton(title: "移除", target: self, action: #selector(removePinnedApp))
        let upBtn = NSButton(title: "上移", target: self, action: #selector(movePinnedUp))
        let downBtn = NSButton(title: "下移", target: self, action: #selector(movePinnedDown))
        let resetBtn = NSButton(title: "恢复默认", target: self, action: #selector(resetDefaults))

        let btnRow = NSStackView(views: [addBtn, removeBtn, upBtn, downBtn, NSView(), resetBtn])
        btnRow.orientation = .horizontal
        btnRow.spacing = 8
        btnRow.translatesAutoresizingMaskIntoConstraints = false
        btnRow.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        stack.addArrangedSubview(btnRow)

        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        stack.addArrangedSubview(divider)

        let permHeader = NSTextField(labelWithString: "系统权限（开启完全磁盘访问后不再反复弹窗询问桌面/文稿/下载）")
        permHeader.font = .systemFont(ofSize: 12.5, weight: .semibold)
        stack.addArrangedSubview(permHeader)

        accessibilityStatusLabel.font = .systemFont(ofSize: 12)
        fullDiskStatusLabel.font = .systemFont(ofSize: 12)
        let statusRow = NSStackView(views: [accessibilityStatusLabel, fullDiskStatusLabel, NSView()])
        statusRow.orientation = .horizontal
        statusRow.spacing = 18
        statusRow.translatesAutoresizingMaskIntoConstraints = false
        statusRow.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        stack.addArrangedSubview(statusRow)

        let openAXBtn = NSButton(title: "辅助功能", target: self, action: #selector(openAccessibilitySettings))
        let openFDABtn = NSButton(title: "完全磁盘访问", target: self, action: #selector(openFullDiskAccessSettings))
        let revealAppBtn = NSButton(title: "定位 Ledge.app", target: self, action: #selector(revealApp))
        revealAppBtn.toolTip = "在访达中选中 Ledge.app，可直接拖入“完全磁盘访问”列表"
        let openAutoBtn = NSButton(title: "自动化", target: self, action: #selector(openAutomationSettings))
        let requestAllBtn = NSButton(title: "一键申请权限", target: self, action: #selector(requestAllPermissions))

        let permRow1 = NSStackView(views: [openAXBtn, openFDABtn, revealAppBtn, openAutoBtn, requestAllBtn, NSView()])
        permRow1.orientation = .horizontal
        permRow1.spacing = 8
        permRow1.translatesAutoresizingMaskIntoConstraints = false
        permRow1.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        stack.addArrangedSubview(permRow1)

        return wrapTabStack(stack)
    }

    private func makeSettingRow(label: String, control: NSView) -> NSView {
        let titleField = NSTextField(labelWithString: label)
        titleField.font = .systemFont(ofSize: 13)
        let row = NSStackView(views: [titleField, NSView(), control])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        row.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        return row
    }

    // MARK: - Actions

    @objc private func tabChanged() {
        stopRecordingHotkey()
        tabView.selectTabViewItem(at: tabSelector.selectedSegment)
        if tabSelector.selectedSegment == 1 {
            disableNativeTilingSwitch.state = PermissionHelper.isNativeEdgeTilingDisabled() ? .on : .off
            refreshDockStatus()
        }
        if tabSelector.selectedSegment == 3 {
            refreshPermissionStatus()
            pinnedTable.reloadData()
        }
    }

    @objc private func toggleChanged() {
        store.update { config in
            config.enabled = enabledSwitch.state == .on
            config.showWindowControls = windowControlsSwitch.state == .on
            config.autoHide = autoHideSwitch.state == .on
            config.showStartButton = startButtonSwitch.state == .on
            config.showAppBadges = badgesSwitch.state == .on
            config.showClock = clockSwitch.state == .on
            config.showClockSeconds = clockSecondsSwitch.state == .on
            config.showDesktopCorner = showDesktopSwitch.state == .on
            config.showHiddenWindows = hiddenWindowsSwitch.state == .on
            config.showWindowsFromAllScreens = allScreensSwitch.state == .on
            config.constrainVisibleFrameWindows = constrainVisibleSwitch.state == .on
        }
        clockSecondsSwitch.isEnabled = clockSwitch.state == .on
    }

    @objc private func heightChanged() {
        let rounded = round(heightSlider.doubleValue)
        heightValueLabel.stringValue = "\(Int(rounded)) pt"
        store.update { $0.barHeight = CGFloat(rounded) }
    }

    @objc private func middleClickChanged() {
        let action: TaskbarMiddleClickAction = middleClickControl.selectedSegment == 0 ? .closeWindow : .newWindow
        store.update { $0.middleClickAction = action }
    }

    @objc private func nativeTilingToggled() {
        PermissionHelper.setNativeEdgeTilingDisabled(disableNativeTilingSwitch.state == .on)
    }

    private func refreshDockStatus() {
        let snapshot = DockHelper.currentSnapshot()
        dockStatusLabel.stringValue = snapshot.statusSummary
        dockStatusLabel.textColor = snapshot.isRecommendedForLedge ? .systemGreen : .systemOrange
        dockRestoreButton.title = DockHelper.hasSavedBackup ? "恢复原状" : "恢复底部常驻"
    }

    @objc private func moveDockLeft() {
        DockHelper.moveToSideAndAutoHide(.left) { [weak self] in self?.refreshDockStatus() }
    }

    @objc private func moveDockRight() {
        DockHelper.moveToSideAndAutoHide(.right) { [weak self] in self?.refreshDockStatus() }
    }

    @objc private func restoreDock() {
        DockHelper.restoreOriginalOrBottom { [weak self] in self?.refreshDockStatus() }
    }

    @objc private func openOnboardingClicked() {
        onOpenOnboarding?()
    }

    @objc private func lockSettingChanged() {
        store.update { config in
            config.lockScreen.enabled = lockEnabledSwitch.state == .on
            config.lockScreen.requireAuthentication = lockRequireAuthSwitch.state == .on
            config.lockScreen.preventSleep = lockPreventSleepSwitch.state == .on
            config.lockScreen.backgroundStyle = lockBgControl.selectedSegment == 0 ? .wallpaper : .minimalDark
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard obj.object as? NSTextField === lockMessageField else { return }
        let text = lockMessageField.stringValue
        store.update { $0.lockScreen.customMessage = text }
    }

    @objc private func hotkeyButtonClicked() {
        if recordingHotkey {
            stopRecordingHotkey()
        } else {
            startRecordingHotkey()
        }
    }

    @objc private func resetLockHotkey() {
        stopRecordingHotkey()
        store.update { $0.lockScreen.hotkey = .defaultHotkey }
        lockHotkeyButton.title = LockScreenHotkey.defaultHotkey.displayString
    }

    @objc private func lockNowClicked() {
        stopRecordingHotkey()
        orderOut(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            self?.onLockScreenNow?()
        }
    }

    private func startRecordingHotkey() {
        recordingHotkey = true
        onHotkeyRecordingChanged?(true)
        lockHotkeyButton.title = "请按快捷键..."
        hotkeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.recordingHotkey else { return event }
            if event.keyCode == 53 { // Esc cancels recording
                self.stopRecordingHotkey()
                return nil
            }
            let flags = UInt64(event.modifierFlags.rawValue) & LockScreenHotkey.relevantMask
            guard flags != 0 else { NSSound.beep(); return nil }
            let recorded = LockScreenHotkey(keyCode: event.keyCode, modifiers: flags)
            self.store.update { $0.lockScreen.hotkey = recorded }
            self.stopRecordingHotkey()
            return nil
        }
    }

    private func stopRecordingHotkey() {
        guard recordingHotkey else { return }
        recordingHotkey = false
        onHotkeyRecordingChanged?(false)
        if let hotkeyMonitor { NSEvent.removeMonitor(hotkeyMonitor) }
        hotkeyMonitor = nil
        lockHotkeyButton.title = store.configuration.lockScreen.hotkey.displayString
    }

    // MARK: - Permissions

    func refreshPermissionStatus() {
        let axGranted = AXIsProcessTrusted()
        accessibilityStatusLabel.stringValue = axGranted ? "辅助功能：已授权" : "辅助功能：未授权"
        accessibilityStatusLabel.textColor = axGranted ? .systemGreen : .systemOrange
        let fdaGranted = PermissionHelper.hasFullDiskAccess()
        fullDiskStatusLabel.stringValue = fdaGranted ? "完全磁盘访问：已授权" : "完全磁盘访问：未授权（推荐开启）"
        fullDiskStatusLabel.textColor = fdaGranted ? .systemGreen : .secondaryLabelColor
    }

    @objc private func openAccessibilitySettings() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        PermissionHelper.openPrivacyPane("Privacy_Accessibility")
    }

    @objc private func openFullDiskAccessSettings() {
        PermissionHelper.openPrivacyPane("Privacy_AllFiles")
    }

    @objc private func revealApp() {
        PermissionHelper.revealAppInFinder()
    }

    @objc private func openAutomationSettings() {
        PermissionHelper.openPrivacyPane("Privacy_Automation")
    }

    @objc private func requestAllPermissions() {
        PermissionHelper.requestCommonPermissions()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.refreshPermissionStatus()
        }
    }

    // MARK: - Pinned Apps Table

    @objc private func addPinnedApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.beginSheetModal(for: self) { [weak self] response in
            guard let self, response == .OK, let url = panel.url,
                  let bid = Bundle(url: url)?.bundleIdentifier, !bid.isEmpty else { return }
            if !self.store.isPinned(bid) {
                self.store.togglePin(bundleID: bid)
                self.pinnedTable.reloadData()
            }
        }
    }

    @objc private func removePinnedApp() {
        let row = pinnedTable.selectedRow
        let list = store.configuration.pinnedApps
        guard row >= 0, row < list.count else { return }
        store.togglePin(bundleID: list[row].bundleID)
        pinnedTable.reloadData()
    }

    @objc private func movePinnedUp() {
        let row = pinnedTable.selectedRow
        let list = store.configuration.pinnedApps
        guard row > 0, row < list.count else { return }
        store.movePinnedApp(bundleID: list[row].bundleID, by: -1)
        pinnedTable.reloadData()
        pinnedTable.selectRowIndexes(IndexSet(integer: row - 1), byExtendingSelection: false)
    }

    @objc private func movePinnedDown() {
        let row = pinnedTable.selectedRow
        let list = store.configuration.pinnedApps
        guard row >= 0, row < list.count - 1 else { return }
        store.movePinnedApp(bundleID: list[row].bundleID, by: 1)
        pinnedTable.reloadData()
        pinnedTable.selectRowIndexes(IndexSet(integer: row + 1), byExtendingSelection: false)
    }

    @objc private func resetDefaults() {
        store.resetDefaults()
        syncFromStore()
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        store.configuration.pinnedApps.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = store.configuration.pinnedApps[row]
        let cell = NSStackView()
        cell.orientation = .horizontal
        cell.alignment = .centerY
        cell.spacing = 8
        let iconView = NSImageView(image: AppRegistry.shared.icon(forBundleID: item.bundleID))
        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 20),
            iconView.heightAnchor.constraint(equalToConstant: 20)
        ])
        let name = NSTextField(labelWithString: AppRegistry.shared.displayName(forBundleID: item.bundleID))
        name.font = .systemFont(ofSize: 12.5, weight: .medium)
        let bundleLabel = NSTextField(labelWithString: item.bundleID)
        bundleLabel.font = .systemFont(ofSize: 11)
        bundleLabel.textColor = .secondaryLabelColor
        cell.addArrangedSubview(iconView)
        cell.addArrangedSubview(name)
        cell.addArrangedSubview(NSView())
        cell.addArrangedSubview(bundleLabel)
        return cell
    }
}
