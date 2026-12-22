import AppKit
import QuartzCore
import LedgeCore

private enum AllAppsRowModel {
    case header(String)
    case app(InstalledAppInfo)
}

private enum RecommendedEntry {
    case app(bundleID: String, title: String, subtitle: String, url: URL?)
    case file(RecentFileItem)
}

final class StartMenuPanel: NSPanel, NSWindowDelegate, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    var onOpenSettings: (() -> Void)?
    var onLockScreen: (() -> Void)?
    var onAppLaunched: ((String?) -> Void)?
    var onDismissed: (() -> Void)?

    private let store: TaskbarStore
    private let panelSize = CGSize(width: 560, height: 590)
    private let searchField = NSTextField()
    private let clearSearchButton = StartClearButton()
    private let sectionTitleLabel = NSTextField(labelWithString: "已固定")
    private let modeButton = StartPillButton(title: "所有应用  ›")

    // Home view: Pinned grid + Recommended (independent of taskbar pins!)
    private let homeScrollView = NSScrollView()
    private let homeDocument = FlippedView()

    // All Apps / Search view: virtualized NSTableView (zero multi-thread icon storms)
    private let tableScrollView = NSScrollView()
    private let allAppsTable = NSTableView()

    private var allApps: [InstalledAppInfo] = []
    private var recentFiles: [RecentFileItem] = []
    private var tableRows: [AllAppsRowModel] = []
    private var showingAllApps = false
    private var outsideMonitor: Any?
    private var localMonitor: Any?
    private var lastDismissTime: CFAbsoluteTime = 0

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()

    init(store: TaskbarStore) {
        self.store = store
        super.init(
            contentRect: CGRect(origin: .zero, size: panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        delegate = self
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        title = "Ledge Launcher"
        buildUI()
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func toggle(anchorScreenRect: CGRect, on screen: NSScreen) {
        if isVisible {
            dismiss()
        } else if CACurrentMediaTime() - lastDismissTime >= 0.22 {
            present(anchorScreenRect: anchorScreenRect, on: screen)
        }
    }

    func present(anchorScreenRect: CGRect, on screen: NSScreen) {
        showingAllApps = false
        searchField.stringValue = ""
        clearSearchButton.isHidden = true

        let margin: CGFloat = 8
        let minX = screen.frame.minX + margin
        let maxX = max(minX, screen.frame.maxX - panelSize.width - margin)
        let x = min(max(anchorScreenRect.minX, minX), maxX)
        let y = min(anchorScreenRect.maxY + 10, screen.frame.maxY - panelSize.height - 36)
        setFrame(CGRect(x: round(x), y: round(y), width: panelSize.width, height: panelSize.height), display: true)

        reloadContent()
        AppRegistry.shared.installedApps { [weak self] apps in
            guard let self else { return }
            self.allApps = apps
            if self.isVisible && (self.showingAllApps || !self.searchField.stringValue.isEmpty) {
                self.reloadContent()
            }
        }
        AppRegistry.shared.recentFiles(limit: 6) { [weak self] files in
            guard let self else { return }
            self.recentFiles = files
            if self.isVisible && !self.showingAllApps && self.searchField.stringValue.isEmpty {
                self.reloadContent()
            }
        }

        installMonitors()
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
        makeFirstResponder(searchField)
    }

    func dismiss() {
        removeMonitors()
        guard isVisible else { return }
        lastDismissTime = CACurrentMediaTime()
        orderOut(nil)
        onDismissed?()
    }

    func windowDidResignKey(_ notification: Notification) {
        dismiss()
    }

    func controlTextDidChange(_ obj: Notification) {
        clearSearchButton.isHidden = searchField.stringValue.isEmpty
        reloadContent()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            if !searchField.stringValue.isEmpty {
                searchField.stringValue = ""
                clearSearchButton.isHidden = true
                reloadContent()
            } else {
                dismiss()
            }
            return true
        }
        guard !tableScrollView.isHidden, !tableRows.isEmpty else { return false }
        if commandSelector == #selector(NSResponder.moveDown(_:)) {
            selectNextAppRow(direction: 1)
            return true
        }
        if commandSelector == #selector(NSResponder.moveUp(_:)) {
            selectNextAppRow(direction: -1)
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            let row = allAppsTable.selectedRow
            if row >= 0, row < tableRows.count, case let .app(app) = tableRows[row] {
                launchInstalledApp(app)
                return true
            }
            if let first = tableRows.first(where: { if case .app = $0 { return true }; return false }),
               case let .app(app) = first {
                launchInstalledApp(app)
                return true
            }
        }
        return false
    }

    private func selectNextAppRow(direction: Int) {
        var idx = allAppsTable.selectedRow
        if idx < 0 { idx = direction > 0 ? -1 : tableRows.count }
        while true {
            idx += direction
            guard idx >= 0 && idx < tableRows.count else { break }
            if case .app = tableRows[idx] {
                allAppsTable.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
                allAppsTable.scrollRowToVisible(idx)
                break
            }
        }
    }

    private func launchInstalledApp(_ app: InstalledAppInfo) {
        store.recordStartLaunch(bundleID: app.bundleID)
        dismiss()
        AppRegistry.shared.launch(url: app.url)
        onAppLaunched?(app.bundleID.isEmpty ? nil : app.bundleID)
    }

    private func launchBundle(_ bundleID: String, action: PinnedAppAction = .launchOrActivate) {
        store.recordStartLaunch(bundleID: bundleID)
        dismiss()
        AppRegistry.shared.launch(bundleID: bundleID, action: action)
        onAppLaunched?(bundleID)
    }

    private func openFile(_ item: RecentFileItem) {
        dismiss()
        AppRegistry.shared.openItem(url: item.url)
    }

    private func buildUI() {
        let effect = NSVisualEffectView(frame: CGRect(origin: .zero, size: panelSize))
        effect.autoresizingMask = [.width, .height]
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 16
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 1
        effect.layer?.borderColor = NSColor.white.withAlphaComponent(0.09).cgColor

        let root = NSView(frame: CGRect(origin: .zero, size: panelSize))
        root.autoresizingMask = [.width, .height]

        // 1. Search bar
        let searchContainer = NSView()
        searchContainer.wantsLayer = true
        searchContainer.layer?.cornerRadius = 18
        searchContainer.layer?.borderWidth = 1
        searchContainer.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.16).cgColor
        searchContainer.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
        searchContainer.translatesAutoresizingMaskIntoConstraints = false

        let searchIcon = NSImageView()
        searchIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "Search")?
            .withSymbolConfiguration(.init(pointSize: 13.5, weight: .medium))
        searchIcon.contentTintColor = .secondaryLabelColor
        searchIcon.translatesAutoresizingMaskIntoConstraints = false

        searchField.placeholderString = "搜索应用..."
        searchField.isBordered = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.font = .systemFont(ofSize: 13.5)
        searchField.textColor = .labelColor
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false

        clearSearchButton.isHidden = true
        clearSearchButton.onClick = { [weak self] in
            guard let self else { return }
            self.searchField.stringValue = ""
            self.clearSearchButton.isHidden = true
            self.reloadContent()
            self.makeFirstResponder(self.searchField)
        }

        searchContainer.addSubview(searchIcon)
        searchContainer.addSubview(searchField)
        searchContainer.addSubview(clearSearchButton)

        // 2. Section header ("已固定" + "所有应用 ›")
        sectionTitleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        sectionTitleLabel.textColor = .labelColor
        sectionTitleLabel.translatesAutoresizingMaskIntoConstraints = false

        modeButton.onClick = { [weak self] in
            guard let self else { return }
            self.showingAllApps.toggle()
            self.reloadContent()
        }

        let headerRow = NSStackView(views: [sectionTitleLabel, NSView(), modeButton])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        // 3a. Home ScrollView (Start-pinned grid + Recommended)
        homeScrollView.drawsBackground = false
        homeScrollView.borderType = .noBorder
        homeScrollView.hasVerticalScroller = true
        homeScrollView.autohidesScrollers = true
        homeScrollView.documentView = homeDocument
        homeScrollView.translatesAutoresizingMaskIntoConstraints = false

        // 3b. Virtualized All-Apps / Search TableView
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("StartAppRow"))
        col.width = panelSize.width - 44
        allAppsTable.addTableColumn(col)
        allAppsTable.headerView = nil
        allAppsTable.backgroundColor = .clear
        allAppsTable.selectionHighlightStyle = .regular
        allAppsTable.intercellSpacing = NSSize(width: 0, height: 2)
        allAppsTable.dataSource = self
        allAppsTable.delegate = self
        allAppsTable.target = self
        allAppsTable.action = #selector(tableRowClicked)

        tableScrollView.drawsBackground = false
        tableScrollView.borderType = .noBorder
        tableScrollView.hasVerticalScroller = true
        tableScrollView.autohidesScrollers = true
        tableScrollView.documentView = allAppsTable
        tableScrollView.isHidden = true
        tableScrollView.translatesAutoresizingMaskIntoConstraints = false

        // 4. Footer bar (User profile left; folders + settings + Power button right — Windows 11 layout)
        let footerSeparator = NSView()
        footerSeparator.wantsLayer = true
        footerSeparator.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
        footerSeparator.translatesAutoresizingMaskIntoConstraints = false

        let footer = NSView()
        footer.wantsLayer = true
        footer.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.04).cgColor
        footer.translatesAutoresizingMaskIntoConstraints = false

        let userPill = StartUserPillView(name: NSFullUserName().isEmpty ? NSUserName() : NSFullUserName())
        userPill.onClick = { [weak self, weak userPill] in
            guard let self, let userPill else { return }
            self.showUserMenu(anchor: userPill)
        }

        let docsBtn = StartFooterIconButton(symbol: "doc", tooltip: "文稿") { [weak self] in
            self?.dismiss()
            NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents"))
        }
        let downloadsBtn = StartFooterIconButton(symbol: "arrow.down.circle", tooltip: "下载") { [weak self] in
            self?.dismiss()
            NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads"))
        }
        let sysSettingsBtn = StartFooterIconButton(symbol: "gearshape", tooltip: "系统设置") { [weak self] in
            self?.launchBundle("com.apple.systempreferences")
        }
        let taskbarSettingsBtn = StartFooterIconButton(symbol: "slider.horizontal.3", tooltip: "任务栏设置") { [weak self] in
            self?.dismiss()
            DispatchQueue.main.async { self?.onOpenSettings?() }
        }
        let powerBtn = StartFooterIconButton(symbol: "power", tooltip: "电源") {}
        powerBtn.onClickAnchor = { [weak self, weak powerBtn] in
            guard let self, let powerBtn else { return }
            self.showPowerMenu(anchor: powerBtn)
        }

        let footerRight = NSStackView(views: [docsBtn, downloadsBtn, sysSettingsBtn, taskbarSettingsBtn, powerBtn])
        footerRight.orientation = .horizontal
        footerRight.alignment = .centerY
        footerRight.spacing = 4
        footerRight.translatesAutoresizingMaskIntoConstraints = false

        footer.addSubview(userPill)
        footer.addSubview(footerRight)

        root.addSubview(searchContainer)
        root.addSubview(headerRow)
        root.addSubview(homeScrollView)
        root.addSubview(tableScrollView)
        root.addSubview(footerSeparator)
        root.addSubview(footer)
        effect.addSubview(root)
        contentView = effect

        NSLayoutConstraint.activate([
            searchContainer.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            searchContainer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            searchContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            searchContainer.heightAnchor.constraint(equalToConstant: 36),

            searchIcon.leadingAnchor.constraint(equalTo: searchContainer.leadingAnchor, constant: 13),
            searchIcon.centerYAnchor.constraint(equalTo: searchContainer.centerYAnchor),
            searchIcon.widthAnchor.constraint(equalToConstant: 16),
            searchIcon.heightAnchor.constraint(equalToConstant: 16),

            searchField.leadingAnchor.constraint(equalTo: searchIcon.trailingAnchor, constant: 8),
            searchField.trailingAnchor.constraint(equalTo: clearSearchButton.leadingAnchor, constant: -6),
            searchField.centerYAnchor.constraint(equalTo: searchContainer.centerYAnchor),

            clearSearchButton.trailingAnchor.constraint(equalTo: searchContainer.trailingAnchor, constant: -10),
            clearSearchButton.centerYAnchor.constraint(equalTo: searchContainer.centerYAnchor),

            headerRow.topAnchor.constraint(equalTo: searchContainer.bottomAnchor, constant: 16),
            headerRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 28),
            headerRow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -28),

            homeScrollView.topAnchor.constraint(equalTo: headerRow.bottomAnchor, constant: 10),
            homeScrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            homeScrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            homeScrollView.bottomAnchor.constraint(equalTo: footerSeparator.topAnchor, constant: -6),

            tableScrollView.topAnchor.constraint(equalTo: headerRow.bottomAnchor, constant: 10),
            tableScrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            tableScrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            tableScrollView.bottomAnchor.constraint(equalTo: footerSeparator.topAnchor, constant: -6),

            footerSeparator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footerSeparator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footerSeparator.heightAnchor.constraint(equalToConstant: 1),
            footerSeparator.bottomAnchor.constraint(equalTo: footer.topAnchor),

            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: 54),

            userPill.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 20),
            userPill.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            footerRight.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -20),
            footerRight.centerYAnchor.constraint(equalTo: footer.centerYAnchor)
        ])
    }

    private func reloadContent() {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            sectionTitleLabel.stringValue = "搜索结果"
            modeButton.isHidden = true
            homeScrollView.isHidden = true
            tableScrollView.isHidden = false
            let matches = allApps.filter { app in
                app.name.localizedCaseInsensitiveContains(query)
                    || app.englishName.localizedCaseInsensitiveContains(query)
                    || app.bundleID.localizedCaseInsensitiveContains(query)
            }
            tableRows = matches.map { .app($0) }
            allAppsTable.reloadData()
            if !tableRows.isEmpty {
                allAppsTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            }
            return
        }

        modeButton.isHidden = false
        if showingAllApps {
            sectionTitleLabel.stringValue = "所有应用"
            modeButton.setTitle("‹  返回")
            homeScrollView.isHidden = true
            tableScrollView.isHidden = false
            buildGroupedAllAppsRows()
            allAppsTable.reloadData()
            allAppsTable.deselectAll(nil)
        } else {
            sectionTitleLabel.stringValue = "已固定"
            modeButton.setTitle("所有应用  ›")
            tableScrollView.isHidden = true
            homeScrollView.isHidden = false
            buildHomeContent()
        }
    }

    private func buildHomeContent() {
        for sub in homeDocument.subviews { sub.removeFromSuperview() }
        let width = panelSize.width - 40
        let cols = 6
        let cellWidth = floor(width / CGFloat(cols))
        let cellHeight: CGFloat = 82
        var y: CGFloat = 2

        let startPinned = store.configuration.startPinnedApps
        if startPinned.isEmpty {
            let hint = NSTextField(labelWithString: "暂无固定到“开始”屏幕的应用，可在“所有应用”中右键固定")
            hint.font = .systemFont(ofSize: 12)
            hint.textColor = .secondaryLabelColor
            hint.frame = CGRect(x: 8, y: y + 18, width: width - 16, height: 20)
            homeDocument.addSubview(hint)
            y += 66
        } else {
            for (index, bundleID) in startPinned.enumerated() {
                let row = index / cols
                let col = index % cols
                let name = AppRegistry.shared.displayName(forBundleID: bundleID)
                let icon = AppRegistry.shared.icon(forBundleID: bundleID)
                let tile = StartGridTileView(
                    title: name,
                    icon: icon,
                    frame: CGRect(x: CGFloat(col) * cellWidth, y: y + CGFloat(row) * cellHeight, width: cellWidth, height: cellHeight)
                )
                tile.onClick = { [weak self] in
                    self?.launchBundle(bundleID)
                }
                tile.onRightClick = { [weak self, weak tile] in
                    guard let self, let tile else { return }
                    self.showAppMenu(
                        bundleID: bundleID,
                        url: AppRegistry.shared.appURL(forBundleID: bundleID),
                        fromStartPinnedGrid: true,
                        anchor: tile
                    )
                }
                homeDocument.addSubview(tile)
            }
            let rows = Int(ceil(Double(startPinned.count) / Double(cols)))
            y += CGFloat(rows) * cellHeight + 16
        }

        // Windows 11 "推荐的项目" (Recommended: recent apps + recent files in 2 columns)
        let recHeader = NSTextField(labelWithString: "推荐的项目")
        recHeader.font = .systemFont(ofSize: 13, weight: .semibold)
        recHeader.textColor = .labelColor
        recHeader.frame = CGRect(x: 8, y: y, width: width - 16, height: 20)
        homeDocument.addSubview(recHeader)
        y += 28

        var recommended: [RecommendedEntry] = []
        for bid in store.configuration.recentStartApps.prefix(2) {
            let name = AppRegistry.shared.displayName(forBundleID: bid)
            recommended.append(.app(bundleID: bid, title: name, subtitle: "最近打开的应用", url: AppRegistry.shared.appURL(forBundleID: bid)))
        }
        let remainingSlots = max(0, 6 - recommended.count)
        for file in recentFiles.prefix(remainingSlots) {
            recommended.append(.file(file))
        }

        if recommended.isEmpty {
            let empty = NSTextField(labelWithString: "打开应用或文档后，最近项目会显示在这里")
            empty.font = .systemFont(ofSize: 12)
            empty.textColor = .secondaryLabelColor
            empty.frame = CGRect(x: 8, y: y + 8, width: width - 16, height: 18)
            homeDocument.addSubview(empty)
            y += 42
        } else {
            let colGap: CGFloat = 10
            let recWidth = floor((width - colGap) / 2)
            let recHeight: CGFloat = 52
            for (idx, entry) in recommended.enumerated() {
                let row = idx / 2
                let col = idx % 2
                let frame = CGRect(x: CGFloat(col) * (recWidth + colGap), y: y + CGFloat(row) * (recHeight + 4), width: recWidth, height: recHeight)
                switch entry {
                case let .app(bundleID, title, subtitle, url):
                    let card = StartRecommendedRowView(
                        title: title,
                        subtitle: subtitle,
                        icon: AppRegistry.shared.icon(forBundleID: bundleID),
                        frame: frame
                    )
                    card.onClick = { [weak self] in self?.launchBundle(bundleID) }
                    card.onRightClick = { [weak self, weak card] in
                        guard let self, let card else { return }
                        self.showAppMenu(bundleID: bundleID, url: url, fromStartPinnedGrid: false, anchor: card)
                    }
                    homeDocument.addSubview(card)
                case let .file(file):
                    let rel = Self.relativeFormatter.localizedString(for: file.modifiedAt, relativeTo: Date())
                    let card = StartRecommendedRowView(
                        title: file.name,
                        subtitle: "\(file.folderLabel) · \(rel)",
                        icon: AppRegistry.shared.icon(forURL: file.url),
                        frame: frame
                    )
                    card.onClick = { [weak self] in self?.openFile(file) }
                    card.onRightClick = { [weak self, weak card] in
                        guard let self, let card else { return }
                        self.showFileMenu(file, anchor: card)
                    }
                    homeDocument.addSubview(card)
                }
            }
            let recRows = Int(ceil(Double(recommended.count) / 2.0))
            y += CGFloat(recRows) * (recHeight + 4) + 10
        }

        homeDocument.frame = CGRect(x: 0, y: 0, width: width, height: max(y, homeScrollView.bounds.height))
        homeScrollView.contentView.scroll(to: .zero)
    }

    private func buildGroupedAllAppsRows() {
        var grouped: [String: [InstalledAppInfo]] = [:]
        for app in allApps {
            let key = sectionKey(for: app.name)
            grouped[key, default: []].append(app)
        }
        let sortedKeys = grouped.keys.sorted { lhs, rhs in
            if lhs == "#" { return false }
            if rhs == "#" { return true }
            return lhs < rhs
        }
        var rows: [AllAppsRowModel] = []
        for key in sortedKeys {
            rows.append(.header(key))
            for app in (grouped[key] ?? []) {
                rows.append(.app(app))
            }
        }
        tableRows = rows
    }

    private func sectionKey(for name: String) -> String {
        guard let first = name.trimmingCharacters(in: .whitespacesAndNewlines).first else { return "#" }
        let s = String(first).uppercased()
        if let scalar = s.unicodeScalars.first, scalar.value >= 65 && scalar.value <= 90 { return s }
        let mutable = NSMutableString(string: String(first)) as CFMutableString
        if CFStringTransform(mutable, nil, kCFStringTransformToLatin, false),
           let latinFirst = (mutable as String).uppercased().first,
           let scalar = String(latinFirst).unicodeScalars.first,
           scalar.value >= 65 && scalar.value <= 90 {
            return String(latinFirst)
        }
        return "#"
    }

    // MARK: - NSTableViewDataSource / NSTableViewDelegate

    func numberOfRows(in tableView: NSTableView) -> Int { tableRows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch tableRows[row] {
        case .header: return 26
        case .app: return 40
        }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .app = tableRows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch tableRows[row] {
        case let .header(letter):
            let id = NSUserInterfaceItemIdentifier("StartHeaderCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? {
                let c = NSTableCellView()
                c.identifier = id
                let tf = NSTextField(labelWithString: "")
                tf.font = .systemFont(ofSize: 12, weight: .bold)
                tf.textColor = .secondaryLabelColor
                tf.frame = CGRect(x: 12, y: 4, width: 120, height: 18)
                c.textField = tf
                c.addSubview(tf)
                return c
            }()
            cell.textField?.stringValue = letter
            return cell

        case let .app(app):
            let id = NSUserInterfaceItemIdentifier("StartAppCell")
            let rowView = (tableView.makeView(withIdentifier: id, owner: self) as? StartTableAppRowView) ?? {
                let v = StartTableAppRowView()
                v.identifier = id
                return v
            }()
            let startPinned = !app.bundleID.isEmpty && store.isStartPinned(app.bundleID)
            rowView.configure(app: app, icon: AppRegistry.shared.icon(forURL: app.url), startPinned: startPinned)
            rowView.onClick = { [weak self] in self?.launchInstalledApp(app) }
            rowView.onToggleStartPin = { [weak self] in
                guard let self, !app.bundleID.isEmpty else { return }
                self.store.toggleStartPin(bundleID: app.bundleID)
                self.allAppsTable.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0))
            }
            rowView.onRightClick = { [weak self, weak rowView] in
                guard let self, let rowView else { return }
                self.showAppMenu(bundleID: app.bundleID, url: app.url, fromStartPinnedGrid: false, anchor: rowView)
            }
            return rowView
        }
    }

    @objc private func tableRowClicked() {
        let row = allAppsTable.clickedRow
        guard row >= 0, row < tableRows.count, case let .app(app) = tableRows[row] else { return }
        launchInstalledApp(app)
    }

    // MARK: - Context & Power Menus

    private func showAppMenu(bundleID: String, url: URL?, fromStartPinnedGrid: Bool, anchor: NSView) {
        let menu = NSMenu()
        menu.addItem(makeMenuItem("打开") { [weak self] in
            if let url {
                self?.store.recordStartLaunch(bundleID: bundleID)
                self?.dismiss()
                AppRegistry.shared.launch(url: url)
                self?.onAppLaunched?(bundleID.isEmpty ? nil : bundleID)
            } else {
                self?.launchBundle(bundleID)
            }
        })

        if !bundleID.isEmpty {
            menu.addItem(.separator())
            let inStart = store.isStartPinned(bundleID)
            menu.addItem(makeMenuItem(inStart ? "从“开始”屏幕取消固定" : "固定到“开始”屏幕") { [weak self] in
                self?.store.toggleStartPin(bundleID: bundleID)
                self?.reloadContent()
            })
            if fromStartPinnedGrid && inStart {
                menu.addItem(makeMenuItem("移到“开始”屏幕顶部") { [weak self] in
                    self?.store.moveStartPinnedToTop(bundleID: bundleID)
                    self?.reloadContent()
                })
            }
            let inTaskbar = store.isPinned(bundleID)
            menu.addItem(makeMenuItem(inTaskbar ? "从任务栏取消固定" : "固定到任务栏") { [weak self] in
                self?.store.togglePin(bundleID: bundleID)
            })
        }

        if let url {
            menu.addItem(.separator())
            menu.addItem(makeMenuItem("在访达中显示") { [weak self] in
                self?.dismiss()
                NSWorkspace.shared.activateFileViewerSelecting([url])
            })
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 8, y: anchor.bounds.height), in: anchor)
    }

    private func showFileMenu(_ file: RecentFileItem, anchor: NSView) {
        let menu = NSMenu()
        menu.addItem(makeMenuItem("打开") { [weak self] in self?.openFile(file) })
        menu.addItem(makeMenuItem("在访达中显示") { [weak self] in
            self?.dismiss()
            NSWorkspace.shared.activateFileViewerSelecting([file.url])
        })
        menu.popUp(positioning: nil, at: NSPoint(x: 8, y: anchor.bounds.height), in: anchor)
    }

    private func showUserMenu(anchor: NSView) {
        let menu = NSMenu()
        menu.addItem(makeMenuItem("打开个人主目录") { [weak self] in
            self?.dismiss()
            NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser)
        })
        menu.addItem(makeMenuItem("隐私锁屏（保持后台运行）") { [weak self] in
            self?.dismiss()
            DispatchQueue.main.async { self?.onLockScreen?() }
        })
        menu.addItem(makeMenuItem("系统锁屏") { [weak self] in
            self?.dismiss()
            self?.runSystemAction(.lockScreen)
        })
        popUpAbove(menu, anchor: anchor, x: 0)
    }

    private func showPowerMenu(anchor: NSView) {
        let menu = NSMenu()
        let hotkeyText = store.configuration.lockScreen.hotkey.displayString
        menu.addItem(makeMenuItem("隐私锁屏（\(hotkeyText) · 保持唤醒）") { [weak self] in
            self?.dismiss()
            DispatchQueue.main.async { self?.onLockScreen?() }
        })
        menu.addItem(makeMenuItem("系统锁屏（休眠显示器）") { [weak self] in
            self?.dismiss()
            self?.runSystemAction(.lockScreen)
        })
        menu.addItem(makeMenuItem("睡眠") { [weak self] in
            self?.dismiss()
            self?.runSystemAction(.sleep)
        })
        menu.addItem(.separator())
        menu.addItem(makeMenuItem("重新启动…") { [weak self] in
            self?.dismiss()
            self?.runSystemAction(.restart)
        })
        menu.addItem(makeMenuItem("关机…") { [weak self] in
            self?.dismiss()
            self?.runSystemAction(.shutDown)
        })
        menu.update()
        let x = anchor.bounds.width - menu.size.width
        popUpAbove(menu, anchor: anchor, x: x)
    }

    private func popUpAbove(_ menu: NSMenu, anchor: NSView, x: CGFloat) {
        menu.update()
        let y = anchor.bounds.height + 6 + menu.size.height
        menu.popUp(positioning: nil, at: NSPoint(x: x, y: y), in: anchor)
    }

    private enum PowerAction { case lockScreen, sleep, restart, shutDown }

    private func runSystemAction(_ action: PowerAction) {
        switch action {
        case .lockScreen:
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
            p.arguments = ["displaysleepnow"]
            try? p.run()
        case .sleep:
            runAppleScript("tell application \"System Events\" to sleep")
        case .restart:
            runAppleScript("tell application \"loginwindow\" to «event aevtrrst»")
        case .shutDown:
            runAppleScript("tell application \"loginwindow\" to «event aevtrsdn»")
        }
    }

    private func runAppleScript(_ source: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", source]
        try? p.run()
    }

    private func makeMenuItem(_ title: String, handler: @escaping () -> Void) -> NSMenuItem {
        let box = StartMenuActionBox(handler)
        let item = NSMenuItem(title: title, action: #selector(StartMenuActionBox.invoke(_:)), keyEquivalent: "")
        item.target = box
        item.representedObject = box
        return item
    }

    private func installMonitors() {
        removeMonitors()
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.isVisible else { return }
            if !self.frame.contains(NSEvent.mouseLocation) { self.dismiss() }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, self.isVisible else { return event }
            if event.keyCode == 53 {
                self.dismiss()
                return nil
            }
            return event
        }
    }

    private func removeMonitors() {
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        outsideMonitor = nil
        localMonitor = nil
    }
}

