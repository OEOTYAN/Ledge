import AppKit
import CoreGraphics
import IOKit.pwr_mgt
import LocalAuthentication
import LocalAuthenticationEmbeddedUI
import OpenDirectory
import QuartzCore
import LedgeCore

private enum PasswordVerificationResult {
    case valid
    case invalid
    case unavailable
}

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
    private var authEnteredAt: CFTimeInterval = 0
    private var bioAuthContext: LAContext?
    private var fallbackAuthContext: LAContext?
    private var verifyingPassword = false
    private weak var previouslyActiveApp: NSRunningApplication?
    var isRecordingHotkey = false
    var onStateChanged: ((LockScreenPhase) -> Void)?

    var phase: LockScreenPhase { stateMachine.phase }
    var isLocked: Bool { stateMachine.isCoveringScreen }

    var ownWindowIDs: Set<CGWindowID> {
        var ids = Set<CGWindowID>()
        for win in windows {
            if let id = CGWindowID(exactly: win.windowNumber), id > 0 {
                ids.insert(id)
            }
        }
        return ids
    }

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
            rebuildOverlayWindows(preserveAuthState: stateMachine.phase == .authenticating)
        }
    }

    func screensChanged() {
        guard stateMachine.isCoveringScreen else { return }
        rebuildOverlayWindows(preserveAuthState: stateMachine.phase == .authenticating)
    }

    func stop() {
        unlockNow()
        stopHotkeyTap()
    }

    func lock() {
        guard stateMachine.lock() else { return }
        lockedAt = CACurrentMediaTime()
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previouslyActiveApp = front
        } else {
            previouslyActiveApp = nil
        }
        // Notify delegate BEFORE showing overlay so taskbar & window controls hide immediately.
        onStateChanged?(stateMachine.phase)
        acquireSleepAssertionIfNeeded()
        rebuildOverlayWindows(animated: true, preserveAuthState: false)
        startClockTimer()
        startInputBlockTap()
    }

    func requestUnlock() {
        guard stateMachine.isCoveringScreen else { return }
        guard CACurrentMediaTime() - lockedAt >= 0.30 else { return }

        let config = store.configuration.lockScreen
        guard config.requireAuthentication else {
            unlockNow()
            return
        }

        if stateMachine.phase == .authenticating {
            refocusSignIn()
            return
        }

        guard stateMachine.beginAuthentication() else { return }
        authEnteredAt = CACurrentMediaTime()
        verifyingPassword = false
        onStateChanged?(stateMachine.phase)

        for win in windows {
            win.setSignInMode(true, animated: true)
            win.orderFrontRegardless()
        }
        focusPrimarySignIn()
        startInlineBiometricAuth()
    }

    func refocusSignIn() {
        guard stateMachine.phase == .authenticating else { return }
        for win in windows {
            win.orderFrontRegardless()
        }
        focusPrimarySignIn()
        if bioAuthContext == nil {
            startInlineBiometricAuth()
        }
    }

    func cancelAuthentication() {
        guard stateMachine.phase == .authenticating else { return }
        cancelBiometricAuth()
        fallbackAuthContext?.invalidate()
        fallbackAuthContext = nil
        verifyingPassword = false
        stateMachine.authenticationCancelled()
        for win in windows {
            win.allowsKeyFocus = false
            win.setSignInMode(false, animated: true)
            win.orderFrontRegardless()
        }
        if let prev = previouslyActiveApp, !prev.isTerminated {
            prev.activate(options: [])
        }
        onStateChanged?(stateMachine.phase)
    }

    func unlockNow() {
        guard stateMachine.isCoveringScreen else { return }
        cancelBiometricAuth()
        fallbackAuthContext?.invalidate()
        fallbackAuthContext = nil
        verifyingPassword = false
        stateMachine.forceUnlock()
        finishUnlock()
    }

    private func focusPrimarySignIn() {
        guard let primary = windows.first(where: { $0.isPrimary }) ?? windows.first else { return }
        primary.allowsKeyFocus = true
        NSApp.activate(ignoringOtherApps: true)
        primary.makeKeyAndOrderFront(nil)
        primary.focusPasswordField()
    }

    private func handlePasswordSubmission(_ password: String) {
        guard stateMachine.phase == .authenticating else { return }
        guard !verifyingPassword else { return }
        // Prevent the Return/Enter key that woke the sign-in screen from immediately failing with an empty password.
        if password.isEmpty && (CACurrentMediaTime() - authEnteredAt < 0.35) {
            return
        }
        guard !password.isEmpty else {
            primaryWindow?.showPasswordError("请输入系统登录密码")
            return
        }

        verifyingPassword = true
        primaryWindow?.setVerifying(true)
        Self.verifySystemPassword(password) { [weak self] result in
            DispatchQueue.main.async {
                guard let self, self.stateMachine.phase == .authenticating else { return }
                self.verifyingPassword = false
                self.primaryWindow?.setVerifying(false)
                switch result {
                case .valid:
                    self.cancelBiometricAuth()
                    self.stateMachine.authenticationSucceeded()
                    self.finishUnlock()
                case .invalid:
                    self.primaryWindow?.showPasswordError("密码不正确，请重试")
                    self.focusPrimarySignIn()
                case .unavailable:
                    self.runFallbackSystemAuthentication()
                }
            }
        }
    }

    // MARK: - Inline Touch ID / Apple Watch (LocalAuthenticationEmbeddedUI)

    private func startInlineBiometricAuth() {
        cancelBiometricAuth()
        guard stateMachine.phase == .authenticating, let primary = primaryWindow else { return }

        let context = LAContext()
        var err: NSError?
        let policy: LAPolicy
        if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometricsOrWatch, error: &err) {
            policy = .deviceOwnerAuthenticationWithBiometricsOrWatch
        } else if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err) {
            policy = .deviceOwnerAuthenticationWithBiometrics
        } else {
            primary.configureBiometricView(context: nil, biometryType: context.biometryType, retryVisible: false)
            return
        }

        bioAuthContext = context
        primary.configureBiometricView(context: context, biometryType: context.biometryType, retryVisible: false)
        primary.contentView?.layoutSubtreeIfNeeded()

        // Evaluate on the next RunLoop tick so LAAuthenticationView is attached & laid out in the window server first.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.bioAuthContext === context, self.stateMachine.phase == .authenticating else { return }
            context.evaluatePolicy(policy, localizedReason: "解锁 Ledge 锁屏") { [weak self] success, _ in
                DispatchQueue.main.async {
                    guard let self else { return }
                    guard self.bioAuthContext === context else { return }
                    self.bioAuthContext = nil
                    guard self.stateMachine.phase == .authenticating else { return }
                    if success {
                        self.stateMachine.authenticationSucceeded()
                        self.finishUnlock()
                    } else {
                        self.primaryWindow?.configureBiometricView(
                            context: nil,
                            biometryType: context.biometryType,
                            retryVisible: true
                        )
                        self.focusPrimarySignIn()
                    }
                }
            }
        }
    }

    private func cancelBiometricAuth() {
        bioAuthContext?.invalidate()
        bioAuthContext = nil
    }

    /// Safety net only when OpenDirectory cannot locate the user record at all.
    private func runFallbackSystemAuthentication() {
        fallbackAuthContext?.invalidate()
        let context = LAContext()
        var authError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) else {
            unlockNow()
            return
        }
        fallbackAuthContext = context
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "解锁 Ledge 锁屏") { [weak self] success, _ in
            DispatchQueue.main.async {
                guard let self, self.fallbackAuthContext === context else { return }
                self.fallbackAuthContext = nil
                guard self.stateMachine.phase == .authenticating else { return }
                if success {
                    self.stateMachine.authenticationSucceeded()
                    self.finishUnlock()
                } else {
                    self.focusPrimarySignIn()
                }
            }
        }
    }

    private static func verifySystemPassword(_ password: String, completion: @escaping (PasswordVerificationResult) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let username = NSUserName()
            let session = ODSession.default()
            let nodeTypes: [ODNodeType] = [
                ODNodeType(kODNodeTypeAuthentication),
                ODNodeType(kODNodeTypeLocalNodes)
            ]
            var foundRecord: ODRecord?
            for type in nodeTypes {
                if let node = try? ODNode(session: session, type: type),
                   let record = try? node.record(withRecordType: kODRecordTypeUsers, name: username, attributes: nil) {
                    foundRecord = record
                    break
                }
            }
            guard let record = foundRecord else {
                completion(.unavailable)
                return
            }
            do {
                try record.verifyPassword(password)
                completion(.valid)
            } catch {
                completion(.invalid)
            }
        }
    }

    private var primaryWindow: LockScreenWindow? {
        windows.first(where: { $0.isPrimary }) ?? windows.first
    }

    private func finishUnlock() {
        stopInputBlockTap()
        stopClockTimer()
        releaseSleepAssertion()
        let toClose = windows
        windows.removeAll()
        let restoreApp = previouslyActiveApp
        previouslyActiveApp = nil
        for w in toClose {
            w.allowsKeyFocus = false
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            for w in toClose { w.animator().alphaValue = 0 }
        }, completionHandler: {
            for w in toClose { w.orderOut(nil); w.close() }
        })
        if let restoreApp, !restoreApp.isTerminated {
            restoreApp.activate(options: [])
        }
        onStateChanged?(stateMachine.phase)
    }

    // MARK: - Overlay Windows

    private func rebuildOverlayWindows(animated: Bool = false, preserveAuthState: Bool = false) {
        let oldWindows = windows
        windows.removeAll()

        let config = store.configuration
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            unlockNow()
            return
        }
        let primaryScreen = screens.first
        let avatarImage = Self.loadCurrentUserAvatar()

        for screen in screens {
            let isPrimary = (screen == primaryScreen)
            let win = LockScreenWindow(
                screen: screen,
                isPrimary: isPrimary,
                lockConfig: config.lockScreen,
                showSeconds: config.showClockSeconds,
                avatarImage: isPrimary ? avatarImage : nil
            )
            win.onUnlockRequested = { [weak self] in self?.requestUnlock() }
            win.onSubmitPassword = { [weak self] pwd in self?.handlePasswordSubmission(pwd) }
            win.onCancelSignIn = { [weak self] in self?.cancelAuthentication() }
            win.onRetryBiometric = { [weak self] in self?.startInlineBiometricAuth() }
            win.onBackgroundClickDuringAuth = { [weak self] in self?.focusPrimarySignIn() }
            if preserveAuthState {
                win.setSignInMode(true, animated: false)
            }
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

        if preserveAuthState {
            focusPrimarySignIn()
            startInlineBiometricAuth()
        }
    }

    private static func loadCurrentUserAvatar() -> NSImage? {
        let session = ODSession.default()
        guard let node = try? ODNode(session: session, type: ODNodeType(kODNodeTypeLocalNodes)),
              let record = try? node.record(
                  withRecordType: kODRecordTypeUsers,
                  name: NSUserName(),
                  attributes: [kODAttributeTypeJPEGPhoto]
              ),
              let values = try? record.values(forAttribute: kODAttributeTypeJPEGPhoto),
              let photoData = values.first as? Data,
              let image = NSImage(data: photoData) else {
            return nil
        }
        return image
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
            // While covering screen, blockTap owns key filtering so we never double-trigger.
            if controller.stateMachine.isCoveringScreen && controller.blockTap != nil {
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
            case .cancelAuthentication:
                DispatchQueue.main.async { controller.cancelAuthentication() }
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

    // MARK: - Active Input Blocking & Shortcut Filtering Tap (Active across .locked and .authenticating)

    private func startInputBlockTap() {
        guard blockTap == nil else {
            if let blockTap { CGEvent.tapEnable(tap: blockTap, enable: true) }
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
                if let tap = controller.blockTap, controller.stateMachine.isCoveringScreen {
                    CGEvent.tapEnable(tap: tap, enable: true)
                }
                return Unmanaged.passUnretained(event)
            }
            let phase = controller.stateMachine.phase
            guard phase != .unlocked else {
                return Unmanaged.passUnretained(event)
            }

            if type == .keyDown {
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
                    return nil
                case .triggerUnlock:
                    DispatchQueue.main.async { controller.requestUnlock() }
                    return nil
                case .cancelAuthentication:
                    DispatchQueue.main.async { controller.cancelAuthentication() }
                    return nil
                }
            }

            if phase == .locked {
                if type == .leftMouseUp {
                    DispatchQueue.main.async { controller.requestUnlock() }
                }
                return nil
            }

            // phase == .authenticating:
            // Allow left mouse clicks & keyUp/flagsChanged so our .screenSaver-level sign-in UI works smoothly,
            // while blocking stray right-click/other-mouse/scroll events.
            switch type {
            case .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp, .leftMouseDragged:
                return Unmanaged.passUnretained(event)
            default:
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
        blockTap = tap
        blockSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func stopInputBlockTap() {
        if let blockSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), blockSource, .commonModes) }
        if let blockTap { CFMachPortInvalidate(blockTap) }
        blockSource = nil
        blockTap = nil
    }
}

