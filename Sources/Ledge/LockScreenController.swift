import AppKit
import CoreGraphics
import IOKit.pwr_mgt
import LocalAuthentication
import QuartzCore
import LedgeCore

final class LockScreenController {
    private let store: TaskbarStore
    private var stateMachine = LockScreenStateMachine()
    private var windows: [LockScreenWindow] = []
    private var hotkeyTap: CFMachPort?
    private var hotkeySource: CFRunLoopSource?
    private var blockTap: CFMachPort?
    private var blockSource: CFRunLoopSource?
    private var sleepAssertionID: IOPMAssertionID = 0
    private var hasSleepAssertion = false
    private var clockTimer: Timer?
    private var trusted = false
    private var lockedAt: CFTimeInterval = 0
    private var activeAuthContext: LAContext?
    var isRecordingHotkey = false
    var onStateChanged: ((LockScreenPhase) -> Void)?

    var phase: LockScreenPhase { stateMachine.phase }
    var isLocked: Bool { stateMachine.isCoveringScreen }

    init(store: TaskbarStore) {
        self.store = store
    }

    func setTrusted(_ allowed: Bool) {
        trusted = allowed
        if allowed {
            refreshHotkeyTap()
        } else {
            if stateMachine.isCoveringScreen {
                unlockNow()
            }
            stopHotkeyTap()
        }
    }

    func configurationChanged() {
        refreshHotkeyTap()
        if stateMachine.isCoveringScreen {
            rebuildOverlayWindows()
        }
    }

    func screensChanged() {
        guard stateMachine.isCoveringScreen else { return }
        rebuildOverlayWindows()
    }

    func stop() {
        unlockNow()
        stopHotkeyTap()
    }

    func lock() {
        guard stateMachine.lock() else { return }
        lockedAt = CACurrentMediaTime()
        onStateChanged?(stateMachine.phase)
        acquireSleepAssertionIfNeeded()
        rebuildOverlayWindows(animated: true)
        startClockTimer()
        startInputBlockTap()
    }

    func requestUnlock() {
        guard stateMachine.isCoveringScreen else { return }
        guard CACurrentMediaTime() - lockedAt >= 0.35 else { return }

        // If an earlier LAContext prompt was hidden or lost focus, cancel it and re-present cleanly.
        if stateMachine.phase == .authenticating {
            activeAuthContext?.invalidate()
            activeAuthContext = nil
            stateMachine.authenticationCancelled()
        }

        let config = store.configuration.lockScreen
        guard config.requireAuthentication else {
            unlockNow()
            return
        }

        let context = LAContext()
        var authError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) else {
            unlockNow()
            return
        }

