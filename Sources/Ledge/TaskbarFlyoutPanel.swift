import AppKit
import CoreGraphics
import QuartzCore
import LedgeCore

final class TaskbarTooltipPanel: NSPanel {
    private(set) var currentGroupID: String?
    private let effectView = NSVisualEffectView()
    private let label = NSTextField(labelWithString: "")

    init() {
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 88, height: 26),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        title = "Ledge Taskbar Tooltip"

        effectView.material = .popover
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = 7
        effectView.layer?.masksToBounds = true
        effectView.layer?.borderWidth = 0
        effectView.frame = CGRect(x: 0, y: 0, width: 88, height: 26)
        effectView.autoresizingMask = [.width, .height]

        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .labelColor
        label.alignment = .center
        label.usesSingleLineMode = true
        label.lineBreakMode = .byTruncatingTail
        label.frame = CGRect(x: 10, y: 5, width: 68, height: 16)
        effectView.addSubview(label)
        contentView = effectView
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show(text: String, groupID: String, anchorScreenRect: CGRect, barTopY: CGFloat, on screen: NSScreen) {
        currentGroupID = groupID
        label.stringValue = text
        label.sizeToFit()
        let labelWidth = ceil(label.fittingSize.width) + 6
        let labelHeight = ceil(label.fittingSize.height)
        let width = min(max(labelWidth + 20, 56), 340)
        let height: CGFloat = 26
        let margin: CGFloat = 8
        let minX = screen.frame.minX + margin
        let maxX = max(minX, screen.frame.maxX - width - margin)
        let x = min(max(anchorScreenRect.midX - width / 2, minX), maxX)
        let y = max(barTopY, anchorScreenRect.maxY) + 6

        let targetFrame = CGRect(x: round(x), y: round(y), width: round(width), height: height)
        if frame != targetFrame { setFrame(targetFrame, display: true) }
        effectView.frame = CGRect(origin: .zero, size: targetFrame.size)
        let clampedLabelWidth = min(labelWidth, targetFrame.width - 12)
        label.frame = CGRect(
            x: floor((targetFrame.width - clampedLabelWidth) / 2),
            y: floor((height - labelHeight) / 2),
            width: clampedLabelWidth,
            height: labelHeight
        )
        if !isVisible { orderFrontRegardless() }
    }

    func hide() {
        currentGroupID = nil
        if isVisible { orderOut(nil) }
    }
}

final class TaskbarFlyoutPanel: NSPanel {
    var onActivateWindow: ((UInt64) -> Void)?
    var onCloseWindow: ((UInt64) -> Void)?
    var onWindowCommand: ((WindowCommand, UInt64) -> Void)?
    var onHoverChanged: ((Bool) -> Void)?
    var onContextMenu: ((TaskbarWindowSummary, NSView) -> Void)?

    private(set) var currentGroupID: String?
    private var renderedGroup: TaskbarAppGroup?
    private let effectView = NSVisualEffectView()
    private let hostView = FlyoutTrackingHost(frame: .zero)
    private let scrollView = NSScrollView()
    private let documentView = NSView()

    init() {
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 248, height: 112),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        title = "Ledge Taskbar Preview"

        effectView.material = .popover
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.wantsLayer = true
        effectView.layer?.cornerRadius = 12
        effectView.layer?.masksToBounds = true
        effectView.layer?.borderWidth = 1
        effectView.layer?.borderColor = NSColor.white.withAlphaComponent(0.09).cgColor
        effectView.autoresizingMask = [.width, .height]
        effectView.frame = CGRect(x: 0, y: 0, width: 248, height: 112)

        hostView.autoresizingMask = [.width, .height]
        hostView.frame = effectView.bounds
        hostView.onHover = { [weak self] inside in self?.onHoverChanged?(inside) }

        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.autoresizingMask = [.width, .height]
        scrollView.frame = hostView.bounds
        scrollView.documentView = documentView

