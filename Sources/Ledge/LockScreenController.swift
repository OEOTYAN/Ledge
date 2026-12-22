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
    private var failedAuthAttempts = 0
    private var nextAllowedAuthAttemptAt: CFTimeInterval = 0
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
        let now = CACurrentMediaTime()
        if now < nextAllowedAuthAttemptAt {
            let remaining = Int(ceil(nextAllowedAuthAttemptAt - now))
            primaryWindow?.showPasswordError(L10n.t("尝试次数过多，请 \(remaining) 秒后再试", "Too many attempts. Try again in \(remaining)s."))
            return
        }
        // Prevent the Return/Enter key that woke the sign-in screen from immediately failing with an empty password.
        if password.isEmpty && (now - authEnteredAt < 0.35) {
            return
        }

        let lockConfig = store.configuration.lockScreen
        let authMode = lockConfig.effectiveAuthMode
        guard !password.isEmpty else {
            let msg = authMode == .independentPIN
                ? L10n.t("请输入 6–16 位解锁 PIN", "Enter your 6–16 character unlock PIN")
                : L10n.t("请输入系统登录密码", "Enter your macOS login password")
            primaryWindow?.showPasswordError(msg)
            return
        }

        verifyingPassword = true
        primaryWindow?.setVerifying(true)
        let handleResult: (PasswordVerificationResult) -> Void = { [weak self] result in
            DispatchQueue.main.async {
                guard let self, self.stateMachine.phase == .authenticating else { return }
                self.verifyingPassword = false
                self.primaryWindow?.setVerifying(false)
                switch result {
                case .valid:
                    self.failedAuthAttempts = 0
                    self.nextAllowedAuthAttemptAt = 0
                    self.cancelBiometricAuth()
                    self.stateMachine.authenticationSucceeded()
                    self.finishUnlock()
                case .invalid:
                    self.failedAuthAttempts += 1
                    let cooldown: CFTimeInterval = self.failedAuthAttempts >= 8 ? 10 : (self.failedAuthAttempts >= 5 ? 3 : 0)
                    if cooldown > 0 {
                        self.nextAllowedAuthAttemptAt = CACurrentMediaTime() + cooldown
                        let sec = Int(cooldown)
                        self.primaryWindow?.showPasswordError(
                            authMode == .independentPIN
                                ? L10n.t("PIN 不正确，请 \(sec) 秒后重试", "Incorrect PIN. Try again in \(sec)s.")
                                : L10n.t("密码不正确，请 \(sec) 秒后重试", "Incorrect password. Try again in \(sec)s.")
                        )
                    } else {
                        self.primaryWindow?.showPasswordError(
                            authMode == .independentPIN
                                ? L10n.t("PIN 不正确，请重试", "Incorrect PIN. Please try again.")
                                : L10n.t("密码不正确，请重试", "Incorrect password. Please try again.")
                        )
                    }
                    self.focusPrimarySignIn()
                case .unavailable:
                    self.runFallbackSystemAuthentication()
                }
            }
        }

        if authMode == .independentPIN, let record = lockConfig.pinHash {
            DispatchQueue.global(qos: .userInitiated).async {
                let ok = LockScreenPINHasher.verify(pin: password, against: record)
                handleResult(ok ? .valid : .invalid)
            }
        } else {
            Self.verifySystemPassword(password, completion: handleResult)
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
            context.evaluatePolicy(policy, localizedReason: L10n.t("解锁 Ledge 锁屏", "Unlock Ledge Lock Screen")) { [weak self] success, _ in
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
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: L10n.t("解锁 Ledge 锁屏", "Unlock Ledge Lock Screen")) { [weak self] success, _ in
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
        failedAuthAttempts = 0
        nextAllowedAuthAttemptAt = 0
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
                showSeconds: config.lockScreen.showSeconds,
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
    private static func formatLocalizedDate(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = L10n.dateLocale
        f.dateFormat = L10n.isChinese ? "M月d日 EEEE" : "EEEE, MMMM d"
        return f.string(from: date)
    }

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
        dateLabel.stringValue = Self.formatLocalizedDate(date)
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

        let bioName = biometryType == .faceID ? L10n.t("面容 ID", "Face ID") : L10n.t("触控 ID", "Touch ID")

        if let context {
            let authView = LAAuthenticationView(context: context, controlSize: .regular)
            authView.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                authView.widthAnchor.constraint(equalToConstant: 36),
                authView.heightAnchor.constraint(equalToConstant: 36)
            ])
            let label = NSTextField(labelWithString: L10n.t("轻触\(bioName)或输入密码解锁", "Use \(bioName) or enter password"))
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
                string: L10n.t(" 重试\(bioName)", " Retry \(bioName)"),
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
        let secret = passwordField.stringValue
        passwordField.stringValue = ""
        onSubmitPassword?(secret)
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
        let resolvedImage = Self.loadBackgroundImage(for: screen, config: lockConfig)
        let palette = LockThemePalette.resolve(config: lockConfig)
        let backdrop = LockBackdropView(
            frame: root.bounds,
            config: lockConfig,
            palette: palette,
            backgroundImage: resolvedImage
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

        let isBottomLeft = isPrimary && lockConfig.clockPosition == .bottomLeft
        let textAlign: NSTextAlignment = isBottomLeft ? .left : .center
        timeLabel.font = Self.clockFont(config: lockConfig, isPrimary: isPrimary)
        timeLabel.textColor = .white
        timeLabel.alignment = textAlign
        timeLabel.shadow = textShadow
        timeLabel.translatesAutoresizingMaskIntoConstraints = false

        let dateFontSize: CGFloat = {
            guard isPrimary else { return 17 }
            switch lockConfig.clockSize {
            case .small: return 19
            case .medium: return 22
            case .large: return 25
            }
        }()
        dateLabel.font = .systemFont(ofSize: dateFontSize, weight: lockConfig.clockFontStyle == .thin ? .light : .medium)
        dateLabel.textColor = NSColor.white.withAlphaComponent(0.92)
        dateLabel.alignment = textAlign
        dateLabel.shadow = textShadow
        dateLabel.isHidden = !lockConfig.showDate
        dateLabel.translatesAutoresizingMaskIntoConstraints = false

        let heroStack = NSStackView(views: [timeLabel, dateLabel])
        heroStack.orientation = .vertical
        heroStack.alignment = isBottomLeft ? .leading : .centerX
        heroStack.spacing = 6
        heroStack.translatesAutoresizingMaskIntoConstraints = false
        curtainContainer.addSubview(heroStack)

        if isPrimary {
            switch lockConfig.clockPosition {
            case .topCenter:
                NSLayoutConstraint.activate([
                    heroStack.centerXAnchor.constraint(equalTo: curtainContainer.centerXAnchor),
                    heroStack.topAnchor.constraint(equalTo: curtainContainer.topAnchor, constant: round(size.height * 0.16))
                ])
            case .center:
                NSLayoutConstraint.activate([
                    heroStack.centerXAnchor.constraint(equalTo: curtainContainer.centerXAnchor),
                    heroStack.centerYAnchor.constraint(equalTo: curtainContainer.centerYAnchor, constant: -36)
                ])
            case .bottomLeft:
                NSLayoutConstraint.activate([
                    heroStack.leadingAnchor.constraint(equalTo: curtainContainer.leadingAnchor, constant: 68),
                    heroStack.bottomAnchor.constraint(equalTo: curtainContainer.bottomAnchor, constant: -116)
                ])
            }
        } else {
            NSLayoutConstraint.activate([
                heroStack.centerXAnchor.constraint(equalTo: curtainContainer.centerXAnchor),
                heroStack.centerYAnchor.constraint(equalTo: curtainContainer.centerYAnchor, constant: -24)
            ])
        }

        let message = lockConfig.customMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        if isPrimary && lockConfig.showStatusMessage && !message.isEmpty {
            let msgPill = makeStatusMessagePill(message, accentColor: palette.accent)
            curtainContainer.addSubview(msgPill)
            if isBottomLeft {
                NSLayoutConstraint.activate([
                    msgPill.leadingAnchor.constraint(equalTo: heroStack.leadingAnchor),
                    msgPill.bottomAnchor.constraint(equalTo: heroStack.topAnchor, constant: -20)
                ])
            } else {
                NSLayoutConstraint.activate([
                    msgPill.centerXAnchor.constraint(equalTo: curtainContainer.centerXAnchor),
                    msgPill.topAnchor.constraint(equalTo: heroStack.bottomAnchor, constant: 26)
                ])
            }
        }

        if isPrimary {
            buildSignInUI(in: root, accentColor: palette.accent)
        }

        contentView = root
    }

    private func buildSignInUI(in root: NSView, accentColor: NSColor) {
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
        accentLine.layer?.backgroundColor = accentColor.withAlphaComponent(0.92).cgColor
        accentLine.translatesAutoresizingMaskIntoConstraints = false

        let placeholder = lockConfig.effectiveAuthMode == .independentPIN
            ? L10n.t("输入 6–16 位解锁 PIN", "Enter 6–16 char PIN")
            : L10n.t("输入系统登录密码", "Enter macOS password")
        passwordField.placeholderAttributedString = NSAttributedString(
            string: placeholder,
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
            string: L10n.t("返回锁屏 (Esc)", "Back to Lock Screen (Esc)"),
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

    private func makeStatusMessagePill(_ text: String, accentColor: NSColor) -> NSView {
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
        dot.layer?.backgroundColor = accentColor.cgColor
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

    private static func clockFont(config: LockScreenConfiguration, isPrimary: Bool) -> NSFont {
        let size: CGFloat
        if isPrimary {
            switch config.clockSize {
            case .small: size = 76
            case .medium: size = 96
            case .large: size = 122
            }
        } else {
            switch config.clockSize {
            case .small: size = 52
            case .medium: size = 64
            case .large: size = 78
            }
        }
        switch config.clockFontStyle {
        case .modern:
            return .monospacedDigitSystemFont(ofSize: size, weight: .semibold)
        case .thin:
            return .monospacedDigitSystemFont(ofSize: size, weight: .ultraLight)
        case .rounded:
            let base = NSFont.systemFont(ofSize: size, weight: .semibold)
            if let roundedDesc = base.fontDescriptor.withDesign(.rounded) {
                let monoDesc = roundedDesc.addingAttributes([
                    .featureSettings: [[
                        NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                        NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector
                    ]]
                ])
                if let font = NSFont(descriptor: monoDesc, size: size) {
                    return font
                }
            }
            return .monospacedDigitSystemFont(ofSize: size, weight: .semibold)
        }
    }

    private static func loadBackgroundImage(for screen: NSScreen, config: LockScreenConfiguration) -> NSImage? {
        switch config.backgroundStyle {
        case .customImage:
            let path = config.customImagePath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !path.isEmpty, FileManager.default.isReadableFile(atPath: path),
               let image = NSImage(contentsOfFile: path) {
                return image
            }
            return loadWallpaper(for: screen)
        case .wallpaper:
            return loadWallpaper(for: screen)
        case .minimalDark, .solidColor:
            return nil
        }
    }

    private static func loadWallpaper(for screen: NSScreen) -> NSImage? {
        guard let url = NSWorkspace.shared.desktopImageURL(for: screen),
              FileManager.default.isReadableFile(atPath: url.path) else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else { return nil }
        return NSImage(contentsOf: url)
    }
}

private struct LockThemePalette {
    let top: NSColor
    let mid: NSColor
    let bottom: NSColor
    let glow: NSColor
    let accent: NSColor
    let solid: NSColor

    static func resolve(config: LockScreenConfiguration) -> LockThemePalette {
        let customPrimary = nsColor(fromHex: config.customPrimaryHex) ?? NSColor(calibratedRed: 0.08, green: 0.13, blue: 0.23, alpha: 1.0)
        let customAccent = nsColor(fromHex: config.customAccentHex) ?? NSColor(calibratedRed: 0.22, green: 0.61, blue: 1.0, alpha: 1.0)

        if config.backgroundStyle == .solidColor {
            return LockThemePalette(
                top: customPrimary,
                mid: customPrimary,
                bottom: customPrimary,
                glow: customAccent,
                accent: customAccent,
                solid: customPrimary
            )
        }

        switch config.colorTheme {
        case .oceanBlue:
            return LockThemePalette(
                top: NSColor(calibratedRed: 0.08, green: 0.13, blue: 0.23, alpha: 1.0),
                mid: NSColor(calibratedRed: 0.05, green: 0.07, blue: 0.14, alpha: 1.0),
                bottom: NSColor(calibratedRed: 0.03, green: 0.04, blue: 0.08, alpha: 1.0),
                glow: NSColor(calibratedRed: 0.16, green: 0.48, blue: 0.88, alpha: 0.26),
                accent: NSColor(calibratedRed: 0.30, green: 0.76, blue: 1.0, alpha: 1.0),
                solid: customPrimary
            )
        case .midnightBlack:
            return LockThemePalette(
                top: NSColor(calibratedRed: 0.08, green: 0.08, blue: 0.09, alpha: 1.0),
                mid: NSColor(calibratedRed: 0.04, green: 0.04, blue: 0.05, alpha: 1.0),
                bottom: NSColor(calibratedRed: 0.01, green: 0.01, blue: 0.02, alpha: 1.0),
                glow: NSColor(calibratedWhite: 0.85, alpha: 0.10),
                accent: NSColor(calibratedWhite: 0.88, alpha: 1.0),
                solid: customPrimary
            )
        case .twilightPurple:
            return LockThemePalette(
                top: NSColor(calibratedRed: 0.16, green: 0.09, blue: 0.24, alpha: 1.0),
                mid: NSColor(calibratedRed: 0.09, green: 0.06, blue: 0.16, alpha: 1.0),
                bottom: NSColor(calibratedRed: 0.04, green: 0.03, blue: 0.09, alpha: 1.0),
                glow: NSColor(calibratedRed: 0.58, green: 0.32, blue: 0.96, alpha: 0.26),
                accent: NSColor(calibratedRed: 0.74, green: 0.54, blue: 1.0, alpha: 1.0),
                solid: customPrimary
            )
        case .forestEmerald:
            return LockThemePalette(
                top: NSColor(calibratedRed: 0.05, green: 0.16, blue: 0.14, alpha: 1.0),
                mid: NSColor(calibratedRed: 0.03, green: 0.10, blue: 0.09, alpha: 1.0),
                bottom: NSColor(calibratedRed: 0.02, green: 0.05, blue: 0.05, alpha: 1.0),
                glow: NSColor(calibratedRed: 0.15, green: 0.74, blue: 0.56, alpha: 0.24),
                accent: NSColor(calibratedRed: 0.28, green: 0.88, blue: 0.68, alpha: 1.0),
                solid: customPrimary
            )
        case .warmAmber:
            return LockThemePalette(
                top: NSColor(calibratedRed: 0.20, green: 0.12, blue: 0.07, alpha: 1.0),
                mid: NSColor(calibratedRed: 0.12, green: 0.07, blue: 0.04, alpha: 1.0),
                bottom: NSColor(calibratedRed: 0.05, green: 0.03, blue: 0.02, alpha: 1.0),
                glow: NSColor(calibratedRed: 0.94, green: 0.56, blue: 0.20, alpha: 0.24),
                accent: NSColor(calibratedRed: 1.0, green: 0.72, blue: 0.34, alpha: 1.0),
                solid: customPrimary
            )
        case .custom:
            let top = customPrimary
            let mid = customPrimary.blended(withFraction: 0.45, of: .black) ?? customPrimary
            let bottom = customPrimary.blended(withFraction: 0.78, of: .black) ?? .black
            return LockThemePalette(
                top: top,
                mid: mid,
                bottom: bottom,
                glow: customAccent.withAlphaComponent(0.28),
                accent: customAccent,
                solid: customPrimary
            )
        }
    }

    static func nsColor(fromHex hex: String) -> NSColor? {
        guard let rgb = LockScreenRGBColor(hex: hex) else { return nil }
        return NSColor(srgbRed: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1.0)
    }
}

private final class LockBackdropView: NSView {
    private let config: LockScreenConfiguration
    private let palette: LockThemePalette
    private let backgroundImage: NSImage?

    init(frame: CGRect, config: LockScreenConfiguration, palette: LockThemePalette, backgroundImage: NSImage?) {
        self.config = config
        self.palette = palette
        self.backgroundImage = backgroundImage
        super.init(frame: frame)
        wantsLayer = true
        if (config.backgroundStyle == .wallpaper || config.backgroundStyle == .customImage), let backgroundImage {
            let imageHost = NSView(frame: bounds)
            imageHost.autoresizingMask = [.width, .height]
            imageHost.wantsLayer = true
            imageHost.layer?.contents = backgroundImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
            imageHost.layer?.contentsGravity = .resizeAspectFill
            addSubview(imageHost)

            let blurAmount = config.clampedBlurIntensity
            if blurAmount > 0.01 {
                let blur = NSVisualEffectView(frame: bounds)
                blur.autoresizingMask = [.width, .height]
                blur.material = .hudWindow
                blur.blendingMode = .withinWindow
                blur.state = .active
                blur.alphaValue = CGFloat(blurAmount)
                addSubview(blur)
            }

            let vignette = LockVignetteView(frame: bounds, dimIntensity: config.clampedDimIntensity)
            vignette.autoresizingMask = [.width, .height]
            addSubview(vignette)
        }
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if (config.backgroundStyle == .wallpaper || config.backgroundStyle == .customImage) && backgroundImage != nil {
            return
        }
        if config.backgroundStyle == .solidColor {
            palette.solid.setFill()
            bounds.fill()
            let dim = config.clampedDimIntensity
            if dim > 0.01 {
                NSColor.black.withAlphaComponent(CGFloat(dim * 0.55)).setFill()
                bounds.fill()
            }
            return
        }

        let bg = NSGradient(colorsAndLocations:
            (palette.top, 0.0),
            (palette.mid, 0.52),
            (palette.bottom, 1.0)
        )
        bg?.draw(in: bounds, angle: -90)

        let glowCenter = CGPoint(x: bounds.midX, y: bounds.height * 0.78)
        let glow = NSGradient(
            starting: palette.glow,
            ending: palette.glow.withAlphaComponent(0.0)
        )
        glow?.draw(fromCenter: glowCenter, radius: 0, toCenter: glowCenter, radius: bounds.width * 0.46, options: [])

        let extraDim = max(0, config.clampedDimIntensity - 0.36)
        if extraDim > 0.01 {
            NSColor.black.withAlphaComponent(CGFloat(extraDim * 0.7)).setFill()
            bounds.fill()
        }
    }
}

private final class LockVignetteView: NSView {
    private let dimIntensity: Double

    init(frame: NSRect, dimIntensity: Double) {
        self.dimIntensity = dimIntensity
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let base = CGFloat(min(max(dimIntensity, 0.0), 0.85))
        guard base > 0.005 else { return }
        let vignette = NSGradient(colorsAndLocations:
            (NSColor.black.withAlphaComponent(min(base * 1.05, 0.90)), 0.0),
            (NSColor.black.withAlphaComponent(base * 0.58), 0.46),
            (NSColor.black.withAlphaComponent(min(base * 1.25, 0.92)), 1.0)
        )
        vignette?.draw(in: bounds, angle: -90)
    }
}