        guard stateMachine.beginAuthentication() else { return }
        activeAuthContext = context
        onStateChanged?(stateMachine.phase)
        setInputBlockTapEnabled(false)
        updateWindowsAuthStatus(authenticating: true)
        setOverlayLevelForAuthentication(true)

        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "解锁 Ledge 锁屏") { [weak self] success, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                guard self.activeAuthContext === context else { return }
                self.activeAuthContext = nil
                if success {
                    self.stateMachine.authenticationSucceeded()
                    self.finishUnlock()
                } else {
                    self.stateMachine.authenticationCancelled()
                    self.onStateChanged?(self.stateMachine.phase)
                    self.updateWindowsAuthStatus(authenticating: false)
                    self.setOverlayLevelForAuthentication(false)
                    self.setInputBlockTapEnabled(true)
                    for window in self.windows { window.orderFrontRegardless() }
                }
            }
        }
    }

    func unlockNow() {
        guard stateMachine.isCoveringScreen else { return }
        activeAuthContext?.invalidate()
        activeAuthContext = nil
        stateMachine.forceUnlock()
        finishUnlock()
    }

    private func finishUnlock() {
        stopInputBlockTap()
        stopClockTimer()
        releaseSleepAssertion()
        let toClose = windows
        windows.removeAll()
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            for w in toClose { w.animator().alphaValue = 0 }
        }, completionHandler: {
            for w in toClose { w.orderOut(nil); w.close() }
        })
        onStateChanged?(stateMachine.phase)
    }

    // MARK: - Overlay Windows

    private func rebuildOverlayWindows(animated: Bool = false) {
        let oldWindows = windows
        windows.removeAll()

        let config = store.configuration
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            unlockNow()
            return
        }
        let primaryScreen = screens.first

        for screen in screens {
            let isPrimary = (screen == primaryScreen)
            let win = LockScreenWindow(
                screen: screen,
                isPrimary: isPrimary,
                lockConfig: config.lockScreen,
                showSeconds: config.showClockSeconds
            )
            win.onUnlockRequested = { [weak self] in self?.requestUnlock() }
            if animated {
                win.alphaValue = 0
                win.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.22
                    win.animator().alphaValue = 1
                }
            } else {
                win.alphaValue = 1
                win.orderFrontRegardless()
            }
            windows.append(win)
        }

        for old in oldWindows {
            old.orderOut(nil)
            old.close()
        }
    }

    private func updateWindowsAuthStatus(authenticating: Bool) {
        for win in windows { win.setAuthenticating(authenticating) }
    }

    private func setOverlayLevelForAuthentication(_ authenticating: Bool) {
        let targetLevel: NSWindow.Level = authenticating
            ? .floating
            : NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 10)
        for win in windows {
            win.level = targetLevel
        }
    }

    private func startClockTimer() {
        stopClockTimer()
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            let now = Date()
            for win in self.windows { win.updateClock(now) }
        }
        timer.tolerance = 0.15
        clockTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopClockTimer() {
        clockTimer?.invalidate()
        clockTimer = nil
    }

    // MARK: - Display Sleep Assertion

    private func acquireSleepAssertionIfNeeded() {
        guard store.configuration.lockScreen.preventSleep, !hasSleepAssertion else { return }
        var id: IOPMAssertionID = 0
        let status = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "Ledge Lock Screen" as CFString,
            &id
        )
        if status == kIOReturnSuccess {
            sleepAssertionID = id
            hasSleepAssertion = true
        }
    }

    private func releaseSleepAssertion() {
        guard hasSleepAssertion else { return }
        IOPMAssertionRelease(sleepAssertionID)
        sleepAssertionID = 0
        hasSleepAssertion = false
    }

    // MARK: - Global Hotkey Tap (Lightweight: keyDown only)

    private func refreshHotkeyTap() {
        if trusted && store.configuration.lockScreen.enabled {
            startHotkeyTap()
        } else {
            stopHotkeyTap()
        }
    }

    private func startHotkeyTap() {
        guard hotkeyTap == nil else { return }
        let mask = CGEventMask(1) << CGEventType.keyDown.rawValue
        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let controller = Unmanaged<LockScreenController>.fromOpaque(context).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = controller.hotkeyTap { CGEvent.tapEnable(tap: tap, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            guard type == .keyDown, !controller.isRecordingHotkey else {
                return Unmanaged.passUnretained(event)
            }
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            let rawFlags = event.flags.rawValue
            let decision = controller.stateMachine.decideKeyDown(
                keyCode: keyCode,
                rawModifiers: rawFlags,
                configuration: controller.store.configuration.lockScreen
            )
            switch decision {
            case .passThrough:
                return Unmanaged.passUnretained(event)
            case .block:
                return nil
            case .triggerLock:
                DispatchQueue.main.async { controller.lock() }
                return nil
            case .triggerUnlock:
                DispatchQueue.main.async { controller.requestUnlock() }
                return nil
            }
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgAnnotatedSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ), let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else { return }
        hotkeyTap = tap
        hotkeySource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func stopHotkeyTap() {
        if let hotkeySource { CFRunLoopRemoveSource(CFRunLoopGetMain(), hotkeySource, .commonModes) }
        if let hotkeyTap { CFMachPortInvalidate(hotkeyTap) }
        hotkeySource = nil
        hotkeyTap = nil
    }

    // MARK: - Active Input Blocking Tap (Created only while locked)

    private func startInputBlockTap() {
        guard blockTap == nil else {
            setInputBlockTapEnabled(true)
            return
        }
        let blockedTypes: [CGEventType] = [
            .keyDown, .keyUp, .flagsChanged,
            .leftMouseDown, .leftMouseUp, .leftMouseDragged,
            .rightMouseDown, .rightMouseUp, .rightMouseDragged,
            .otherMouseDown, .otherMouseUp, .otherMouseDragged,
            .scrollWheel
        ]
        let mask = blockedTypes.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let controller = Unmanaged<LockScreenController>.fromOpaque(context).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = controller.blockTap, controller.stateMachine.shouldBlockInput {
                    CGEvent.tapEnable(tap: tap, enable: true)
                }
                return Unmanaged.passUnretained(event)
            }
            guard controller.stateMachine.shouldBlockInput else {
                return Unmanaged.passUnretained(event)
            }
            if type == .keyDown {
                let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
                let rawFlags = event.flags.rawValue
                // Always allow macOS system Force Quit (Cmd+Opt+Esc) and System Lock (Ctrl+Cmd+Q)
                let relevant = rawFlags & LockScreenHotkey.relevantMask
                if keyCode == 53 && relevant == (LockScreenHotkey.commandFlag | LockScreenHotkey.optionFlag) {
                    return Unmanaged.passUnretained(event)
                }
                if keyCode == 12 && relevant == (LockScreenHotkey.controlFlag | LockScreenHotkey.commandFlag) {
                    return Unmanaged.passUnretained(event)
                }
                let decision = controller.stateMachine.decideKeyDown(
                    keyCode: keyCode,
                    rawModifiers: rawFlags,
                    configuration: controller.store.configuration.lockScreen
                )
                if decision == .triggerUnlock {
                    DispatchQueue.main.async { controller.requestUnlock() }
                }
                return nil
            }
            if type == .leftMouseUp {
                DispatchQueue.main.async { controller.requestUnlock() }
                return nil
            }
            return nil
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgAnnotatedSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ), let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else { return }
        blockTap = tap
        blockSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func setInputBlockTapEnabled(_ enabled: Bool) {
        if let blockTap { CGEvent.tapEnable(tap: blockTap, enable: enabled) }
    }

    private func stopInputBlockTap() {
        if let blockSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), blockSource, .commonModes) }
        if let blockTap { CFMachPortInvalidate(blockTap) }
        blockSource = nil
        blockTap = nil
    }

    private func isPointInUnlockTrigger(_ cgPoint: CGPoint) -> Bool {
        guard let primaryBounds = NSScreen.screens.first.map({
            CGDisplayBounds(($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID())
        }) else { return true }
        // Convert CG top-left global coordinate to Cocoa bottom-left coordinate
        let cocoaPoint = CGPoint(x: cgPoint.x, y: primaryBounds.maxY - cgPoint.y)
        for win in windows {
            if win.unlockButtonScreenRect().insetBy(dx: -16, dy: -12).contains(cocoaPoint) {
                return true
            }
        }
        return false
    }
}