        hostView.addSubview(scrollView)
        effectView.addSubview(hostView)
        contentView = effectView
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show(group: TaskbarAppGroup, anchorScreenRect: CGRect, barTopY: CGFloat, on screen: NSScreen) {
        guard !group.windows.isEmpty else {
            hide()
            return
        }
        let needsRebuild = !isVisible || renderedGroup != group
        currentGroupID = group.id

        let cardWidth: CGFloat = 232
        let cardHeight: CGFloat = 96
        let padding: CGFloat = 8
        let spacing: CGFloat = 8
        let count = CGFloat(group.windows.count)
        let contentWidth = count * cardWidth + max(0, count - 1) * spacing + padding * 2
        let panelWidth = min(contentWidth, max(screen.frame.width - 20, cardWidth + padding * 2))
        let panelHeight = cardHeight + padding * 2

        let margin: CGFloat = 8
        let minX = screen.frame.minX + margin
        let maxX = max(minX, screen.frame.maxX - panelWidth - margin)
        let x = min(max(anchorScreenRect.midX - panelWidth / 2, minX), maxX)
        let y = max(barTopY, anchorScreenRect.maxY) + 8
        let targetFrame = CGRect(x: round(x), y: round(y), width: round(panelWidth), height: round(panelHeight))
        if frame != targetFrame { setFrame(targetFrame, display: true) }

        if needsRebuild {
            renderedGroup = group
            for sub in documentView.subviews { sub.removeFromSuperview() }
            documentView.frame = CGRect(x: 0, y: 0, width: contentWidth, height: panelHeight)
            let appIcon = AppRegistry.shared.icon(forBundleID: group.bundleID, pid: group.windows.first?.pid)

            for (idx, window) in group.windows.enumerated() {
                let cardX = padding + CGFloat(idx) * (cardWidth + spacing)
                let card = FlyoutWindowCard(
                    window: window,
                    icon: appIcon,
                    frame: CGRect(x: cardX, y: padding, width: cardWidth, height: cardHeight)
                )
                card.onActivate = { [weak self] in
                    self?.hide()
                    self?.onActivateWindow?(window.windowID)
                }
                card.onClose = { [weak self] in
                    self?.onCloseWindow?(window.windowID)
                }
                card.onCommand = { [weak self] command in
                    if command == .minimize || command == .close { self?.hide() }
                    self?.onWindowCommand?(command, window.windowID)
                }
                card.onContextMenu = { [weak self, weak card] in
                    guard let card else { return }
                    self?.onContextMenu?(window, card)
                }
                documentView.addSubview(card)
            }
        }
        if !isVisible { orderFrontRegardless() }
    }

    func hide() {
        currentGroupID = nil
        renderedGroup = nil
        if isVisible { orderOut(nil) }
    }
}

final class SnapPreviewPanel: NSPanel {
    private let highlightLayer = CALayer()
    private var currentTarget: WindowSnapTarget?

    init() {
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .floating
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        title = "Ledge Snap Preview"

        let host = NSView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        host.autoresizingMask = [.width, .height]
        host.wantsLayer = true
        highlightLayer.cornerRadius = 12
        highlightLayer.borderWidth = 1.5
        highlightLayer.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.14).cgColor
        highlightLayer.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.50).cgColor
        host.layer?.addSublayer(highlightLayer)
        contentView = host
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func update(target: WindowSnapTarget?, displays: [DisplayGeometry]) {
        guard let target else {
            if currentTarget != nil || isVisible {
                currentTarget = nil
                orderOut(nil)
            }
            return
        }
        guard target != currentTarget || !isVisible else { return }
        guard let display = displays.first(where: { $0.id == target.displayID }),
              let screen = NSScreen.screens.first(where: {
                  ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display.id
              }) else {
            currentTarget = nil
            orderOut(nil)
            return
        }
        currentTarget = target
        let inset = target.frame.insetBy(dx: 6, dy: 6)
        let cocoaRect = CGRect(
            x: round(screen.frame.minX + inset.minX - display.bounds.minX),
            y: round(screen.frame.maxY - (inset.minY - display.bounds.minY) - inset.height),
            width: round(inset.width),
            height: round(inset.height)
        )
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        setFrame(cocoaRect, display: true)
        highlightLayer.frame = CGRect(origin: .zero, size: cocoaRect.size)
        highlightLayer.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.14).cgColor
        highlightLayer.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.50).cgColor
        CATransaction.commit()
        if !isVisible { orderFrontRegardless() }
    }
}