private final class StartMenuActionBox: NSObject {
    private let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @objc func invoke(_ sender: Any?) { handler() }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

private final class StartClearButton: NSView {
    var onClick: (() -> Void)?
    private let icon = NSImageView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        icon.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Clear")?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        icon.contentTintColor = .secondaryLabelColor
        icon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 20),
            heightAnchor.constraint(equalToConstant: 20),
            icon.centerXAnchor.constraint(equalTo: centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { bounds.contains(convert(point, from: superview)) ? self : nil }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
}

private final class StartPillButton: NSView {
    var onClick: (() -> Void)?
    private let label = NSTextField(labelWithString: "")
    private var area: NSTrackingArea?
    private var hovered = false
    private var pressed = false

    init(title: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        translatesAutoresizingMaskIntoConstraints = false
        label.stringValue = title
        label.font = .systemFont(ofSize: 11.5, weight: .medium)
        label.textColor = .labelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10)
        ])
        updateStyle()
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { bounds.contains(convert(point, from: superview)) ? self : nil }
    func setTitle(_ title: String) { label.stringValue = title }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let next = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        area = next
        addTrackingArea(next)
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; updateStyle() }
    override func mouseExited(with event: NSEvent) { hovered = false; pressed = false; updateStyle() }
    override func mouseDown(with event: NSEvent) { pressed = true; updateStyle() }
    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        updateStyle()
        if inside { onClick?() }
    }

    private func updateStyle() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let alpha: CGFloat = pressed ? 0.18 : (hovered ? 0.12 : 0.06)
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(alpha).cgColor
            layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.14).cgColor
        }
    }
}