// MARK: - Windows 11-Style Full-Screen Lock Window

private final class LockScreenWindow: NSPanel {
    var onUnlockRequested: (() -> Void)?

    private let isPrimary: Bool
    private let lockConfig: LockScreenConfiguration
    private let showSeconds: Bool
    private let timeLabel = NSTextField(labelWithString: "")
    private let dateLabel = NSTextField(labelWithString: "")
    private let unlockButton = LockUnlockPillView()
    private let hintLabel = NSTextField(labelWithString: "")

    private static let timeHMFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
    private static let timeHMSFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 EEEE"
        return f
    }()

    init(screen: NSScreen, isPrimary: Bool, lockConfig: LockScreenConfiguration, showSeconds: Bool) {
        self.isPrimary = isPrimary
        self.lockConfig = lockConfig
        self.showSeconds = showSeconds
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 10)
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        title = "Ledge Lock Screen"
        buildUI(for: screen)
        updateClock(Date())
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func mouseUp(with event: NSEvent) {
        onUnlockRequested?()
    }

    func unlockButtonScreenRect() -> CGRect {
        guard isPrimary else { return .zero }
        let inWin = unlockButton.convert(unlockButton.bounds, to: nil)
        return convertToScreen(inWin)
    }

    func setAuthenticating(_ authenticating: Bool) {
        guard isPrimary else { return }
        unlockButton.setAuthenticating(authenticating, requiresAuth: lockConfig.requireAuthentication)
    }

    func updateClock(_ date: Date) {
        timeLabel.stringValue = (showSeconds ? Self.timeHMSFormatter : Self.timeHMFormatter).string(from: date)
        dateLabel.stringValue = Self.dateFormatter.string(from: date)
    }

    private func buildUI(for screen: NSScreen) {
        let size = screen.frame.size
        let root = NSView(frame: CGRect(origin: .zero, size: size))
        root.wantsLayer = true
        root.appearance = NSAppearance(named: .darkAqua)

        // 1. Backdrop (Wallpaper with frosted Windows 11 vignette OR rich dark minimal)
        let backdrop = LockBackdropView(
            frame: root.bounds,
            style: lockConfig.backgroundStyle,
            wallpaperImage: lockConfig.backgroundStyle == .wallpaper ? Self.loadWallpaper(for: screen) : nil
        )
        backdrop.autoresizingMask = [.width, .height]
        root.addSubview(backdrop)

        // 2. Hero Windows 11 upper-center Clock & Date
        let textShadow = NSShadow()
        textShadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
        textShadow.shadowBlurRadius = 18
        textShadow.shadowOffset = NSSize(width: 0, height: -3)

        timeLabel.font = .monospacedDigitSystemFont(ofSize: isPrimary ? 96 : 64, weight: .semibold)
        timeLabel.textColor = .white
        timeLabel.alignment = .center
        timeLabel.shadow = textShadow
        timeLabel.translatesAutoresizingMaskIntoConstraints = false

        dateLabel.font = .systemFont(ofSize: isPrimary ? 22 : 17, weight: .medium)
        dateLabel.textColor = NSColor.white.withAlphaComponent(0.92)
        dateLabel.alignment = .center
        dateLabel.shadow = textShadow
        dateLabel.translatesAutoresizingMaskIntoConstraints = false

        let heroStack = NSStackView(views: [timeLabel, dateLabel])
        heroStack.orientation = .vertical
        heroStack.alignment = .centerX
        heroStack.spacing = 6
        heroStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(heroStack)

        if isPrimary {
            NSLayoutConstraint.activate([
                heroStack.centerXAnchor.constraint(equalTo: root.centerXAnchor),
                heroStack.topAnchor.constraint(equalTo: root.topAnchor, constant: round(size.height * 0.16))
            ])
        } else {
            NSLayoutConstraint.activate([
                heroStack.centerXAnchor.constraint(equalTo: root.centerXAnchor),
                heroStack.centerYAnchor.constraint(equalTo: root.centerYAnchor, constant: -24)
            ])
        }

        // 3. Optional Custom Lock Message Pill (Primary display)
        let message = lockConfig.customMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        if isPrimary && !message.isEmpty {
            let msgPill = makeStatusMessagePill(message)
            root.addSubview(msgPill)
            NSLayoutConstraint.activate([
                msgPill.centerXAnchor.constraint(equalTo: root.centerXAnchor),
                msgPill.topAnchor.constraint(equalTo: heroStack.bottomAnchor, constant: 28)
            ])
        }

        // 4. Bottom-center Unlock Pill & Hint (Primary display)
        if isPrimary {
            unlockButton.setAuthenticating(false, requiresAuth: lockConfig.requireAuthentication)
            unlockButton.onClick = { [weak self] in self?.onUnlockRequested?() }
            root.addSubview(unlockButton)

            let sleepHint = lockConfig.preventSleep ? "后台任务与屏幕保持唤醒" : "锁屏保护中"
            hintLabel.stringValue = "按 \(lockConfig.hotkey.displayString) 或空格键解锁 · \(sleepHint)"
            hintLabel.font = .systemFont(ofSize: 12.5, weight: .regular)
            hintLabel.textColor = NSColor.white.withAlphaComponent(0.62)
            hintLabel.alignment = .center
            hintLabel.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(hintLabel)

            NSLayoutConstraint.activate([
                hintLabel.centerXAnchor.constraint(equalTo: root.centerXAnchor),
                hintLabel.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -34),
                unlockButton.centerXAnchor.constraint(equalTo: root.centerXAnchor),
                unlockButton.bottomAnchor.constraint(equalTo: hintLabel.topAnchor, constant: -14)
            ])
        }

        contentView = root
    }

    private func makeStatusMessagePill(_ text: String) -> NSView {
        let pill = NSView()
        pill.wantsLayer = true
        pill.layer?.cornerRadius = 18
        pill.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.36).cgColor
        pill.layer?.borderWidth = 1
        pill.layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
        pill.translatesAutoresizingMaskIntoConstraints = false

        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4
        dot.layer?.backgroundColor = NSColor(calibratedRed: 0.30, green: 0.78, blue: 1.0, alpha: 1.0).cgColor
        dot.translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.textColor = NSColor.white.withAlphaComponent(0.92)
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false

        pill.addSubview(dot)
        pill.addSubview(label)
        NSLayoutConstraint.activate([
            pill.heightAnchor.constraint(equalToConstant: 36),
            pill.widthAnchor.constraint(lessThanOrEqualToConstant: 640),
            dot.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 14),
            dot.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8),
            label.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -16),
            label.centerYAnchor.constraint(equalTo: pill.centerYAnchor)
        ])
        return pill
    }

    private static func loadWallpaper(for screen: NSScreen) -> NSImage? {
        guard let url = NSWorkspace.shared.desktopImageURL(for: screen),
              FileManager.default.isReadableFile(atPath: url.path) else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else { return nil }
        return NSImage(contentsOf: url)
    }
}

