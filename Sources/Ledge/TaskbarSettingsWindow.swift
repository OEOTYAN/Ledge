import AppKit
import UniformTypeIdentifiers
import LedgeCore

final class TaskbarSettingsWindow: NSWindow, NSTableViewDataSource, NSTableViewDelegate {
    private let store: TaskbarStore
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
    private let hiddenWindowsSwitch = NSSwitch()
    private let allScreensSwitch = NSSwitch()
    private let disableNativeTilingSwitch = NSSwitch()
    private let middleClickControl = NSSegmentedControl(labels: ["关闭窗口", "新建窗口"], trackingMode: .selectOne, target: nil, action: nil)
    private let pinnedTable = NSTableView()
    private let accessibilityStatusLabel = NSTextField(labelWithString: "")
    private let fullDiskStatusLabel = NSTextField(labelWithString: "")

    init(store: TaskbarStore) {
        self.store = store
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 520, height: 740),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        title = "Ledge 设置"
        isReleasedWhenClosed = false
        buildUI()
        syncFromStore()
    }

    func present() {
        syncFromStore()
        center()
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
        orderFrontRegardless()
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
        hiddenWindowsSwitch.state = config.showHiddenWindows ? .on : .off
        allScreensSwitch.state = config.showWindowsFromAllScreens ? .on : .off
        disableNativeTilingSwitch.state = Self.isNativeEdgeTilingDisabled() ? .on : .off
        middleClickControl.selectedSegment = config.middleClickAction == .closeWindow ? 0 : 1
        refreshPermissionStatus()
        pinnedTable.reloadData()
    }

    private func buildUI() {
        let container = NSStackView()
        container.orientation = .vertical
        container.alignment = .leading
        container.spacing = 12
        container.edgeInsets = NSEdgeInsets(top: 18, left: 22, bottom: 18, right: 22)
        container.translatesAutoresizingMaskIntoConstraints = false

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
        hiddenWindowsSwitch.target = self; hiddenWindowsSwitch.action = #selector(toggleChanged)
        allScreensSwitch.target = self; allScreensSwitch.action = #selector(toggleChanged)
        disableNativeTilingSwitch.target = self; disableNativeTilingSwitch.action = #selector(nativeTilingToggled)
        middleClickControl.target = self; middleClickControl.action = #selector(middleClickChanged)

        let heightStack = NSStackView(views: [heightSlider, heightValueLabel])
        heightStack.orientation = .horizontal
        heightStack.spacing = 8
        heightSlider.widthAnchor.constraint(equalToConstant: 150).isActive = true
        heightValueLabel.widthAnchor.constraint(equalToConstant: 46).isActive = true
        heightValueLabel.alignment = .right
        heightValueLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)

        let rows: [(String, NSView)] = [
            ("启用内置任务栏", enabledSwitch),
            ("显示右上角窗口控制按钮", windowControlsSwitch),
            ("任务栏高度", heightStack),
            ("自动隐藏任务栏", autoHideSwitch),
            ("显示应用启动器按钮", startButtonSwitch),
            ("显示未读角标", badgesSwitch),
            ("右侧显示时间日期", clockSwitch),
            ("时间显示秒", clockSecondsSwitch),
            ("右下角“显示桌面”热区", showDesktopSwitch),
            ("中键点击图标", middleClickControl),
            ("显示已隐藏应用的窗口", hiddenWindowsSwitch),
            ("多屏显示所有屏幕窗口", allScreensSwitch),
            ("禁用 macOS 原生拖边平铺（避免冲突）", disableNativeTilingSwitch)
        ]
        for (label, control) in rows {
            container.addArrangedSubview(makeSettingRow(label: label, control: control))
        }

        let pinHeader = NSTextField(labelWithString: "底部任务栏固定应用（与“开始”菜单固定列表独立，支持任务栏拖拽排序）")
        pinHeader.font = .systemFont(ofSize: 12.5, weight: .semibold)
        container.addArrangedSubview(pinHeader)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("App"))
        column.width = 450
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
            tableScroll.widthAnchor.constraint(equalToConstant: 476),
            tableScroll.heightAnchor.constraint(equalToConstant: 132)
        ])
        container.addArrangedSubview(tableScroll)

        let addBtn = NSButton(title: "添加应用...", target: self, action: #selector(addPinnedApp))
        let removeBtn = NSButton(title: "移除", target: self, action: #selector(removePinnedApp))
        let upBtn = NSButton(title: "上移", target: self, action: #selector(movePinnedUp))
        let downBtn = NSButton(title: "下移", target: self, action: #selector(movePinnedDown))
        let resetBtn = NSButton(title: "恢复默认", target: self, action: #selector(resetDefaults))

        let btnRow = NSStackView(views: [addBtn, removeBtn, upBtn, downBtn, NSView(), resetBtn])
        btnRow.orientation = .horizontal
        btnRow.spacing = 6
        btnRow.translatesAutoresizingMaskIntoConstraints = false
        btnRow.widthAnchor.constraint(equalToConstant: 476).isActive = true
        container.addArrangedSubview(btnRow)

        let permHeader = NSTextField(labelWithString: "系统权限（开启完全磁盘访问后不再反复弹窗询问桌面/文稿/下载）")
        permHeader.font = .systemFont(ofSize: 12, weight: .semibold)
        container.addArrangedSubview(permHeader)

        accessibilityStatusLabel.font = .systemFont(ofSize: 12)
        fullDiskStatusLabel.font = .systemFont(ofSize: 12)

        let openAXBtn = NSButton(title: "辅助功能", target: self, action: #selector(openAccessibilitySettings))
        let openFDABtn = NSButton(title: "完全磁盘访问", target: self, action: #selector(openFullDiskAccessSettings))
        let revealAppBtn = NSButton(title: "定位 App", target: self, action: #selector(revealApp))
        revealAppBtn.toolTip = "在访达中选中 Ledge.app，可直接拖入“完全磁盘访问”列表"
        let openAutoBtn = NSButton(title: "自动化", target: self, action: #selector(openAutomationSettings))
        let requestAllBtn = NSButton(title: "一键申请权限", target: self, action: #selector(requestAllPermissions))

        let statusRow = NSStackView(views: [accessibilityStatusLabel, fullDiskStatusLabel, NSView()])
        statusRow.orientation = .horizontal
        statusRow.spacing = 16
        statusRow.translatesAutoresizingMaskIntoConstraints = false
        statusRow.widthAnchor.constraint(equalToConstant: 476).isActive = true
        container.addArrangedSubview(statusRow)

        let permButtons = NSStackView(views: [openAXBtn, openFDABtn, revealAppBtn, openAutoBtn, requestAllBtn])
        permButtons.orientation = .horizontal
        permButtons.spacing = 6
        permButtons.translatesAutoresizingMaskIntoConstraints = false
        permButtons.widthAnchor.constraint(equalToConstant: 476).isActive = true
        container.addArrangedSubview(permButtons)

        let root = NSView(frame: contentLayoutRect)
        root.addSubview(container)
        NSLayoutConstraint.activate([
            container.topAnchor.constraint(equalTo: root.topAnchor),
            container.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            container.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
        contentView = root
    }

    private func makeSettingRow(label: String, control: NSView) -> NSView {
        let titleField = NSTextField(labelWithString: label)
        titleField.font = .systemFont(ofSize: 13)
        let row = NSStackView(views: [titleField, NSView(), control])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        row.widthAnchor.constraint(equalToConstant: 476).isActive = true
        return row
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
        let disable = disableNativeTilingSwitch.state == .on
        Self.setNativeEdgeTilingDisabled(disable)
    }

    func refreshPermissionStatus() {
        let axGranted = AXIsProcessTrusted()
        accessibilityStatusLabel.stringValue = axGranted ? "辅助功能：已授权" : "辅助功能：未授权"
        accessibilityStatusLabel.textColor = axGranted ? .systemGreen : .systemOrange
        let fdaGranted = Self.hasFullDiskAccess()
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

    private static func hasFullDiskAccess() -> Bool {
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

    private static func isNativeEdgeTilingDisabled() -> Bool {
        guard let wm = UserDefaults(suiteName: "com.apple.WindowManager") else { return false }
        let edge = wm.object(forKey: "EnableTilingByEdgeDrag") as? Bool ?? true
        let top = wm.object(forKey: "EnableTopTilingByEdgeDrag") as? Bool ?? true
        return !edge && !top
    }

    private static func setNativeEdgeTilingDisabled(_ disabled: Bool) {
        let value = disabled ? "false" : "true"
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
    }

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