private final class FlyoutTrackingHost: NSView {
    var onHover: ((Bool) -> Void)?
    private var area: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let next = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        area = next
        addTrackingArea(next)
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
}

private final class FlyoutWindowCard: NSView {
    var onActivate: (() -> Void)?
    var onClose: (() -> Void)?
    var onCommand: ((WindowCommand) -> Void)?
    var onContextMenu: (() -> Void)?

    private let summary: TaskbarWindowSummary
    private var trackingArea: NSTrackingArea?
    private var hovered = false
    private var pressed = false
    private let closeButton = FlyoutMiniButton(symbol: "xmark", tooltip: "关闭窗口", destructive: true)
    private let minimizeButton = FlyoutMiniButton(symbol: "minus", tooltip: "最小化")
    private let zoomButton: FlyoutMiniButton
    private let actionBar = NSStackView()

    init(window: TaskbarWindowSummary, icon: NSImage, frame: CGRect) {
        self.summary = window
        self.zoomButton = FlyoutMiniButton(
            symbol: window.restore ? "arrow.down.right.and.arrow.up.left" : "square",
            tooltip: window.restore ? "还原大小" : "最大化"
        )
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.masksToBounds = true
        layer?.borderWidth = 1

        let iconView = NSImageView(image: icon)
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.frame = CGRect(x: 10, y: frame.height - 24, width: 16, height: 16)

        let headerLabel = NSTextField(labelWithString: window.appName)
        headerLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        headerLabel.textColor = .secondaryLabelColor
        headerLabel.lineBreakMode = .byTruncatingTail
        headerLabel.frame = CGRect(x: 32, y: frame.height - 23, width: frame.width - 66, height: 14)

        closeButton.isEnabled = window.canClose
        closeButton.frame = CGRect(x: frame.width - 28, y: frame.height - 27, width: 22, height: 22)
        closeButton.onClick = { [weak self] in self?.onClose?() }

        let titleLabel = NSTextField(wrappingLabelWithString: window.title)
        titleLabel.font = .systemFont(ofSize: 12.5, weight: window.active ? .semibold : .medium)
        titleLabel.textColor = (window.minimized || window.appHidden) ? .secondaryLabelColor : .labelColor
        titleLabel.maximumNumberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.frame = CGRect(x: 10, y: 31, width: frame.width - 20, height: 34)

        let statusPill = makeStatusPill()
        statusPill.frame = CGRect(x: 10, y: 8, width: 64, height: 18)

        minimizeButton.isEnabled = window.canMinimize && !window.minimized
        minimizeButton.onClick = { [weak self] in self?.onCommand?(.minimize) }
        zoomButton.isEnabled = window.canResize && !window.minimized
        zoomButton.onClick = { [weak self] in
            guard let self else { return }
            self.onCommand?(self.summary.restore ? .restore : .maximize)
        }
        minimizeButton.frame = CGRect(x: frame.width - 54, y: 6, width: 22, height: 22)
        zoomButton.frame = CGRect(x: frame.width - 28, y: 6, width: 22, height: 22)
        minimizeButton.alphaValue = 0
        zoomButton.alphaValue = 0

        addSubview(iconView)
        addSubview(headerLabel)
        addSubview(closeButton)
        addSubview(titleLabel)
        addSubview(statusPill)
        addSubview(minimizeButton)
        addSubview(zoomButton)
        updateVisualStyle()
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        for button in [closeButton, minimizeButton, zoomButton] where button.isEnabled && !button.isHidden {
            if button.frame.contains(local) { return button }
        }
        return self
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        trackingArea = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        minimizeButton.alphaValue = 1
        zoomButton.alphaValue = 1
        updateVisualStyle()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        pressed = false
        minimizeButton.alphaValue = 0
        zoomButton.alphaValue = 0
        updateVisualStyle()
    }