private final class LockBackdropView: NSView {
    private let style: LockScreenBackgroundStyle
    private let wallpaperImage: NSImage?

    init(frame: CGRect, style: LockScreenBackgroundStyle, wallpaperImage: NSImage?) {
        self.style = style
        self.wallpaperImage = wallpaperImage
        super.init(frame: frame)
        wantsLayer = true
        if style == .wallpaper, let wallpaperImage {
            let imageHost = NSView(frame: bounds)
            imageHost.autoresizingMask = [.width, .height]
            imageHost.wantsLayer = true
            imageHost.layer?.contents = wallpaperImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
            imageHost.layer?.contentsGravity = .resizeAspectFill
            addSubview(imageHost)

            let blur = NSVisualEffectView(frame: bounds)
            blur.autoresizingMask = [.width, .height]
            blur.material = .hudWindow
            blur.blendingMode = .withinWindow
            blur.state = .active
            blur.alphaValue = 0.42
            addSubview(blur)

            let vignette = LockVignetteView(frame: bounds)
            vignette.autoresizingMask = [.width, .height]
            addSubview(vignette)
        }
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if style == .wallpaper && wallpaperImage != nil { return }
        // Rich Windows-Spotlight-inspired deep dark gradient
        let bg = NSGradient(colorsAndLocations:
            (NSColor(calibratedRed: 0.08, green: 0.12, blue: 0.22, alpha: 1.0), 0.0),
            (NSColor(calibratedRed: 0.05, green: 0.07, blue: 0.13, alpha: 1.0), 0.52),
            (NSColor(calibratedRed: 0.03, green: 0.04, blue: 0.08, alpha: 1.0), 1.0)
        )
        bg?.draw(in: bounds, angle: -90)

        let glowCenter = CGPoint(x: bounds.midX, y: bounds.height * 0.78)
        let glow = NSGradient(
            starting: NSColor(calibratedRed: 0.16, green: 0.48, blue: 0.88, alpha: 0.24),
            ending: NSColor(calibratedRed: 0.16, green: 0.48, blue: 0.88, alpha: 0.0)
        )
        glow?.draw(fromCenter: glowCenter, radius: 0, toCenter: glowCenter, radius: bounds.width * 0.45, options: [])
    }
}