private final class StartGridTileView: NSView {
    var onClick: (() -> Void)?
    var onRightClick: (() -> Void)?
    private var area: NSTrackingArea?
    private var hovered = false
    private var pressed = false

    init(title: String, icon: NSImage, frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 8
        toolTip = title

        let iconView = NSImageView(image: icon)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(wrappingLabelWithString: title)
        label.font = .systemFont(ofSize: 11, weight: .regular)
        label.textColor = .labelColor
        label.alignment = .center
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconView)
        addSubview(label)
        NSLayoutConstraint.activate([
            iconView.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 36),
            iconView.heightAnchor.constraint(equalToConstant: 36),
            label.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 4),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4)
        ])
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { bounds.contains(convert(point, from: superview)) ? self : nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let next = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        area = next
        addTrackingArea(next)
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; updateStyle() }
    override func mouseExited(with event: NSEvent) { hovered = false; pressed = false; updateStyle() }
    override func mouseDown(with event: NSEvent) { pressed = true; updateStyle() }
    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        updateStyle()
        if inside { onClick?() }
    }
    override func rightMouseDown(with event: NSEvent) { onRightClick?() }

    private func updateStyle() {
        let alpha: CGFloat = pressed ? 0.16 : (hovered ? 0.09 : 0.0)
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(alpha).cgColor
    }
}