    override func mouseDown(with event: NSEvent) {
        pressed = true
        updateVisualStyle()
    }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        updateVisualStyle()
        if inside { onActivate?() }
    }

    override func otherMouseDown(with event: NSEvent) {}

    override func otherMouseUp(with event: NSEvent) {
        guard event.buttonNumber == 2 else { return }
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClose?() }
    }

    override func rightMouseDown(with event: NSEvent) { onContextMenu?() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateVisualStyle()
    }

    private func updateVisualStyle() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if pressed {
                layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.16).cgColor
                layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.55).cgColor
            } else if hovered {
                layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.11).cgColor
                layer?.borderColor = (summary.active ? NSColor.controlAccentColor : NSColor.labelColor)
                    .withAlphaComponent(summary.active ? 0.65 : 0.22).cgColor
            } else if summary.active {
                layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor
                layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.45).cgColor
            } else {
                layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.05).cgColor
                layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.10).cgColor
            }
        }
    }

    private func makeStatusPill() -> NSView {
        let text: String
        let accent: NSColor
        if summary.active {
            text = "当前窗口"
            accent = .controlAccentColor
        } else if summary.minimized {
            text = "已最小化"
            accent = .secondaryLabelColor
        } else if summary.appHidden {
            text = "已隐藏"
            accent = .secondaryLabelColor
        } else if summary.restore {
            text = "最大化"
            accent = .secondaryLabelColor
        } else {
            text = "打开中"
            accent = .secondaryLabelColor
        }
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 10, weight: .medium)
        label.textColor = accent
        label.alignment = .center
        label.frame = CGRect(x: 4, y: 2, width: 56, height: 14)
        let pill = NSView(frame: CGRect(x: 0, y: 0, width: 64, height: 18))
        pill.wantsLayer = true
        pill.layer?.cornerRadius = 5
        pill.layer?.backgroundColor = accent.withAlphaComponent(0.15).cgColor
        pill.addSubview(label)
        return pill
    }
}

private final class FlyoutMiniButton: NSView {
    var onClick: (() -> Void)?
    var isEnabled = true {
        didSet {
            iconView.alphaValue = isEnabled ? 1.0 : 0.35
        }
    }
    private let destructive: Bool
    private let iconView = NSImageView()
    private var area: NSTrackingArea?
    private var hovered = false

    init(symbol: String, tooltip: String, destructive: Bool = false) {
        self.destructive = destructive
        super.init(frame: CGRect(x: 0, y: 0, width: 22, height: 22))
        wantsLayer = true
        layer?.cornerRadius = 5
        toolTip = tooltip
        iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)?
            .withSymbolConfiguration(.init(pointSize: 10.5, weight: .semibold))
        iconView.contentTintColor = .secondaryLabelColor
        iconView.imageScaling = .scaleProportionallyDown
        iconView.frame = CGRect(x: 4, y: 4, width: 14, height: 14)
        addSubview(iconView)
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point, from: superview)) ? self : nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let next = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        area = next
        addTrackingArea(next)
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled else { return }
        hovered = true
        if destructive {
            iconView.contentTintColor = .white
            layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(0.85).cgColor
        } else {
            iconView.contentTintColor = .labelColor
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.16).cgColor
        }
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        iconView.contentTintColor = .secondaryLabelColor
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        guard isEnabled, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onClick?()
    }
}
