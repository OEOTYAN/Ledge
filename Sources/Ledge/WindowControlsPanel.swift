import AppKit
import CoreGraphics
import QuartzCore
import LedgeCore

final class WindowControlsPanel: NSPanel {
    let targetID: UInt64
    var onCommand: ((WindowCommand) -> Void)?
    private let minimizeButton = ControlButton(symbol: "minus", label: L10n.t("最小化", "Minimize"))
    private let zoomButton = ControlButton(symbol: "square", label: L10n.t("最大化", "Maximize"))
    private let closeButton = ControlButton(symbol: "xmark", label: L10n.t("关闭", "Close"), destructive: true)
    private var appName = ""
    private var restoreMode = false
    private var busy = false
    private var presented = false
    private var hoverStarted: CFTimeInterval?
    private var hoverHidden = false
    private var hoverTimer: Timer?

    init(targetID: UInt64) {
        self.targetID = targetID
        super.init(contentRect: CGRect(origin: .zero, size: WindowGeometry.controlsSize),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle, .stationary]
        title = "Ledge Controls \(targetID)"
        setAccessibilityTitle(title)
        let host = TrackingSurface(frame: CGRect(origin: .zero, size: WindowGeometry.controlsSize))
        host.onHover = { [weak self] inside in self?.hoverChanged(inside: inside) }
        let stack = NSStackView(views: [minimizeButton, zoomButton, closeButton])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        stack.distribution = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: host.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: host.centerYAnchor)
        ])
        for button in [minimizeButton, zoomButton, closeButton] {
            NSLayoutConstraint.activate([button.widthAnchor.constraint(equalToConstant: 34),
                                         button.heightAnchor.constraint(equalToConstant: 28)])
        }
        contentView = makeGlassSurface(host: host)
        minimizeButton.target = self
        minimizeButton.action = #selector(minimizeClicked)
        zoomButton.target = self
        zoomButton.action = #selector(zoomClicked)
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func update(_ target: ControlSnapshot, origin: CGPoint) {
        if appName != target.appName {
            appName = target.appName
            minimizeButton.toolTip = L10n.t("最小化 \(appName)", "Minimize \(appName)")
            closeButton.toolTip = L10n.t("关闭 \(appName)", "Close \(appName)")
            setAccessibilityTitle(L10n.t("\(appName) 窗口控制", "\(appName) Window Controls"))
        }
        let expectedZoomLabel = target.restore ? L10n.t("还原", "Restore") : L10n.t("最大化", "Maximize")
        if restoreMode != target.restore || zoomButton.toolTip != "\(expectedZoomLabel) \(appName)" {
            restoreMode = target.restore
            let label = restoreMode ? L10n.t("还原", "Restore") : L10n.t("最大化", "Maximize")
            zoomButton.setSymbol(restoreMode ? "arrow.down.right.and.arrow.up.left" : "square", label: label)
            zoomButton.toolTip = "\(label) \(appName)"
        }
        busy = target.busy
        minimizeButton.isEnabled = target.canMinimize
        zoomButton.isEnabled = target.canResize && !busy
        closeButton.isEnabled = target.canClose
        if frame.origin != origin { setFrameOrigin(origin) }
        if !target.visible {
            hide()
        } else if !presented || !isVisible {
            presented = true
            if !hoverHidden {
                alphaValue = 1
                ignoresMouseEvents = false
            }
            orderFrontRegardless()
        }
    }

    func ensurePresentedIfNeeded() {
        guard presented, !isVisible else { return }
        if !hoverHidden {
            alphaValue = 1
            ignoresMouseEvents = false
        }
        orderFrontRegardless()
    }

    func hide() {
        guard presented || hoverTimer != nil else { return }
        presented = false
        hoverHidden = false
        hoverStarted = nil
        hoverTimer?.invalidate()
        hoverTimer = nil
        ignoresMouseEvents = true
        orderOut(nil)
    }

    private func hoverChanged(inside: Bool) {
        guard presented else { return }
        if inside {
            hoverStarted = CACurrentMediaTime()
            guard hoverTimer == nil else { return }
            let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in self?.checkHover() }
            hoverTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        } else {
            reveal()
        }
    }

    private func checkHover() {
        guard presented else { return }
        if !frame.contains(NSEvent.mouseLocation) {
            reveal()
        } else if !busy, !hoverHidden, NSEvent.pressedMouseButtons == 0,
                  let hoverStarted, CACurrentMediaTime() - hoverStarted >= 0.85 {
            hoverHidden = true
            alphaValue = 0
            ignoresMouseEvents = true
        }
    }

    private func reveal() {
        hoverStarted = nil
        hoverHidden = false
        hoverTimer?.invalidate()
        hoverTimer = nil
        if presented {
            alphaValue = 1
            ignoresMouseEvents = false
        }
    }

    private func clicked(_ command: WindowCommand) {
        hoverStarted = CACurrentMediaTime()
        hoverHidden = false
        ignoresMouseEvents = false
        alphaValue = 1
        if command == .minimize || command == .close { hide() }
        onCommand?(command)
    }

    @objc private func minimizeClicked() { clicked(.minimize) }
    @objc private func zoomClicked() {
        guard !busy else { return }
        busy = true
        zoomButton.isEnabled = false
        clicked(restoreMode ? .restore : .maximize)
    }
    @objc private func closeClicked() { clicked(.close) }

    private func makeGlassSurface(host: NSView) -> NSView {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            // NSGlassEffectView renders its own native Liquid Glass shadow & rim;
            // disabling the borderless NSPanel shadow avoids double-shadow corner artifacts.
            hasShadow = false
            let glass = NSGlassEffectView(frame: host.frame)
            glass.autoresizingMask = [.width, .height]
            glass.style = .regular
            glass.cornerRadius = 20
            glass.contentView = host
            return glass
        }
        #endif
        let effect = NSVisualEffectView(frame: host.frame)
        effect.autoresizingMask = [.width, .height]
        RoundedPanelSurface.configure(effect, cornerRadius: 20, material: .hudWindow)
        effect.addSubview(host)
        effect.addSubview(RoundedRimOverlayView(frame: host.bounds, cornerRadius: 20))
        return effect
    }
}

private final class TrackingSurface: NSView {
    var onHover: ((Bool) -> Void)?
    private var hoverArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        autoresizingMask = [.width, .height]
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        hoverArea = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
}

private final class ControlButton: NSButton {
    private let destructive: Bool
    private var hoverArea: NSTrackingArea?
    private var hovered = false

    init(symbol: String, label: String, destructive: Bool = false) {
        self.destructive = destructive
        super.init(frame: .zero)
        title = ""
        setButtonType(.momentaryPushIn)
        isBordered = false
        imagePosition = .imageOnly
        imageScaling = .scaleProportionallyDown
        focusRingType = .none
        contentTintColor = .labelColor
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.masksToBounds = true
        setSymbol(symbol, label: label)
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        hoverArea = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        updateHoverStyle()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        updateHoverStyle()
    }

    private func updateHoverStyle() {
        guard hovered else {
            contentTintColor = .labelColor
            layer?.backgroundColor = NSColor.clear.cgColor
            return
        }
        if destructive {
            contentTintColor = .white
            layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(0.86).cgColor
        } else {
            contentTintColor = .labelColor
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.12).cgColor
        }
    }

    func setSymbol(_ name: String, label: String) {
        image = NSImage(systemSymbolName: name, accessibilityDescription: label)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11.5, weight: .medium))
        setAccessibilityLabel(label)
    }
}