// MARK: - Windows 11-Style Full-Screen Lock & Inline Sign-In Window

private final class LockScreenWindow: NSPanel, NSTextFieldDelegate {
    let isPrimary: Bool
    var allowsKeyFocus = false
    var onUnlockRequested: (() -> Void)?
    var onSubmitPassword: ((String) -> Void)?
    var onCancelSignIn: (() -> Void)?
    var onRetryBiometric: (() -> Void)?
    var onBackgroundClickDuringAuth: (() -> Void)?

    private let lockConfig: LockScreenConfiguration
    private let showSeconds: Bool
    private let avatarImage: NSImage?
    private var inSignInMode = false

    // Curtain layer (Windows 11 Clock Screen)
    private let curtainContainer = NSView()
    private let timeLabel = NSTextField(labelWithString: "")
    private let dateLabel = NSTextField(labelWithString: "")
    private let unlockButton = LockUnlockPillView()
    private let hintLabel = NSTextField(labelWithString: "")

    // Sign-In layer (Windows 11 Inline Auth Screen)
    private let authDimView = NSView()
    private let signInContainer = NSView()
    private let passwordCapsule = NSView()
    private let passwordField = NSSecureTextField()
    private let submitButton = NSButton()
    private let spinner = NSProgressIndicator()
    private let errorLabel = NSTextField(labelWithString: "")
    private let biometricHost = NSStackView()
    private let backButton = NSButton()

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