private final class StartRecommendedRowView: NSView {
    var onClick: (() -> Void)?
    var onRightClick: (() -> Void)?
    private var area: NSTrackingArea?
    private var hovered = false
    private var pressed = false

    init(title: String, subtitle: String, icon: NSImage, frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 8
        toolTip = title

        let iconView = NSImageView(image: icon)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let subLabel = NSTextField(labelWithString: subtitle)
        subLabel.font = .systemFont(ofSize: 10.5, weight: .regular)
        subLabel.textColor = .secondaryLabelColor
        subLabel.lineBreakMode = .byTruncatingTail
        subLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconView)
        addSubview(titleLabel)
        addSubview(subLabel)
        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 28),
            iconView.heightAnchor.constraint(equalToConstant: 28),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 10),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 9),

            subLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subLabel.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
            subLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2)
        ])
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { bounds.contains(convert(point, from: superview)) ? self : nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let next = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        area = next
        addTrackingArea(next)
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; updateStyle() }
    override func mouseExited(with event: NSEvent) { hovered = false; pressed = false; updateStyle() }
    override func mouseDown(with event: NSEvent) { pressed = true; updateStyle() }
    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        updateStyle()
        if inside { onClick?() }
    }
    override func rightMouseDown(with event: NSEvent) { onRightClick?() }

    private func updateStyle() {
        let alpha: CGFloat = pressed ? 0.16 : (hovered ? 0.09 : 0.0)
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(alpha).cgColor
    }
}