private final class LockVignetteView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let vignette = NSGradient(colorsAndLocations:
            (NSColor.black.withAlphaComponent(0.40), 0.0),
            (NSColor.black.withAlphaComponent(0.20), 0.46),
            (NSColor.black.withAlphaComponent(0.52), 1.0)
        )
        vignette?.draw(in: bounds, angle: -90)
    }
}

private final class LockUnlockPillView: NSView {
    var onClick: (() -> Void)?
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private var area: NSTrackingArea?
    private var hovered = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 22
        layer?.borderWidth = 1

        iconView.contentTintColor = .white
        iconView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: 14, weight: .medium)
        titleLabel.textColor = .white
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [iconView, titleLabel])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 44),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -22),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        updateStyle()
    }

    required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { bounds.contains(convert(point, from: superview)) ? self : nil }

    func setAuthenticating(_ authenticating: Bool, requiresAuth: Bool) {
        let symbol = authenticating ? "touchid" : (requiresAuth ? "lock.fill" : "lock.open.fill")
        iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Unlock")?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        if authenticating {
            titleLabel.stringValue = "正在验证身份（点此重新弹出）"
        } else {
            titleLabel.stringValue = requiresAuth ? "使用触控 ID 或密码解锁" : "点击解锁"
        }
    }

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
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    private func updateStyle() {
        layer?.backgroundColor = NSColor.white.withAlphaComponent(hovered ? 0.24 : 0.14).cgColor
        layer?.borderColor = NSColor.white.withAlphaComponent(hovered ? 0.34 : 0.22).cgColor
    }
}