    init(
        screen: NSScreen,
        isPrimary: Bool,
        lockConfig: LockScreenConfiguration,
        showSeconds: Bool,
        avatarImage: NSImage?
    ) {
        self.isPrimary = isPrimary
        self.lockConfig = lockConfig
        self.showSeconds = showSeconds
        self.avatarImage = avatarImage
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        // Strictly above apps, WindowControlsPanel (4), Dock (20), Menu Bar (24), and Taskbar (25) at ALL times.
        level = .screenSaver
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

    override var canBecomeKey: Bool { allowsKeyFocus }
    override var canBecomeMain: Bool { false }

    override func mouseUp(with event: NSEvent) {
        if inSignInMode {
            onBackgroundClickDuringAuth?()
        } else {
            onUnlockRequested?()
        }
    }

    func updateClock(_ date: Date) {
        timeLabel.stringValue = (showSeconds ? Self.timeHMSFormatter : Self.timeHMFormatter).string(from: date)
        dateLabel.stringValue = Self.dateFormatter.string(from: date)
    }

    func setSignInMode(_ active: Bool, animated: Bool) {
        inSignInMode = active
        guard isPrimary else {
            if animated {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.20
                    authDimView.animator().alphaValue = active ? 0.35 : 0.0
                }
            } else {
                authDimView.alphaValue = active ? 0.35 : 0.0
            }
            return
        }

        if active {
            passwordField.stringValue = ""
            errorLabel.stringValue = ""
            errorLabel.isHidden = true
            setVerifying(false)
            signInContainer.isHidden = false
        }

        let applyState = {
            self.authDimView.alphaValue = active ? 1.0 : 0.0
            self.curtainContainer.alphaValue = active ? 0.0 : 1.0
            self.signInContainer.alphaValue = active ? 1.0 : 0.0
        }

        if animated {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.20
                ctx.allowsImplicitAnimation = true
                self.authDimView.animator().alphaValue = active ? 1.0 : 0.0
                self.curtainContainer.animator().alphaValue = active ? 0.0 : 1.0
                self.signInContainer.animator().alphaValue = active ? 1.0 : 0.0
            }, completionHandler: {
                if !self.inSignInMode {
                    self.signInContainer.isHidden = true
                    self.passwordField.stringValue = ""
                }
            })
        } else {
            applyState()
            if !active {
                signInContainer.isHidden = true
            }
        }
    }

    func focusPasswordField() {
        guard isPrimary, inSignInMode else { return }
        makeFirstResponder(passwordField)
    }

    func setVerifying(_ verifying: Bool) {
        guard isPrimary else { return }
        passwordField.isEnabled = !verifying
        submitButton.isHidden = verifying
        spinner.isHidden = !verifying
        if verifying {
            spinner.startAnimation(nil)
        } else {
            spinner.stopAnimation(nil)
        }
    }

    func showPasswordError(_ message: String) {
        guard isPrimary else { return }
        passwordField.stringValue = ""
        errorLabel.stringValue = message
        errorLabel.isHidden = false
        shakePasswordCapsule()
    }

    func configureBiometricView(context: LAContext?, biometryType: LABiometryType, retryVisible: Bool) {
        guard isPrimary else { return }
        for view in biometricHost.arrangedSubviews {
            biometricHost.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        let bioName = biometryType == .faceID ? "面容 ID" : "触控 ID"

        if let context {
            let authView = LAAuthenticationView(context: context, controlSize: .regular)
            authView.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                authView.widthAnchor.constraint(equalToConstant: 36),
                authView.heightAnchor.constraint(equalToConstant: 36)
            ])
            let label = NSTextField(labelWithString: "轻触\(bioName)或输入密码解锁")
            label.font = .systemFont(ofSize: 13, weight: .medium)
            label.textColor = NSColor.white.withAlphaComponent(0.86)
            biometricHost.addArrangedSubview(authView)
            biometricHost.addArrangedSubview(label)
            biometricHost.isHidden = false
        } else if retryVisible {
            let retryBtn = NSButton(title: "", target: self, action: #selector(retryBiometricClicked))
            retryBtn.isBordered = false
            retryBtn.wantsLayer = true
            retryBtn.layer?.cornerRadius = 14
            retryBtn.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.14).cgColor
            retryBtn.layer?.borderWidth = 1
            retryBtn.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
            retryBtn.contentTintColor = .white
            retryBtn.attributedTitle = NSAttributedString(
                string: " 重试\(bioName)",
                attributes: [
                    .foregroundColor: NSColor.white,
                    .font: NSFont.systemFont(ofSize: 12.5, weight: .medium)
                ]
            )
            retryBtn.image = NSImage(systemSymbolName: "touchid", accessibilityDescription: bioName)?
                .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
            retryBtn.imagePosition = .imageLeading
            retryBtn.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                retryBtn.heightAnchor.constraint(equalToConstant: 30),
                retryBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 132)
            ])
            biometricHost.addArrangedSubview(retryBtn)
            biometricHost.isHidden = false
        } else {
            biometricHost.isHidden = true
        }
    }

    // MARK: - NSTextFieldDelegate

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            submitPasswordClicked()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            onCancelSignIn?()
            return true
        }
        return false
    }

    func controlTextDidChange(_ obj: Notification) {
        if !errorLabel.isHidden {
            errorLabel.isHidden = true
        }
    }

    @objc private func submitPasswordClicked() {
        onSubmitPassword?(passwordField.stringValue)
    }

    @objc private func backToCurtainClicked() {
        onCancelSignIn?()
    }

    @objc private func retryBiometricClicked() {
        onRetryBiometric?()
    }

    private func shakePasswordCapsule() {
        guard let layer = passwordCapsule.layer else { return }
        let anim = CAKeyframeAnimation(keyPath: "transform.translation.x")
        anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
        anim.duration = 0.34
        anim.values = [0, -10, 10, -8, 8, -4, 4, 0]
        layer.add(anim, forKey: "shake")
    }

    // MARK: - UI Construction

    private func buildUI(for screen: NSScreen) {
        let size = screen.frame.size
        let root = NSView(frame: CGRect(origin: .zero, size: size))
        root.wantsLayer = true
        root.appearance = NSAppearance(named: .darkAqua)

        // 1. Backdrop
        let backdrop = LockBackdropView(
            frame: root.bounds,
            style: lockConfig.backgroundStyle,
            wallpaperImage: lockConfig.backgroundStyle == .wallpaper ? Self.loadWallpaper(for: screen) : nil
        )
        backdrop.autoresizingMask = [.width, .height]
        root.addSubview(backdrop)

        // 2. Deeper blur/dim overlay shown during Windows 11 Sign-In state
        authDimView.frame = root.bounds
        authDimView.autoresizingMask = [.width, .height]
        authDimView.wantsLayer = true
        authDimView.alphaValue = 0
        let authBlur = NSVisualEffectView(frame: authDimView.bounds)
        authBlur.autoresizingMask = [.width, .height]
        authBlur.material = .fullScreenUI
        authBlur.blendingMode = .withinWindow
        authBlur.state = .active
        authBlur.alphaValue = 0.55
        authDimView.addSubview(authBlur)
        let darkScrim = NSView(frame: authDimView.bounds)
        darkScrim.autoresizingMask = [.width, .height]
        darkScrim.wantsLayer = true
        darkScrim.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.32).cgColor
        authDimView.addSubview(darkScrim)
        root.addSubview(authDimView)

        // 3. Curtain container (Clock + Date + Optional status pill + Unlock pill)
        curtainContainer.frame = root.bounds
        curtainContainer.autoresizingMask = [.width, .height]
        curtainContainer.wantsLayer = true
        root.addSubview(curtainContainer)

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
        curtainContainer.addSubview(heroStack)

        if isPrimary {
            NSLayoutConstraint.activate([
                heroStack.centerXAnchor.constraint(equalTo: curtainContainer.centerXAnchor),
                heroStack.topAnchor.constraint(equalTo: curtainContainer.topAnchor, constant: round(size.height * 0.16))
            ])
        } else {
            NSLayoutConstraint.activate([
                heroStack.centerXAnchor.constraint(equalTo: curtainContainer.centerXAnchor),
                heroStack.centerYAnchor.constraint(equalTo: curtainContainer.centerYAnchor, constant: -24)
            ])
        }

        let message = lockConfig.customMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        if isPrimary && !message.isEmpty {
            let msgPill = makeStatusMessagePill(message)
            curtainContainer.addSubview(msgPill)
            NSLayoutConstraint.activate([
                msgPill.centerXAnchor.constraint(equalTo: curtainContainer.centerXAnchor),
                msgPill.topAnchor.constraint(equalTo: heroStack.bottomAnchor, constant: 28)
            ])
        }

        if isPrimary {
            unlockButton.configure(requiresAuth: lockConfig.requireAuthentication)
            unlockButton.onClick = { [weak self] in self?.onUnlockRequested?() }
            curtainContainer.addSubview(unlockButton)

            let sleepHint = lockConfig.preventSleep ? "后台任务与屏幕保持唤醒" : "锁屏保护中"
            hintLabel.stringValue = "按 \(lockConfig.hotkey.displayString) 或空格键解锁 · \(sleepHint)"
            hintLabel.font = .systemFont(ofSize: 12.5, weight: .regular)
            hintLabel.textColor = NSColor.white.withAlphaComponent(0.64)
            hintLabel.alignment = .center
            hintLabel.translatesAutoresizingMaskIntoConstraints = false
            curtainContainer.addSubview(hintLabel)

            NSLayoutConstraint.activate([
                hintLabel.centerXAnchor.constraint(equalTo: curtainContainer.centerXAnchor),
                hintLabel.bottomAnchor.constraint(equalTo: curtainContainer.bottomAnchor, constant: -34),
                unlockButton.centerXAnchor.constraint(equalTo: curtainContainer.centerXAnchor),
                unlockButton.bottomAnchor.constraint(equalTo: hintLabel.topAnchor, constant: -14)
            ])

            buildSignInUI(in: root)
        }

        contentView = root
    }

    private func buildSignInUI(in root: NSView) {
        signInContainer.frame = root.bounds
        signInContainer.autoresizingMask = [.width, .height]
        signInContainer.wantsLayer = true
        signInContainer.alphaValue = 0
        signInContainer.isHidden = true
        root.addSubview(signInContainer)

        // Avatar circle (Windows 11 style)
        let avatarRing = NSView()
        avatarRing.wantsLayer = true
        avatarRing.layer?.cornerRadius = 52
        avatarRing.layer?.masksToBounds = true
        avatarRing.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.14).cgColor
        avatarRing.layer?.borderWidth = 1.5
        avatarRing.layer?.borderColor = NSColor.white.withAlphaComponent(0.28).cgColor
        avatarRing.translatesAutoresizingMaskIntoConstraints = false

        let avatarView = NSImageView()
        avatarView.translatesAutoresizingMaskIntoConstraints = false
        if let avatarImage {
            avatarView.image = avatarImage
            avatarView.imageScaling = .scaleAxesIndependently
            avatarView.wantsLayer = true
            avatarView.layer?.cornerRadius = 52
            avatarView.layer?.masksToBounds = true
        } else {
            avatarView.image = NSImage(systemSymbolName: "person.fill", accessibilityDescription: "User")?
                .withSymbolConfiguration(.init(pointSize: 44, weight: .regular))
            avatarView.contentTintColor = NSColor.white.withAlphaComponent(0.88)
        }
        avatarRing.addSubview(avatarView)

        NSLayoutConstraint.activate([
            avatarRing.widthAnchor.constraint(equalToConstant: 104),
            avatarRing.heightAnchor.constraint(equalToConstant: 104),
            avatarView.centerXAnchor.constraint(equalTo: avatarRing.centerXAnchor),
            avatarView.centerYAnchor.constraint(equalTo: avatarRing.centerYAnchor),
            avatarView.widthAnchor.constraint(equalToConstant: avatarImage != nil ? 104 : 52),
            avatarView.heightAnchor.constraint(equalToConstant: avatarImage != nil ? 104 : 52)
        ])

        // Display name
        let fullName = NSFullUserName().trimmingCharacters(in: .whitespacesAndNewlines)
        let nameLabel = NSTextField(labelWithString: fullName.isEmpty ? NSUserName() : fullName)
        nameLabel.font = .systemFont(ofSize: 26, weight: .semibold)
        nameLabel.textColor = .white
        nameLabel.alignment = .center
        nameLabel.translatesAutoresizingMaskIntoConstraints = false

        // Password capsule (Windows 11 Fluent input box with bottom accent bar)
        passwordCapsule.wantsLayer = true
        passwordCapsule.layer?.cornerRadius = 8
        passwordCapsule.layer?.masksToBounds = true
        passwordCapsule.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.46).cgColor
        passwordCapsule.layer?.borderWidth = 1
        passwordCapsule.layer?.borderColor = NSColor.white.withAlphaComponent(0.24).cgColor
        passwordCapsule.translatesAutoresizingMaskIntoConstraints = false

        let accentLine = NSView()
        accentLine.wantsLayer = true
        accentLine.layer?.backgroundColor = NSColor(calibratedRed: 0.35, green: 0.72, blue: 1.0, alpha: 0.92).cgColor
        accentLine.translatesAutoresizingMaskIntoConstraints = false

        passwordField.placeholderAttributedString = NSAttributedString(
            string: "输入系统登录密码",
            attributes: [
                .foregroundColor: NSColor.white.withAlphaComponent(0.50),
                .font: NSFont.systemFont(ofSize: 14, weight: .regular)
            ]
        )
        passwordField.isBordered = false
        passwordField.drawsBackground = false
        passwordField.focusRingType = .none
        passwordField.font = .systemFont(ofSize: 14, weight: .regular)
        passwordField.textColor = .white
        passwordField.delegate = self
        passwordField.translatesAutoresizingMaskIntoConstraints = false

        submitButton.isBordered = false
        submitButton.wantsLayer = true
        submitButton.layer?.cornerRadius = 6
        submitButton.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.16).cgColor
        submitButton.image = NSImage(systemSymbolName: "arrow.right", accessibilityDescription: "Unlock")?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
        submitButton.contentTintColor = .white
        submitButton.target = self
        submitButton.action = #selector(submitPasswordClicked)
        submitButton.translatesAutoresizingMaskIntoConstraints = false

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.isHidden = true
        spinner.translatesAutoresizingMaskIntoConstraints = false

        passwordCapsule.addSubview(passwordField)
        passwordCapsule.addSubview(submitButton)
        passwordCapsule.addSubview(spinner)
        passwordCapsule.addSubview(accentLine)

        NSLayoutConstraint.activate([
            passwordCapsule.widthAnchor.constraint(equalToConstant: 304),
            passwordCapsule.heightAnchor.constraint(equalToConstant: 42),

            passwordField.leadingAnchor.constraint(equalTo: passwordCapsule.leadingAnchor, constant: 14),
            passwordField.trailingAnchor.constraint(equalTo: submitButton.leadingAnchor, constant: -8),
            passwordField.centerYAnchor.constraint(equalTo: passwordCapsule.centerYAnchor),

            submitButton.trailingAnchor.constraint(equalTo: passwordCapsule.trailingAnchor, constant: -6),
            submitButton.centerYAnchor.constraint(equalTo: passwordCapsule.centerYAnchor),
            submitButton.widthAnchor.constraint(equalToConstant: 30),
            submitButton.heightAnchor.constraint(equalToConstant: 30),

            spinner.centerXAnchor.constraint(equalTo: submitButton.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: submitButton.centerYAnchor),

            accentLine.leadingAnchor.constraint(equalTo: passwordCapsule.leadingAnchor),
            accentLine.trailingAnchor.constraint(equalTo: passwordCapsule.trailingAnchor),
            accentLine.bottomAnchor.constraint(equalTo: passwordCapsule.bottomAnchor),
            accentLine.heightAnchor.constraint(equalToConstant: 2)
        ])

        // Error label
        errorLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        errorLabel.textColor = NSColor(calibratedRed: 1.0, green: 0.56, blue: 0.52, alpha: 1.0)
        errorLabel.alignment = .center
        errorLabel.isHidden = true
        errorLabel.translatesAutoresizingMaskIntoConstraints = false

        // Inline biometric row (Touch ID / Apple Watch via LocalAuthenticationEmbeddedUI)
        biometricHost.orientation = .horizontal
        biometricHost.alignment = .centerY
        biometricHost.spacing = 10
        biometricHost.isHidden = true
        biometricHost.translatesAutoresizingMaskIntoConstraints = false

        // Subtle return button
        backButton.isBordered = false
        backButton.attributedTitle = NSAttributedString(
            string: "返回锁屏 (Esc)",
            attributes: [
                .foregroundColor: NSColor.white.withAlphaComponent(0.72),
                .font: NSFont.systemFont(ofSize: 12.5, weight: .regular)
            ]
        )
        backButton.target = self
        backButton.action = #selector(backToCurtainClicked)
        backButton.translatesAutoresizingMaskIntoConstraints = false

        let centerStack = NSStackView(views: [avatarRing, nameLabel, passwordCapsule, errorLabel, biometricHost, backButton])
        centerStack.orientation = .vertical
        centerStack.alignment = .centerX
        centerStack.spacing = 14
        centerStack.setCustomSpacing(18, after: nameLabel)
        centerStack.setCustomSpacing(10, after: passwordCapsule)
        centerStack.setCustomSpacing(18, after: biometricHost)
        centerStack.translatesAutoresizingMaskIntoConstraints = false
        signInContainer.addSubview(centerStack)

        NSLayoutConstraint.activate([
            centerStack.centerXAnchor.constraint(equalTo: signInContainer.centerXAnchor),
            centerStack.centerYAnchor.constraint(equalTo: signInContainer.centerYAnchor, constant: -16)
        ])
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

    func configure(requiresAuth: Bool) {
        let symbol = requiresAuth ? "lock.fill" : "lock.open.fill"
        iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Unlock")?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        titleLabel.stringValue = requiresAuth ? "点击解锁（触控 ID / 密码）" : "点击解锁"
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

