import AppKit
import UniformTypeIdentifiers
import LedgeCore

final class TaskbarSettingsWindow: NSWindow, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    var onLockScreenNow: (() -> Void)?
    var onHotkeyRecordingChanged: ((Bool) -> Void)?
    var onOpenOnboarding: (() -> Void)?

    private let store: TaskbarStore
    private var tabSelector = NSSegmentedControl()
    private var tabView = NSTabView()
    private var renderedLanguageIsChinese: Bool = L10n.isChinese

    // Tab 1: Appearance
    private var languagePopup = NSPopUpButton()
    private var enabledSwitch = NSSwitch()
    private var windowControlsSwitch = NSSwitch()
    private var heightSlider = NSSlider()
    private var heightValueLabel = NSTextField(labelWithString: "44 pt")
    private var autoHideSwitch = NSSwitch()
    private var startButtonSwitch = NSSwitch()
    private var badgesSwitch = NSSwitch()
    private var clockSwitch = NSSwitch()
    private var clockSecondsSwitch = NSSwitch()
    private var showDesktopSwitch = NSSwitch()

    // Tab 2: Window & Behavior
    private var middleClickControl = NSSegmentedControl()
    private var hiddenWindowsSwitch = NSSwitch()
    private var allScreensSwitch = NSSwitch()
    private var constrainVisibleSwitch = NSSwitch()
    private var disableNativeTilingSwitch = NSSwitch()
    private var dockStatusLabel = NSTextField(labelWithString: "")
    private var dockRestoreButton = NSButton()

    // Tab 3: Lock Screen (Rich Customization)
    private var lockEnabledSwitch = NSSwitch()
    private var lockRequireAuthSwitch = NSSwitch()
    private var lockAuthModeControl = NSSegmentedControl()
    private var lockPINStatusLabel = NSTextField(labelWithString: "")
    private var lockPINButton = NSButton()
    private var lockPreventSleepSwitch = NSSwitch()
    private var lockHotkeyButton = NSButton()
    private var lockBgControl = NSSegmentedControl()
    private var lockImageRow = NSStackView()
    private var lockImagePathLabel = NSTextField(labelWithString: "")
    private var lockThemeRow = NSStackView()
    private var lockThemePopup = NSPopUpButton()
    private var lockPrimaryColorWell = NSColorWell()
    private var lockAccentColorWell = NSColorWell()
    private var lockWallpaperHintLabel = NSTextField(labelWithString: "")
    private var lockBlurSlider = NSSlider()
    private var lockBlurValueLabel = NSTextField(labelWithString: "42%")
    private var lockDimSlider = NSSlider()
    private var lockDimValueLabel = NSTextField(labelWithString: "36%")
    private var lockClockPosControl = NSSegmentedControl()
    private var lockClockFontControl = NSSegmentedControl()
    private var lockClockSizeControl = NSSegmentedControl()
    private var lockShowDateSwitch = NSSwitch()
    private var lockShowSecondsSwitch = NSSwitch()
    private var lockShowStatusSwitch = NSSwitch()
    private var lockMessageField = NSTextField()
    private var hotkeyMonitor: Any?
    private var recordingHotkey = false

    // Tab 4: Pinned & Permissions
    private var pinnedTable = NSTableView()
    private var accessibilityStatusLabel = NSTextField(labelWithString: "")
    private var fullDiskStatusLabel = NSTextField(labelWithString: "")

    private let windowSize = CGSize(width: 596, height: 558)
    private let contentWidth: CGFloat = 548

    init(store: TaskbarStore) {
        self.store = store
        super.init(
            contentRect: CGRect(origin: .zero, size: CGSize(width: 596, height: 558)),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        delegate = self
        isReleasedWhenClosed = false
        buildUI(selectedTab: 0)
        syncFromStore()
    }

    func present() {
        stopRecordingHotkey()
        if renderedLanguageIsChinese != L10n.isChinese {
            let currentTab = max(0, tabSelector.selectedSegment)
            buildUI(selectedTab: currentTab)
        }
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
        if renderedLanguageIsChinese != L10n.isChinese {
            let currentTab = max(0, tabSelector.selectedSegment)
            buildUI(selectedTab: currentTab)
        }

        let config = store.configuration
        languagePopup.selectItem(at: AppLanguage.allCases.firstIndex(of: config.language) ?? 0)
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
        lockAuthModeControl.selectedSegment = lock.effectiveAuthMode == .independentPIN ? 1 : 0
        lockAuthModeControl.isEnabled = lock.requireAuthentication
        lockPINButton.isEnabled = lock.requireAuthentication
        lockPINButton.title = lock.hasConfiguredPIN
            ? L10n.t("修改 PIN...", "Change PIN...")
            : L10n.t("设置 PIN...", "Set PIN...")
        lockPINStatusLabel.stringValue = lock.hasConfiguredPIN
            ? L10n.t("已设 PIN ✓", "PIN Set ✓")
            : L10n.t("未设 PIN", "No PIN")
        lockPINStatusLabel.textColor = lock.hasConfiguredPIN ? .systemGreen : .secondaryLabelColor
        lockPreventSleepSwitch.state = lock.preventSleep ? .on : .off
        if !recordingHotkey {
            lockHotkeyButton.title = lock.hotkey.displayString
        }
        lockBgControl.selectedSegment = LockScreenBackgroundStyle.allCases.firstIndex(of: lock.backgroundStyle) ?? 0
        lockThemePopup.selectItem(at: LockScreenColorTheme.allCases.firstIndex(of: lock.colorTheme) ?? 0)
        if let primaryRGB = LockScreenRGBColor(hex: lock.customPrimaryHex) {
            lockPrimaryColorWell.color = NSColor(srgbRed: primaryRGB.red, green: primaryRGB.green, blue: primaryRGB.blue, alpha: 1.0)
        }
        if let accentRGB = LockScreenRGBColor(hex: lock.customAccentHex) {
            lockAccentColorWell.color = NSColor(srgbRed: accentRGB.red, green: accentRGB.green, blue: accentRGB.blue, alpha: 1.0)
        }
        let imgPath = lock.customImagePath.trimmingCharacters(in: .whitespacesAndNewlines)
        lockImagePathLabel.stringValue = imgPath.isEmpty
            ? L10n.t("未选择图片（将回退系统壁纸）", "No image selected (falls back to wallpaper)")
            : URL(fileURLWithPath: imgPath).lastPathComponent
        lockImagePathLabel.toolTip = imgPath
        lockBlurSlider.doubleValue = lock.clampedBlurIntensity * 100.0
        lockBlurValueLabel.stringValue = "\(Int(round(lock.clampedBlurIntensity * 100.0)))%"
        lockDimSlider.doubleValue = lock.clampedDimIntensity * 100.0
        lockDimValueLabel.stringValue = "\(Int(round(lock.clampedDimIntensity * 100.0)))%"

        lockClockPosControl.selectedSegment = LockScreenClockPosition.allCases.firstIndex(of: lock.clockPosition) ?? 0
        lockClockFontControl.selectedSegment = LockScreenClockFontStyle.allCases.firstIndex(of: lock.clockFontStyle) ?? 0
        lockClockSizeControl.selectedSegment = LockScreenClockSize.allCases.firstIndex(of: lock.clockSize) ?? 1
        lockShowDateSwitch.state = lock.showDate ? .on : .off
        lockShowSecondsSwitch.state = lock.showSeconds ? .on : .off
        lockShowStatusSwitch.state = lock.showStatusMessage ? .on : .off
        lockMessageField.isEnabled = lock.showStatusMessage
        if lockMessageField.stringValue != lock.customMessage {
            lockMessageField.stringValue = lock.customMessage
        }
        updateLockBackgroundContextUI(style: lock.backgroundStyle)

        refreshPermissionStatus()
        pinnedTable.reloadData()
    }

    // MARK: - UI Construction (Clean 4-Tab Layout, Zero Scrolling Required)

    private func buildUI(selectedTab: Int) {
        renderedLanguageIsChinese = L10n.isChinese
        title = L10n.t("Ledge 设置", "Ledge Settings")

        let root = NSView(frame: CGRect(origin: .zero, size: windowSize))

        tabSelector = NSSegmentedControl(
            labels: [
                L10n.t("外观", "Appearance"),
                L10n.t("窗口", "Windows"),
                L10n.t("锁屏", "Lock Screen"),
                L10n.t("固定与权限", "Pins & Access")
            ],
            trackingMode: .selectOne,
            target: self,
            action: #selector(tabChanged)
        )
        tabSelector.selectedSegment = min(max(selectedTab, 0), 3)
        tabSelector.segmentStyle = .texturedRounded
        tabSelector.translatesAutoresizingMaskIntoConstraints = false

        let topDivider = NSBox()
        topDivider.boxType = .separator
        topDivider.translatesAutoresizingMaskIntoConstraints = false

        tabView = NSTabView()
        tabView.tabViewType = .noTabsNoBorder
        tabView.translatesAutoresizingMaskIntoConstraints = false
        tabView.addTabViewItem(makeTabItem(id: "appearance", view: buildAppearanceTab()))
        tabView.addTabViewItem(makeTabItem(id: "window", view: buildWindowTab()))
        tabView.addTabViewItem(makeTabItem(id: "lock", view: buildLockTab()))
        tabView.addTabViewItem(makeTabItem(id: "pins", view: buildPinsAndPermissionsTab()))
        tabView.selectTabViewItem(at: tabSelector.selectedSegment)

        root.addSubview(tabSelector)
        root.addSubview(topDivider)
        root.addSubview(tabView)

        NSLayoutConstraint.activate([
            tabSelector.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            tabSelector.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            tabSelector.widthAnchor.constraint(equalToConstant: 440),

            topDivider.topAnchor.constraint(equalTo: tabSelector.bottomAnchor, constant: 12),
            topDivider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topDivider.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            tabView.topAnchor.constraint(equalTo: topDivider.bottomAnchor, constant: 4),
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
        stack.spacing = 11
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 24, bottom: 16, right: 24)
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

    private func makeDivider() -> NSBox {
        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        return divider
    }

    private func buildAppearanceTab() -> NSView {
        languagePopup = NSPopUpButton()
        languagePopup.addItems(withTitles: [
            L10n.t("跟随系统", "Follow System"),
            "English",
            "简体中文"
        ])
        languagePopup.target = self
        languagePopup.action = #selector(languageChanged)

        enabledSwitch = NSSwitch(); enabledSwitch.target = self; enabledSwitch.action = #selector(toggleChanged)
        windowControlsSwitch = NSSwitch(); windowControlsSwitch.target = self; windowControlsSwitch.action = #selector(toggleChanged)
        heightSlider = NSSlider(value: 44, minValue: 36, maxValue: 56, target: self, action: #selector(heightChanged))
        heightSlider.isContinuous = true
        heightValueLabel = NSTextField(labelWithString: "44 pt")
        autoHideSwitch = NSSwitch(); autoHideSwitch.target = self; autoHideSwitch.action = #selector(toggleChanged)
        startButtonSwitch = NSSwitch(); startButtonSwitch.target = self; startButtonSwitch.action = #selector(toggleChanged)
        badgesSwitch = NSSwitch(); badgesSwitch.target = self; badgesSwitch.action = #selector(toggleChanged)
        clockSwitch = NSSwitch(); clockSwitch.target = self; clockSwitch.action = #selector(toggleChanged)
        clockSecondsSwitch = NSSwitch(); clockSecondsSwitch.target = self; clockSecondsSwitch.action = #selector(toggleChanged)
        showDesktopSwitch = NSSwitch(); showDesktopSwitch.target = self; showDesktopSwitch.action = #selector(toggleChanged)

        let heightStack = NSStackView(views: [heightSlider, heightValueLabel])
        heightStack.orientation = .horizontal
        heightStack.spacing = 8
        heightSlider.widthAnchor.constraint(equalToConstant: 160).isActive = true
        heightValueLabel.widthAnchor.constraint(equalToConstant: 44).isActive = true
        heightValueLabel.alignment = .right
        heightValueLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)

        let stack = makeTabStack()
        let rows: [(String, NSView)] = [
            (L10n.t("界面语言 / Language", "Language"), languagePopup),
            (L10n.t("启用内置任务栏", "Enable Built-in Taskbar"), enabledSwitch),
            (L10n.t("显示右上角窗口控制按钮", "Show Top-Right Window Controls"), windowControlsSwitch),
            (L10n.t("任务栏高度", "Taskbar Height"), heightStack),
            (L10n.t("自动隐藏任务栏", "Auto-Hide Taskbar"), autoHideSwitch),
            (L10n.t("显示应用启动器按钮", "Show App Launcher Button"), startButtonSwitch),
            (L10n.t("显示未读角标", "Show Unread Badges"), badgesSwitch),
            (L10n.t("右侧显示时间日期", "Show Clock & Date"), clockSwitch),
            (L10n.t("时间显示秒", "Show Seconds in Clock"), clockSecondsSwitch),
            (L10n.t("右下角“显示桌面”热区", "Bottom-Right Show Desktop Corner"), showDesktopSwitch)
        ]
        for (label, control) in rows {
            stack.addArrangedSubview(makeSettingRow(label: label, control: control))
        }
        return wrapTabStack(stack)
    }

    private func buildWindowTab() -> NSView {
        middleClickControl = NSSegmentedControl(
            labels: [L10n.t("关闭窗口", "Close Window"), L10n.t("新建窗口", "New Window")],
            trackingMode: .selectOne,
            target: self,
            action: #selector(middleClickChanged)
        )
        hiddenWindowsSwitch = NSSwitch(); hiddenWindowsSwitch.target = self; hiddenWindowsSwitch.action = #selector(toggleChanged)
        allScreensSwitch = NSSwitch(); allScreensSwitch.target = self; allScreensSwitch.action = #selector(toggleChanged)
        constrainVisibleSwitch = NSSwitch(); constrainVisibleSwitch.target = self; constrainVisibleSwitch.action = #selector(toggleChanged)
        disableNativeTilingSwitch = NSSwitch(); disableNativeTilingSwitch.target = self; disableNativeTilingSwitch.action = #selector(nativeTilingToggled)

        let stack = makeTabStack()
        stack.spacing = 13
        let rows: [(String, NSView)] = [
            (L10n.t("中键点击任务栏图标", "Middle-Click Taskbar Icon"), middleClickControl),
            (L10n.t("显示已隐藏应用的窗口", "Show Windows of Hidden Apps"), hiddenWindowsSwitch),
            (L10n.t("多屏在每个屏幕显示全部窗口", "Show All Windows on Every Display"), allScreensSwitch),
            (L10n.t("铺满屏幕的窗口自动避让底部任务栏", "Keep Desktop-Filling Windows Above Taskbar"), constrainVisibleSwitch),
            (L10n.t("禁用 macOS 原生拖边平铺（避免冲突）", "Disable macOS Native Edge Tiling"), disableNativeTilingSwitch)
        ]
        for (label, control) in rows {
            stack.addArrangedSubview(makeSettingRow(label: label, control: control))
        }

        let tip = NSTextField(wrappingLabelWithString: L10n.t(
            "说明：当会议软件或应用自行铺满桌面并被任务栏遮挡底部工具栏时，开启“自动避让底部任务栏”会将其贴齐任务栏上沿；真正全屏（如视频全屏）会自动隐藏任务栏。",
            "Tip: When an app fills the desktop and its bottom toolbar sits behind the taskbar, enabling avoidance aligns it cleanly above the bar while true full-screen Spaces hide the bar automatically."
        ))
        tip.font = .systemFont(ofSize: 12)
        tip.textColor = .secondaryLabelColor
        tip.translatesAutoresizingMaskIntoConstraints = false
        tip.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        stack.addArrangedSubview(tip)
        stack.addArrangedSubview(makeDivider())

        let dockHeader = NSTextField(labelWithString: L10n.t("macOS 原生程序坞（Dock）", "Native macOS Dock"))
        dockHeader.font = .systemFont(ofSize: 12.5, weight: .semibold)
        dockStatusLabel = NSTextField(labelWithString: "")
        dockStatusLabel.font = .systemFont(ofSize: 12)
        let dockHeaderRow = NSStackView(views: [dockHeader, NSView(), dockStatusLabel])
        dockHeaderRow.orientation = .horizontal
        dockHeaderRow.alignment = .centerY
        dockHeaderRow.translatesAutoresizingMaskIntoConstraints = false
        dockHeaderRow.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        stack.addArrangedSubview(dockHeaderRow)

        let dockLeftBtn = NSButton(title: L10n.t("移到左侧隐藏", "Hide on Left"), target: self, action: #selector(moveDockLeft))
        dockLeftBtn.bezelStyle = .rounded
        let dockRightBtn = NSButton(title: L10n.t("移到右侧隐藏", "Hide on Right"), target: self, action: #selector(moveDockRight))
        dockRightBtn.bezelStyle = .rounded
        dockRestoreButton = NSButton(title: L10n.t("恢复原状", "Restore Dock"), target: self, action: #selector(restoreDock))
        dockRestoreButton.bezelStyle = .rounded
        let guideBtn = NSButton(title: L10n.t("初次使用引导...", "Setup Guide..."), target: self, action: #selector(openOnboardingClicked))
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
        let stack = makeTabStack()
        stack.spacing = 10

        // Row 1: Enable + Hotkey
        lockEnabledSwitch = NSSwitch(); lockEnabledSwitch.target = self; lockEnabledSwitch.action = #selector(lockSettingChanged)
        lockHotkeyButton = NSButton(title: "⇧⌘L", target: self, action: #selector(hotkeyButtonClicked))
        lockHotkeyButton.bezelStyle = .rounded
        lockHotkeyButton.widthAnchor.constraint(equalToConstant: 96).isActive = true
        let resetHotkeyBtn = NSButton(title: L10n.t("默认", "Reset"), target: self, action: #selector(resetLockHotkey))
        resetHotkeyBtn.bezelStyle = .rounded

        let enableLabel = NSTextField(labelWithString: L10n.t("启用隐私锁屏", "Enable Lock Screen"))
        enableLabel.font = .systemFont(ofSize: 13)
        let hotkeyLabel = NSTextField(labelWithString: L10n.t("快捷键", "Hotkey"))
        hotkeyLabel.font = .systemFont(ofSize: 12.5)
        hotkeyLabel.textColor = .secondaryLabelColor
        let row1 = NSStackView(views: [enableLabel, lockEnabledSwitch, NSView(), hotkeyLabel, lockHotkeyButton, resetHotkeyBtn])
        row1.orientation = .horizontal
        row1.alignment = .centerY
        row1.spacing = 8
        row1.translatesAutoresizingMaskIntoConstraints = false
        row1.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        stack.addArrangedSubview(row1)

        // Row 2: Auth & Prevent Sleep
        lockRequireAuthSwitch = NSSwitch(); lockRequireAuthSwitch.target = self; lockRequireAuthSwitch.action = #selector(lockSettingChanged)
        lockPreventSleepSwitch = NSSwitch(); lockPreventSleepSwitch.target = self; lockPreventSleepSwitch.action = #selector(lockSettingChanged)
        let authLabel = NSTextField(labelWithString: L10n.t("需触控 ID / 密码解锁", "Require Touch ID / Password"))
        authLabel.font = .systemFont(ofSize: 12.5)
        let sleepLabel = NSTextField(labelWithString: L10n.t("锁屏期间保持唤醒", "Keep Display Awake"))
        sleepLabel.font = .systemFont(ofSize: 12.5)
        let row2 = NSStackView(views: [authLabel, lockRequireAuthSwitch, NSView(), sleepLabel, lockPreventSleepSwitch])
        row2.orientation = .horizontal
        row2.alignment = .centerY
        row2.spacing = 8
        row2.translatesAutoresizingMaskIntoConstraints = false
        row2.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        stack.addArrangedSubview(row2)

        // Row 2b: Keyboard Unlock Method (macOS System Password vs Independent 6-16 char PIN)
        let authModeLbl = NSTextField(labelWithString: L10n.t("键盘解锁方式", "Unlock Method"))
        authModeLbl.font = .systemFont(ofSize: 12.5)
        lockAuthModeControl = NSSegmentedControl(
            labels: [
                L10n.t("系统密码", "macOS Password"),
                L10n.t("独立 PIN (6-16位)", "Custom PIN (6-16)")
            ],
            trackingMode: .selectOne,
            target: self,
            action: #selector(lockAuthModeChanged)
        )
        lockPINStatusLabel = NSTextField(labelWithString: "")
        lockPINStatusLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        lockPINButton = NSButton(title: L10n.t("设置 PIN...", "Set PIN..."), target: self, action: #selector(configureLockPINClicked))
        lockPINButton.bezelStyle = .rounded
        let authModeRow = NSStackView(views: [authModeLbl, lockAuthModeControl, NSView(), lockPINStatusLabel, lockPINButton])
        authModeRow.orientation = .horizontal
        authModeRow.alignment = .centerY
        authModeRow.spacing = 8
        authModeRow.translatesAutoresizingMaskIntoConstraints = false
        authModeRow.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        stack.addArrangedSubview(authModeRow)

        stack.addArrangedSubview(makeDivider())

        // Row 3: Background Type (4 modes)
        lockBgControl = NSSegmentedControl(
            labels: [
                L10n.t("系统壁纸", "Wallpaper"),
                L10n.t("自定义图片", "Custom Image"),
                L10n.t("深色极简", "Minimal Dark"),
                L10n.t("纯色", "Solid Color")
            ],
            trackingMode: .selectOne,
            target: self,
            action: #selector(lockSettingChanged)
        )
        stack.addArrangedSubview(makeSettingRow(label: L10n.t("背景样式", "Background"), control: lockBgControl))

        // Row 4: Dynamic Background Context (Custom Image / Theme+Colors / Wallpaper hint)
        let bgContextHost = NSView()
        bgContextHost.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            bgContextHost.widthAnchor.constraint(equalToConstant: contentWidth),
            bgContextHost.heightAnchor.constraint(equalToConstant: 28)
        ])

        // 4a. Custom Image picker row
        lockImagePathLabel = NSTextField(labelWithString: "")
        lockImagePathLabel.font = .systemFont(ofSize: 12)
        lockImagePathLabel.textColor = .secondaryLabelColor
        lockImagePathLabel.lineBreakMode = .byTruncatingMiddle
        let chooseImageBtn = NSButton(title: L10n.t("选择图片...", "Choose Image..."), target: self, action: #selector(chooseLockImage))
        chooseImageBtn.bezelStyle = .rounded
        let clearImageBtn = NSButton(title: L10n.t("清除", "Clear"), target: self, action: #selector(clearLockImage))
        clearImageBtn.bezelStyle = .rounded
        lockImageRow = NSStackView(views: [lockImagePathLabel, NSView(), chooseImageBtn, clearImageBtn])
        lockImageRow.orientation = .horizontal
        lockImageRow.alignment = .centerY
        lockImageRow.spacing = 8
        lockImageRow.translatesAutoresizingMaskIntoConstraints = false

        // 4b. Theme + Color wells row
        lockThemePopup = NSPopUpButton()
        lockThemePopup.addItems(withTitles: [
            L10n.t("深海蓝", "Ocean Blue"),
            L10n.t("极夜黑", "Midnight Black"),
            L10n.t("暮光紫", "Twilight Purple"),
            L10n.t("翠林绿", "Forest Emerald"),
            L10n.t("暖琥珀", "Warm Amber"),
            L10n.t("自定义配色", "Custom Colors")
        ])
        lockThemePopup.target = self
        lockThemePopup.action = #selector(lockThemeChanged)

        let primaryLbl = NSTextField(labelWithString: L10n.t("背景色", "Base"))
        primaryLbl.font = .systemFont(ofSize: 12)
        primaryLbl.textColor = .secondaryLabelColor
        lockPrimaryColorWell = NSColorWell()
        lockPrimaryColorWell.target = self
        lockPrimaryColorWell.action = #selector(lockColorChanged)
        lockPrimaryColorWell.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            lockPrimaryColorWell.widthAnchor.constraint(equalToConstant: 36),
            lockPrimaryColorWell.heightAnchor.constraint(equalToConstant: 24)
        ])

        let accentLbl = NSTextField(labelWithString: L10n.t("光晕/强调色", "Accent"))
        accentLbl.font = .systemFont(ofSize: 12)
        accentLbl.textColor = .secondaryLabelColor
        lockAccentColorWell = NSColorWell()
        lockAccentColorWell.target = self
        lockAccentColorWell.action = #selector(lockColorChanged)
        lockAccentColorWell.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            lockAccentColorWell.widthAnchor.constraint(equalToConstant: 36),
            lockAccentColorWell.heightAnchor.constraint(equalToConstant: 24)
        ])

        let themeLbl = NSTextField(labelWithString: L10n.t("配色预设", "Preset"))
        themeLbl.font = .systemFont(ofSize: 12)
        themeLbl.textColor = .secondaryLabelColor
        lockThemeRow = NSStackView(views: [themeLbl, lockThemePopup, NSView(), primaryLbl, lockPrimaryColorWell, accentLbl, lockAccentColorWell])
        lockThemeRow.orientation = .horizontal
        lockThemeRow.alignment = .centerY
        lockThemeRow.spacing = 8
        lockThemeRow.translatesAutoresizingMaskIntoConstraints = false

        // 4c. Wallpaper hint
        lockWallpaperHintLabel = NSTextField(labelWithString: L10n.t(
            "自动读取各显示器当前桌面壁纸，可在下方微调模糊与暗度遮罩。",
            "Uses each display's current desktop wallpaper. Adjust blur and dim below."
        ))
        lockWallpaperHintLabel.font = .systemFont(ofSize: 12)
        lockWallpaperHintLabel.textColor = .secondaryLabelColor
        lockWallpaperHintLabel.translatesAutoresizingMaskIntoConstraints = false

        for sub in [lockImageRow, lockThemeRow, lockWallpaperHintLabel] as [NSView] {
            bgContextHost.addSubview(sub)
            NSLayoutConstraint.activate([
                sub.leadingAnchor.constraint(equalTo: bgContextHost.leadingAnchor),
                sub.trailingAnchor.constraint(equalTo: bgContextHost.trailingAnchor),
                sub.centerYAnchor.constraint(equalTo: bgContextHost.centerYAnchor)
            ])
        }
        stack.addArrangedSubview(bgContextHost)

        // Row 5: Blur & Dim Sliders
        let blurLabel = NSTextField(labelWithString: L10n.t("壁纸模糊", "Blur"))
        blurLabel.font = .systemFont(ofSize: 12.5)
        lockBlurSlider = NSSlider(value: 42, minValue: 0, maxValue: 100, target: self, action: #selector(lockSlidersChanged))
        lockBlurSlider.isContinuous = true
        lockBlurSlider.widthAnchor.constraint(equalToConstant: 140).isActive = true
        lockBlurValueLabel = NSTextField(labelWithString: "42%")
        lockBlurValueLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        lockBlurValueLabel.widthAnchor.constraint(equalToConstant: 36).isActive = true
        lockBlurValueLabel.alignment = .right

        let dimLabel = NSTextField(labelWithString: L10n.t("暗度遮罩", "Dim"))
        dimLabel.font = .systemFont(ofSize: 12.5)
        lockDimSlider = NSSlider(value: 36, minValue: 0, maxValue: 85, target: self, action: #selector(lockSlidersChanged))
        lockDimSlider.isContinuous = true
        lockDimSlider.widthAnchor.constraint(equalToConstant: 140).isActive = true
        lockDimValueLabel = NSTextField(labelWithString: "36%")
        lockDimValueLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        lockDimValueLabel.widthAnchor.constraint(equalToConstant: 36).isActive = true
        lockDimValueLabel.alignment = .right

        let sliderRow = NSStackView(views: [blurLabel, lockBlurSlider, lockBlurValueLabel, NSView(), dimLabel, lockDimSlider, lockDimValueLabel])
        sliderRow.orientation = .horizontal
        sliderRow.alignment = .centerY
        sliderRow.spacing = 6
        sliderRow.translatesAutoresizingMaskIntoConstraints = false
        sliderRow.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        stack.addArrangedSubview(sliderRow)

        stack.addArrangedSubview(makeDivider())

        // Row 6: Clock Position & Show Date
        lockClockPosControl = NSSegmentedControl(
            labels: [
                L10n.t("上方居中", "Top Center"),
                L10n.t("屏幕正中", "Center"),
                L10n.t("左下极简", "Bottom Left")
            ],
            trackingMode: .selectOne,
            target: self,
            action: #selector(lockSettingChanged)
        )
        lockShowDateSwitch = NSSwitch(); lockShowDateSwitch.target = self; lockShowDateSwitch.action = #selector(lockSettingChanged)
        lockShowSecondsSwitch = NSSwitch(); lockShowSecondsSwitch.target = self; lockShowSecondsSwitch.action = #selector(lockSettingChanged)
        let posLbl = NSTextField(labelWithString: L10n.t("时钟布局", "Clock"))
        posLbl.font = .systemFont(ofSize: 12.5)
        let dateLbl = NSTextField(labelWithString: L10n.t("日期", "Date"))
        dateLbl.font = .systemFont(ofSize: 12.5)
        let secLbl = NSTextField(labelWithString: L10n.t("秒", "Sec"))
        secLbl.font = .systemFont(ofSize: 12.5)
        let clockPosRow = NSStackView(views: [posLbl, lockClockPosControl, NSView(), dateLbl, lockShowDateSwitch, secLbl, lockShowSecondsSwitch])
        clockPosRow.orientation = .horizontal
        clockPosRow.alignment = .centerY
        clockPosRow.spacing = 7
        clockPosRow.translatesAutoresizingMaskIntoConstraints = false
        clockPosRow.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        stack.addArrangedSubview(clockPosRow)

        // Row 7: Clock Font & Size
        lockClockFontControl = NSSegmentedControl(
            labels: [L10n.t("现代", "Modern"), L10n.t("纤细", "Thin"), L10n.t("圆润", "Rounded")],
            trackingMode: .selectOne,
            target: self,
            action: #selector(lockSettingChanged)
        )
        lockClockSizeControl = NSSegmentedControl(
            labels: [L10n.t("小", "S"), L10n.t("中", "M"), L10n.t("大", "L")],
            trackingMode: .selectOne,
            target: self,
            action: #selector(lockSettingChanged)
        )
        let fontLbl = NSTextField(labelWithString: L10n.t("时钟字体", "Font"))
        fontLbl.font = .systemFont(ofSize: 12.5)
        let sizeLbl = NSTextField(labelWithString: L10n.t("字号", "Size"))
        sizeLbl.font = .systemFont(ofSize: 12.5)
        let clockStyleRow = NSStackView(views: [fontLbl, lockClockFontControl, NSView(), sizeLbl, lockClockSizeControl])
        clockStyleRow.orientation = .horizontal
        clockStyleRow.alignment = .centerY
        clockStyleRow.spacing = 8
        clockStyleRow.translatesAutoresizingMaskIntoConstraints = false
        clockStyleRow.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        stack.addArrangedSubview(clockStyleRow)

        // Row 8: Optional Status Pill toggle + Custom Message
        lockShowStatusSwitch = NSSwitch(); lockShowStatusSwitch.target = self; lockShowStatusSwitch.action = #selector(lockSettingChanged)
        lockMessageField = NSTextField()
        lockMessageField.placeholderString = L10n.t("可选：例如 后台任务运行中，请勿关闭", "Optional: e.g. Background tasks running")
        lockMessageField.delegate = self
        lockMessageField.translatesAutoresizingMaskIntoConstraints = false
        lockMessageField.widthAnchor.constraint(equalToConstant: 310).isActive = true
        let statusLbl = NSTextField(labelWithString: L10n.t("显示状态条", "Status Pill"))
        statusLbl.font = .systemFont(ofSize: 12.5)
        let statusRow = NSStackView(views: [statusLbl, lockShowStatusSwitch, NSView(), lockMessageField])
        statusRow.orientation = .horizontal
        statusRow.alignment = .centerY
        statusRow.spacing = 8
        statusRow.translatesAutoresizingMaskIntoConstraints = false
        statusRow.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        stack.addArrangedSubview(statusRow)

        // Row 9: Preview Lock Screen button + note
        let lockNowBtn = NSButton(title: L10n.t("立即预览锁屏", "Lock Screen Now"), target: self, action: #selector(lockNowClicked))
        lockNowBtn.bezelStyle = .rounded
        let note = NSTextField(labelWithString: L10n.t(
            "支持屏内触控 ID、独立 PIN（加盐哈希，不碰系统密码）或系统密码。",
            "Inline Touch ID, salted custom PIN (isolated from macOS password), or macOS password."
        ))
        note.font = .systemFont(ofSize: 11.5)
        note.textColor = .secondaryLabelColor
        let actionRow = NSStackView(views: [lockNowBtn, note, NSView()])
        actionRow.orientation = .horizontal
        actionRow.alignment = .centerY
        actionRow.spacing = 12
        actionRow.translatesAutoresizingMaskIntoConstraints = false
        actionRow.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        stack.addArrangedSubview(actionRow)

        return wrapTabStack(stack)
    }

    private func buildPinsAndPermissionsTab() -> NSView {
        let stack = makeTabStack()
        stack.spacing = 10

        let pinHeader = NSTextField(labelWithString: L10n.t(
            "底部任务栏固定应用（与启动器固定列表独立，支持任务栏拖拽排序）",
            "Pinned Taskbar Apps (independent of Launcher pins; drag on taskbar to reorder)"
        ))
        pinHeader.font = .systemFont(ofSize: 12.5, weight: .semibold)
        stack.addArrangedSubview(pinHeader)

        pinnedTable = NSTableView()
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
            tableScroll.heightAnchor.constraint(equalToConstant: 210)
        ])
        stack.addArrangedSubview(tableScroll)

        let addBtn = NSButton(title: L10n.t("添加应用...", "Add App..."), target: self, action: #selector(addPinnedApp))
        let removeBtn = NSButton(title: L10n.t("移除", "Remove"), target: self, action: #selector(removePinnedApp))
        let upBtn = NSButton(title: L10n.t("上移", "Up"), target: self, action: #selector(movePinnedUp))
        let downBtn = NSButton(title: L10n.t("下移", "Down"), target: self, action: #selector(movePinnedDown))
        let resetBtn = NSButton(title: L10n.t("恢复默认", "Reset Defaults"), target: self, action: #selector(resetDefaults))

        let btnRow = NSStackView(views: [addBtn, removeBtn, upBtn, downBtn, NSView(), resetBtn])
        btnRow.orientation = .horizontal
        btnRow.spacing = 8
        btnRow.translatesAutoresizingMaskIntoConstraints = false
        btnRow.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        stack.addArrangedSubview(btnRow)

        stack.addArrangedSubview(makeDivider())

        let permHeader = NSTextField(labelWithString: L10n.t(
            "系统权限（开启完全磁盘访问后不再反复弹窗询问桌面/文稿/下载）",
            "System Permissions (Full Disk Access avoids repeated folder prompts)"
        ))
        permHeader.font = .systemFont(ofSize: 12.5, weight: .semibold)
        stack.addArrangedSubview(permHeader)

        accessibilityStatusLabel = NSTextField(labelWithString: "")
        accessibilityStatusLabel.font = .systemFont(ofSize: 12)
        fullDiskStatusLabel = NSTextField(labelWithString: "")
        fullDiskStatusLabel.font = .systemFont(ofSize: 12)
        let statusRow = NSStackView(views: [accessibilityStatusLabel, fullDiskStatusLabel, NSView()])
        statusRow.orientation = .horizontal
        statusRow.spacing = 18
        statusRow.translatesAutoresizingMaskIntoConstraints = false
        statusRow.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        stack.addArrangedSubview(statusRow)

        let openAXBtn = NSButton(title: L10n.t("辅助功能", "Accessibility"), target: self, action: #selector(openAccessibilitySettings))
        let openFDABtn = NSButton(title: L10n.t("完全磁盘访问", "Full Disk Access"), target: self, action: #selector(openFullDiskAccessSettings))
        let revealAppBtn = NSButton(title: L10n.t("定位 Ledge.app", "Reveal Ledge.app"), target: self, action: #selector(revealApp))
        revealAppBtn.toolTip = L10n.t("在访达中选中 Ledge.app，可直接拖入“完全磁盘访问”列表", "Select Ledge.app in Finder to drag into Full Disk Access")
        let openAutoBtn = NSButton(title: L10n.t("自动化", "Automation"), target: self, action: #selector(openAutomationSettings))
        let requestAllBtn = NSButton(title: L10n.t("一键申请权限", "Request All"), target: self, action: #selector(requestAllPermissions))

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

    private func updateLockBackgroundContextUI(style: LockScreenBackgroundStyle) {
        lockImageRow.isHidden = style != .customImage
        lockThemeRow.isHidden = !(style == .minimalDark || style == .solidColor)
        lockWallpaperHintLabel.isHidden = style != .wallpaper
        lockThemePopup.isEnabled = (style == .minimalDark)
        lockBlurSlider.isEnabled = (style == .wallpaper || style == .customImage)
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

    @objc private func languageChanged() {
        let idx = languagePopup.indexOfSelectedItem
        let cases = AppLanguage.allCases
        guard idx >= 0, idx < cases.count else { return }
        store.update { $0.language = cases[idx] }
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
        dockStatusLabel.stringValue = L10n.dockStatusSummary(snapshot)
        dockStatusLabel.textColor = snapshot.isRecommendedForLedge ? .systemGreen : .systemOrange
        dockRestoreButton.title = DockHelper.hasSavedBackup
            ? L10n.t("恢复原状", "Restore Dock")
            : L10n.t("恢复底部常驻", "Reset to Bottom")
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
        let bgCases = LockScreenBackgroundStyle.allCases
        let posCases = LockScreenClockPosition.allCases
        let fontCases = LockScreenClockFontStyle.allCases
        let sizeCases = LockScreenClockSize.allCases
        let bgStyle = bgCases[min(max(lockBgControl.selectedSegment, 0), bgCases.count - 1)]
        let clockPos = posCases[min(max(lockClockPosControl.selectedSegment, 0), posCases.count - 1)]
        let clockFont = fontCases[min(max(lockClockFontControl.selectedSegment, 0), fontCases.count - 1)]
        let clockSize = sizeCases[min(max(lockClockSizeControl.selectedSegment, 0), sizeCases.count - 1)]

        updateLockBackgroundContextUI(style: bgStyle)
        store.update { config in
            config.lockScreen.enabled = lockEnabledSwitch.state == .on
            config.lockScreen.requireAuthentication = lockRequireAuthSwitch.state == .on
            config.lockScreen.preventSleep = lockPreventSleepSwitch.state == .on
            config.lockScreen.backgroundStyle = bgStyle
            config.lockScreen.clockPosition = clockPos
            config.lockScreen.clockFontStyle = clockFont
            config.lockScreen.clockSize = clockSize
            config.lockScreen.showDate = lockShowDateSwitch.state == .on
            config.lockScreen.showSeconds = lockShowSecondsSwitch.state == .on
            config.lockScreen.showStatusMessage = lockShowStatusSwitch.state == .on
        }
        lockMessageField.isEnabled = lockShowStatusSwitch.state == .on
    }

    @objc private func lockAuthModeChanged() {
        let wantsPIN = lockAuthModeControl.selectedSegment == 1
        if wantsPIN && !store.configuration.lockScreen.hasConfiguredPIN {
            presentConfigurePINSheet(autoSwitchOnSave: true)
            return
        }
        store.update { config in
            config.lockScreen.authMode = wantsPIN ? .independentPIN : .systemPassword
        }
    }

    @objc private func configureLockPINClicked() {
        presentConfigurePINSheet(autoSwitchOnSave: true)
    }

    private func presentConfigurePINSheet(autoSwitchOnSave: Bool) {
        let alert = NSAlert()
        alert.messageText = store.configuration.lockScreen.hasConfiguredPIN
            ? L10n.t("修改独立锁屏 PIN", "Change Lock Screen PIN")
            : L10n.t("设置独立锁屏 PIN", "Set Lock Screen PIN")
        alert.informativeText = L10n.t(
            "请输入 6–16 位字符（数字、字母或符号均可）。仅保存 PBKDF2-SHA256 加盐哈希，完全不接触 macOS 系统密码；解锁时仍可直接使用触控 ID。",
            "Enter 6–16 characters (digits, letters, or symbols). Only a salted PBKDF2-SHA256 hash is stored; your macOS login password is never touched. Touch ID still works alongside PIN."
        )
        alert.alertStyle = .informational
        alert.addButton(withTitle: L10n.t("保存 PIN", "Save PIN"))
        alert.addButton(withTitle: L10n.t("取消", "Cancel"))
        if store.configuration.lockScreen.hasConfiguredPIN {
            alert.addButton(withTitle: L10n.t("清除 PIN", "Remove PIN"))
        }

        let accessory = NSStackView()
        accessory.orientation = .vertical
        accessory.alignment = .leading
        accessory.spacing = 8
        accessory.frame = NSRect(x: 0, y: 0, width: 320, height: 82)

        let pinField = NSSecureTextField()
        pinField.placeholderString = L10n.t("新 PIN（6–16 位）", "New PIN (6–16 chars)")
        pinField.translatesAutoresizingMaskIntoConstraints = false
        pinField.widthAnchor.constraint(equalToConstant: 320).isActive = true

        let confirmField = NSSecureTextField()
        confirmField.placeholderString = L10n.t("再次输入确认 PIN", "Confirm PIN")
        confirmField.translatesAutoresizingMaskIntoConstraints = false
        confirmField.widthAnchor.constraint(equalToConstant: 320).isActive = true

        let hint = NSTextField(labelWithString: "")
        hint.font = .systemFont(ofSize: 11.5)
        hint.textColor = .systemRed
        hint.translatesAutoresizingMaskIntoConstraints = false
        hint.widthAnchor.constraint(equalToConstant: 320).isActive = true

        accessory.addArrangedSubview(pinField)
        accessory.addArrangedSubview(confirmField)
        accessory.addArrangedSubview(hint)
        alert.accessoryView = accessory
        alert.window.initialFirstResponder = pinField

        alert.beginSheetModal(for: self) { [weak self] response in
            guard let self else { return }
            if response == .alertFirstButtonReturn {
                let pin = pinField.stringValue
                let confirm = confirmField.stringValue
                pinField.stringValue = ""
                confirmField.stringValue = ""
                guard LockScreenPINHasher.isValidLength(pin) else {
                    NSSound.beep()
                    self.showPINValidationError(L10n.t("PIN 长度需为 6–16 位，且不能包含换行符。", "PIN must be 6–16 characters with no line breaks."))
                    self.syncFromStore()
                    return
                }
                guard pin == confirm else {
                    NSSound.beep()
                    self.showPINValidationError(L10n.t("两次输入的 PIN 不一致，请重新设置。", "PIN entries did not match. Please try again."))
                    self.syncFromStore()
                    return
                }
                guard let hashed = LockScreenPINHasher.makeRecord(pin: pin) else {
                    NSSound.beep()
                    self.syncFromStore()
                    return
                }
                self.store.update { config in
                    config.lockScreen.pinHash = hashed
                    if autoSwitchOnSave {
                        config.lockScreen.authMode = .independentPIN
                    }
                }
            } else if response == .alertThirdButtonReturn {
                self.store.update { config in
                    config.lockScreen.pinHash = nil
                    config.lockScreen.authMode = .systemPassword
                }
            } else {
                self.syncFromStore()
            }
        }
    }

    private func showPINValidationError(_ message: String) {
        let err = NSAlert()
        err.alertStyle = .warning
        err.messageText = L10n.t("PIN 设置未完成", "PIN Not Saved")
        err.informativeText = message
        err.addButton(withTitle: L10n.t("重新设置", "Try Again"))
        err.addButton(withTitle: L10n.t("取消", "Cancel"))
        err.beginSheetModal(for: self) { [weak self] resp in
            if resp == .alertFirstButtonReturn {
                self?.presentConfigurePINSheet(autoSwitchOnSave: true)
            }
        }
    }

    @objc private func lockThemeChanged() {
        let themes = LockScreenColorTheme.allCases
        let idx = lockThemePopup.indexOfSelectedItem
        guard idx >= 0, idx < themes.count else { return }
        store.update { $0.lockScreen.colorTheme = themes[idx] }
    }

    @objc private func lockColorChanged() {
        let primaryHex = Self.hexString(from: lockPrimaryColorWell.color)
        let accentHex = Self.hexString(from: lockAccentColorWell.color)
        store.update { config in
            config.lockScreen.customPrimaryHex = primaryHex
            config.lockScreen.customAccentHex = accentHex
            if config.lockScreen.backgroundStyle == .minimalDark {
                config.lockScreen.colorTheme = .custom
            }
        }
    }

    @objc private func lockSlidersChanged() {
        let blur = round(lockBlurSlider.doubleValue) / 100.0
        let dim = round(lockDimSlider.doubleValue) / 100.0
        lockBlurValueLabel.stringValue = "\(Int(round(blur * 100)))%"
        lockDimValueLabel.stringValue = "\(Int(round(dim * 100)))%"
        store.update { config in
            config.lockScreen.blurIntensity = blur
            config.lockScreen.dimIntensity = dim
        }
    }

    @objc private func chooseLockImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.beginSheetModal(for: self) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            self.store.update { config in
                config.lockScreen.backgroundStyle = .customImage
                config.lockScreen.customImagePath = url.path
            }
        }
    }

    @objc private func clearLockImage() {
        store.update { $0.lockScreen.customImagePath = "" }
    }

    private static func hexString(from color: NSColor) -> String {
        let srgb = color.usingColorSpace(.sRGB) ?? color
        return LockScreenRGBColor(
            red: Double(srgb.redComponent),
            green: Double(srgb.greenComponent),
            blue: Double(srgb.blueComponent)
        ).hexString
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
        lockHotkeyButton.title = L10n.t("请按键...", "Press key...")
        hotkeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.recordingHotkey else { return event }
            if event.keyCode == 53 {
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
        accessibilityStatusLabel.stringValue = axGranted
            ? L10n.t("辅助功能：已授权", "Accessibility: Granted")
            : L10n.t("辅助功能：未授权", "Accessibility: Not Granted")
        accessibilityStatusLabel.textColor = axGranted ? .systemGreen : .systemOrange
        let fdaGranted = PermissionHelper.hasFullDiskAccess()
        fullDiskStatusLabel.stringValue = fdaGranted
            ? L10n.t("完全磁盘访问：已授权", "Full Disk Access: Granted")
            : L10n.t("完全磁盘访问：未授权（推荐）", "Full Disk Access: Optional")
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

