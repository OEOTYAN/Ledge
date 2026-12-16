import AppKit
import CoreGraphics
import QuartzCore
import LedgeCore

final class WindowControlsPanel: NSPanel {
    let targetID: UInt64
    var onCommand: ((WindowCommand) -> Void)?
    private let minimizeButton = ControlButton(symbol: "minus", label: "最小化")
    private let zoomButton = ControlButton(symbol: "square", label: "最大化")
    private let closeButton = ControlButton(symbol: "xmark", label: "关闭", destructive: true)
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
            minimizeButton.toolTip = "最小化 \(appName)"
            closeButton.toolTip = "关闭 \(appName)"
            setAccessibilityTitle("\(appName) 窗口控制")
        }
        if restoreMode != target.restore || zoomButton.toolTip != "\(target.restore ? "还原" : "最大化") \(appName)" {
            restoreMode = target.restore
            let label = restoreMode ? "还原" : "最大化"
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
            let glass = NSGlassEffectView(frame: host.frame)
            glass.autoresizingMask = [.width, .height]
            glass.style = .regular
            glass.cornerRadius = 20
            glass.tintColor = NSColor.controlAccentColor.withAlphaComponent(0.10)
            glass.contentView = host
            let container = NSGlassEffectContainerView(frame: host.frame)
            container.autoresizingMask = [.width, .height]
            container.spacing = 6
            container.contentView = glass
            return container
        }
        #endif
        let effect = NSVisualEffectView(frame: host.frame)
        effect.autoresizingMask = [.width, .height]
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 20
        effect.layer?.masksToBounds = true
        effect.addSubview(host)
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

    init(symbol: String, label: String, destructive: Bool = false) {
        self.destructive = destructive
        super.init(frame: .zero)
        title = ""
        setButtonType(.momentaryPushIn)
        isBordered = true
        bezelStyle = .rounded
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) { bezelStyle = .glass }
        #endif
        imagePosition = .imageOnly
        imageScaling = .scaleProportionallyDown
        focusRingType = .none
        contentTintColor = .labelColor
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 8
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
        if destructive {
            contentTintColor = .white
            layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(0.82).cgColor
        }
    }

    override func mouseExited(with event: NSEvent) {
        contentTintColor = .labelColor
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    func setSymbol(_ name: String, label: String) {
        image = NSImage(systemSymbolName: name, accessibilityDescription: label)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .regular))
        setAccessibilityLabel(label)
    }
}
