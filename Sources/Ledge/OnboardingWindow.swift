import AppKit
import ApplicationServices
import LedgeCore

final class OnboardingWindow: NSWindow, NSWindowDelegate {
    var onComplete: (() -> Void)?
    var onOpenSettings: (() -> Void)?

    private let store: TaskbarStore
    private let dockStatusBadge = NSTextField(labelWithString: "")
    private let dockDetailLabel = NSTextField(labelWithString: "")
    private let dockLeftBtn = NSButton()
    private let dockRightBtn = NSButton()
    private let dockRestoreBtn = NSButton()

    private let axStatusBadge = NSTextField(labelWithString: "")
    private let fdaStatusBadge = NSTextField(labelWithString: "")
    private let tilingSwitch = NSSwitch()
    private let finishButton = NSButton()
    private var refreshTimer: Timer?

    init(store: TaskbarStore) {
        self.store = store
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 590, height: 610),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        delegate = self
        title = "欢迎使用 Ledge"
        isReleasedWhenClosed = false
        buildUI()
        refreshLiveStatus()
    }

    func present() {
        refreshLiveStatus()
        startPolling()
        center()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
        orderFrontRegardless()
    }

    func dismissAndStop() {
        stopPolling()
        orderOut(nil)
        if AXIsProcessTrusted() {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    func windowWillClose(_ notification: Notification) {
        stopPolling()
        if AXIsProcessTrusted() {
            store.update { $0.hasCompletedOnboarding = true }
            NSApp.setActivationPolicy(.accessory)
        }
    }

    func refreshLiveStatus() {
        // 1. Dock status
        let dock = DockHelper.currentSnapshot()
        dockDetailLabel.stringValue = dock.statusSummary
        if dock.isRecommendedForLedge {
            dockStatusBadge.stringValue = "已优化 ✓"
            dockStatusBadge.textColor = .systemGreen
        } else {
            dockStatusBadge.stringValue = "建议调整"
            dockStatusBadge.textColor = .systemOrange
        }
        dockRestoreBtn.title = DockHelper.hasSavedBackup ? "恢复原状" : "恢复底部常驻"

        // 2. Permissions & Tiling
        let axGranted = AXIsProcessTrusted()
        axStatusBadge.stringValue = axGranted ? "已授权 ✓" : "必需 · 未授权"
        axStatusBadge.textColor = axGranted ? .systemGreen : .systemOrange

        let fdaGranted = PermissionHelper.hasFullDiskAccess()
        fdaStatusBadge.stringValue = fdaGranted ? "已授权 ✓" : "可选 · 推荐开启"
        fdaStatusBadge.textColor = fdaGranted ? .systemGreen : .secondaryLabelColor

        tilingSwitch.state = PermissionHelper.isNativeEdgeTilingDisabled() ? .on : .off
        finishButton.title = axGranted ? "完成并开始使用" : "稍后完成"
    }

    private func startPolling() {
        stopPolling()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.refreshLiveStatus()
        }
        refreshTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopPolling() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    // MARK: - UI Construction

    private func buildUI() {
        let root = NSView(frame: CGRect(x: 0, y: 0, width: 590, height: 610))
        let contentWidth: CGFloat = 542

        // Header
        let iconView = NSImageView()
        iconView.image = NSApp.applicationIconImage
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 48),
            iconView.heightAnchor.constraint(equalToConstant: 48)
        ])

        let heading = NSTextField(labelWithString: "欢迎使用 Ledge")
        heading.font = .systemFont(ofSize: 20, weight: .semibold)
        let subheading = NSTextField(labelWithString: "花 30 秒完成基础配置，让 macOS 拥有顺手的 Windows 风格底部任务栏与窗口管理")
        subheading.font = .systemFont(ofSize: 12.5)
        subheading.textColor = .secondaryLabelColor

        let titleCol = NSStackView(views: [heading, subheading])
        titleCol.orientation = .vertical
        titleCol.alignment = .leading
        titleCol.spacing = 3

        let headerRow = NSStackView(views: [iconView, titleCol])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 14
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        // Card 1: macOS Native Dock
        let dockCard = makeCard(width: contentWidth)
        let dockTitle = NSTextField(labelWithString: "1. 隐藏 macOS 原生程序坞（Dock）")
        dockTitle.font = .systemFont(ofSize: 13.5, weight: .semibold)
        dockStatusBadge.font = .systemFont(ofSize: 12, weight: .semibold)
        let dockHead = makeHRow(left: dockTitle, right: dockStatusBadge, width: contentWidth - 28)

        let dockDesc = NSTextField(wrappingLabelWithString: "Ledge 会在屏幕底部常驻任务栏。建议将系统原生程序坞移至屏幕左侧或右侧并开启自动隐藏，避免与底部任务栏重叠（会自动备份原设置，随时可恢复）。")
        dockDesc.font = .systemFont(ofSize: 12)
        dockDesc.textColor = .secondaryLabelColor
        dockDesc.translatesAutoresizingMaskIntoConstraints = false
        dockDesc.widthAnchor.constraint(equalToConstant: contentWidth - 28).isActive = true

        dockDetailLabel.font = .systemFont(ofSize: 12, weight: .medium)
        dockDetailLabel.textColor = .labelColor

        dockLeftBtn.title = "移到左侧并自动隐藏"
        dockLeftBtn.bezelStyle = .rounded
        dockLeftBtn.target = self
        dockLeftBtn.action = #selector(moveDockLeft)

        dockRightBtn.title = "移到右侧并自动隐藏"
        dockRightBtn.bezelStyle = .rounded
        dockRightBtn.target = self
        dockRightBtn.action = #selector(moveDockRight)

        dockRestoreBtn.title = "恢复原状"
        dockRestoreBtn.bezelStyle = .rounded
        dockRestoreBtn.target = self
        dockRestoreBtn.action = #selector(restoreDock)

        let dockBtns = NSStackView(views: [dockLeftBtn, dockRightBtn, dockRestoreBtn, NSView()])
        dockBtns.orientation = .horizontal
        dockBtns.spacing = 8
        dockBtns.translatesAutoresizingMaskIntoConstraints = false
        dockBtns.widthAnchor.constraint(equalToConstant: contentWidth - 28).isActive = true

        dockCard.addArrangedSubview(dockHead)
        dockCard.addArrangedSubview(dockDesc)
        dockCard.addArrangedSubview(dockDetailLabel)
        dockCard.addArrangedSubview(dockBtns)

        // Card 2: Permissions & Edge-Tiling Conflict
        let permCard = makeCard(width: contentWidth)
        let permTitle = NSTextField(labelWithString: "2. 系统权限与窗口体验")
        permTitle.font = .systemFont(ofSize: 13.5, weight: .semibold)
        permCard.addArrangedSubview(permTitle)

        // 2a. Accessibility row
        let axLabel = NSTextField(labelWithString: "辅助功能权限（读取窗口列表与控制窗口必需）")
        axLabel.font = .systemFont(ofSize: 12.5)
        axStatusBadge.font = .systemFont(ofSize: 12, weight: .semibold)
        let axBtn = NSButton(title: "打开设置", target: self, action: #selector(openAccessibility))
        axBtn.bezelStyle = .rounded
        let axRight = NSStackView(views: [axStatusBadge, axBtn])
        axRight.orientation = .horizontal
        axRight.alignment = .centerY
        axRight.spacing = 10
        permCard.addArrangedSubview(makeHRow(left: axLabel, right: axRight, width: contentWidth - 28))

        // 2b. Full Disk Access row
        let fdaLabel = NSTextField(labelWithString: "完全磁盘访问（启动器读取最近文件免重复弹窗）")
        fdaLabel.font = .systemFont(ofSize: 12.5)
        fdaStatusBadge.font = .systemFont(ofSize: 12, weight: .medium)
        let fdaBtn = NSButton(title: "打开设置", target: self, action: #selector(openFullDiskAccess))
        fdaBtn.bezelStyle = .rounded
        let revealBtn = NSButton(title: "定位应用", target: self, action: #selector(revealApp))
        revealBtn.bezelStyle = .rounded
        revealBtn.toolTip = "在访达中选中 Ledge.app，可直接拖入系统权限列表"
        let fdaRight = NSStackView(views: [fdaStatusBadge, fdaBtn, revealBtn])
        fdaRight.orientation = .horizontal
        fdaRight.alignment = .centerY
        fdaRight.spacing = 6
        permCard.addArrangedSubview(makeHRow(left: fdaLabel, right: fdaRight, width: contentWidth - 28))

        // 2c. Disable macOS native edge tiling
        let tilingLabel = NSTextField(labelWithString: "禁用 macOS 原生拖边平铺（防止与 Ledge 分栏冲突）")
        tilingLabel.font = .systemFont(ofSize: 12.5)
        tilingSwitch.target = self
        tilingSwitch.action = #selector(toggleNativeTiling)
        permCard.addArrangedSubview(makeHRow(left: tilingLabel, right: tilingSwitch, width: contentWidth - 28))

        // Card 3: Quick Tips
        let tipsCard = makeCard(width: contentWidth)
        let tipsTitle = NSTextField(labelWithString: "3. 快速上手")
        tipsTitle.font = .systemFont(ofSize: 13.5, weight: .semibold)
        let hotkeyText = store.configuration.lockScreen.hotkey.displayString
        let tipsText = NSTextField(wrappingLabelWithString: [
            "• 任务栏与启动器固定应用彼此独立；按住底部固定图标可直接拖拽排序，右键任务栏可随时开关时钟秒数与右上角按钮。",
            "• 拖窗口到屏幕顶边最大化、拖到左右边缘半屏分栏；从最大化标题栏向下拖即可自动缩回原尺寸。",
            "• 按 \(hotkeyText) 进入 Windows 风格常亮隐私锁屏（防休眠、防误触，后台任务与 Agent 持续运行，支持触控 ID 或密码解锁）。"
        ].joined(separator: "\n"))
        tipsText.font = .systemFont(ofSize: 12)
        tipsText.textColor = .secondaryLabelColor
        tipsText.translatesAutoresizingMaskIntoConstraints = false
        tipsText.widthAnchor.constraint(equalToConstant: contentWidth - 28).isActive = true
        tipsCard.addArrangedSubview(tipsTitle)
        tipsCard.addArrangedSubview(tipsText)

        // Footer buttons
        let settingsBtn = NSButton(title: "打开详细设置...", target: self, action: #selector(openSettingsClicked))
        settingsBtn.bezelStyle = .rounded

        finishButton.title = "完成并开始使用"
        finishButton.bezelStyle = .rounded
        finishButton.keyEquivalent = "\r"
        finishButton.target = self
        finishButton.action = #selector(finishClicked)

        let footerRow = NSStackView(views: [settingsBtn, NSView(), finishButton])
        footerRow.orientation = .horizontal
        footerRow.alignment = .centerY
        footerRow.translatesAutoresizingMaskIntoConstraints = false
        footerRow.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true

        let mainStack = NSStackView(views: [headerRow, dockCard, permCard, tipsCard, footerRow])
        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 14
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(mainStack)

        NSLayoutConstraint.activate([
            mainStack.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            mainStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            mainStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24)
        ])

        contentView = root
    }

    private func makeCard(width: CGFloat) -> NSStackView {
        let card = NSStackView()
        card.orientation = .vertical
        card.alignment = .leading
        card.spacing = 8
        card.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        card.wantsLayer = true
        card.layer?.cornerRadius = 10
        card.layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.75).cgColor
        card.layer?.borderWidth = 1
        card.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor
        card.translatesAutoresizingMaskIntoConstraints = false
        card.widthAnchor.constraint(equalToConstant: width).isActive = true
        return card
    }

    private func makeHRow(left: NSView, right: NSView, width: CGFloat) -> NSView {
        let row = NSStackView(views: [left, NSView(), right])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        row.widthAnchor.constraint(equalToConstant: width).isActive = true
        return row
    }

    // MARK: - Actions

    @objc private func moveDockLeft() {
        setDockButtonsEnabled(false)
        DockHelper.moveToSideAndAutoHide(.left) { [weak self] in
            self?.setDockButtonsEnabled(true)
            self?.refreshLiveStatus()
        }
    }

    @objc private func moveDockRight() {
        setDockButtonsEnabled(false)
        DockHelper.moveToSideAndAutoHide(.right) { [weak self] in
            self?.setDockButtonsEnabled(true)
            self?.refreshLiveStatus()
        }
    }

    @objc private func restoreDock() {
        setDockButtonsEnabled(false)
        DockHelper.restoreOriginalOrBottom { [weak self] in
            self?.setDockButtonsEnabled(true)
            self?.refreshLiveStatus()
        }
    }

    private func setDockButtonsEnabled(_ enabled: Bool) {
        dockLeftBtn.isEnabled = enabled
        dockRightBtn.isEnabled = enabled
        dockRestoreBtn.isEnabled = enabled
    }

    @objc private func openAccessibility() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        PermissionHelper.openPrivacyPane("Privacy_Accessibility")
    }

    @objc private func openFullDiskAccess() {
        PermissionHelper.openPrivacyPane("Privacy_AllFiles")
    }

    @objc private func revealApp() {
        PermissionHelper.revealAppInFinder()
    }

    @objc private func toggleNativeTiling() {
        PermissionHelper.setNativeEdgeTilingDisabled(tilingSwitch.state == .on) { [weak self] in
            self?.refreshLiveStatus()
        }
    }

    @objc private func openSettingsClicked() {
        store.update { $0.hasCompletedOnboarding = true }
        dismissAndStop()
        DispatchQueue.main.async { [weak self] in
            self?.onOpenSettings?()
        }
    }

    @objc private func finishClicked() {
        store.update { $0.hasCompletedOnboarding = true }
        dismissAndStop()
        onComplete?()
    }
}