private final class StartTableAppRowView: NSTableCellView {
    var onClick: (() -> Void)?
    var onToggleStartPin: (() -> Void)?
    var onRightClick: (() -> Void)?
    private let appIcon = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let pinButton = StartRowPinButton()
    private var area: NSTrackingArea?
    private var hovered = false
    private var isStartPinned = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 7

        appIcon.imageScaling = .scaleProportionallyUpOrDown
        appIcon.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        pinButton.onClick = { [weak self] in self?.onToggleStartPin?() }

        addSubview(appIcon)
        addSubview(titleLabel)
        addSubview(pinButton)
        NSLayoutConstraint.activate([
            appIcon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            appIcon.centerYAnchor.constraint(equalTo: centerYAnchor),
            appIcon.widthAnchor.constraint(equalToConstant: 26),
            appIcon.heightAnchor.constraint(equalToConstant: 26),
            titleLabel.leadingAnchor.constraint(equalTo: appIcon.trailingAnchor, constant: 10),
            titleLabel.trailingAnchor.constraint(equalTo: pinButton.leadingAnchor, constant: -8),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            pinButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            pinButton.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        if !pinButton.isHidden && pinButton.frame.contains(local) { return pinButton }
        return self
    }

    func configure(app: InstalledAppInfo, icon: NSImage, startPinned: Bool) {
        isStartPinned = startPinned
        appIcon.image = icon
        titleLabel.stringValue = app.name
        pinButton.isHidden = app.bundleID.isEmpty
        pinButton.configure(pinned: startPinned)
        pinButton.alphaValue = (startPinned || hovered) ? 1 : 0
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
        pinButton.alphaValue = 1
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        if !isStartPinned { pinButton.alphaValue = 0 }
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
    override func rightMouseDown(with event: NSEvent) { onRightClick?() }
}

private final class StartRowPinButton: NSView {
    var onClick: (() -> Void)?
    private let icon = NSImageView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 5
        icon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 24),
            heightAnchor.constraint(equalToConstant: 24),
            icon.centerXAnchor.constraint(equalTo: centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { bounds.contains(convert(point, from: superview)) ? self : nil }

    func configure(pinned: Bool) {
        icon.image = NSImage(systemSymbolName: pinned ? "pin.fill" : "pin", accessibilityDescription: "Pin to Start")?
            .withSymbolConfiguration(.init(pointSize: 11.5, weight: .medium))
        icon.contentTintColor = pinned ? .controlAccentColor : .secondaryLabelColor
        toolTip = pinned ? "从“开始”屏幕取消固定" : "固定到“开始”屏幕"
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
}

private final class StartUserPillView: NSView {
    var onClick: (() -> Void)?
    private var area: NSTrackingArea?
    private var hovered = false

    init(name: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 8

        let avatarImage = NSImage(systemSymbolName: "person.crop.circle.fill", accessibilityDescription: "User")?
            .withSymbolConfiguration(.init(pointSize: 22, weight: .regular)) ?? NSImage()
        let avatar = NSImageView(image: avatarImage)
        avatar.contentTintColor = .secondaryLabelColor
        avatar.translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(labelWithString: name)
        label.font = .systemFont(ofSize: 12.5, weight: .medium)
        label.textColor = .labelColor
        label.translatesAutoresizingMaskIntoConstraints = false

        addSubview(avatar)
        addSubview(label)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 36),
            avatar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            avatar.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { bounds.contains(convert(point, from: superview)) ? self : nil }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let next = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        area = next
        addTrackingArea(next)
    }
    override func mouseEntered(with event: NSEvent) { hovered = true; layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor }
    override func mouseExited(with event: NSEvent) { hovered = false; layer?.backgroundColor = NSColor.clear.cgColor }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
}

private final class StartFooterIconButton: NSView {
    private let handler: () -> Void
    var onClickAnchor: (() -> Void)?
    private let iconView = NSImageView()
    private var area: NSTrackingArea?
    private var hovered = false
    private var pressed = false

    init(symbol: String, tooltip: String, action: @escaping () -> Void) {
        self.handler = action
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 7
        toolTip = tooltip
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(tooltip)

        iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)?
            .withSymbolConfiguration(.init(pointSize: 14.5, weight: .regular))
        iconView.contentTintColor = .labelColor
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 34),
            heightAnchor.constraint(equalToConstant: 34),
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { bounds.contains(convert(point, from: superview)) ? self : nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let next = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        area = next
        addTrackingArea(next)
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; updateStyle() }
    override func mouseExited(with event: NSEvent) { hovered = false; pressed = false; updateStyle() }
    override func mouseDown(with event: NSEvent) { pressed = true; updateStyle() }
    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        updateStyle()
        guard inside else { return }
        if let onClickAnchor { onClickAnchor() } else { handler() }
    }

    private func updateStyle() {
        let alpha: CGFloat = pressed ? 0.18 : (hovered ? 0.10 : 0.0)
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(alpha).cgColor
    }
}
