import XCTest
@testable import LedgeCore

final class LockScreenCoreTests: XCTestCase {
    func testDefaultHotkeyMatchesCmdShiftLAndIgnoresCapsLockNoise() {
        let hotkey = LockScreenHotkey.defaultHotkey
        XCTAssertEqual(hotkey.displayString, "⇧⌘L")
        let rawWithCapsLock = LockScreenHotkey.commandFlag | LockScreenHotkey.shiftFlag | (1 << 16)
        XCTAssertTrue(hotkey.matches(keyCode: 37, rawModifiers: rawWithCapsLock))
        XCTAssertFalse(hotkey.matches(keyCode: 37, rawModifiers: LockScreenHotkey.commandFlag))
        XCTAssertFalse(hotkey.matches(keyCode: 0, rawModifiers: rawWithCapsLock))
    }

    func testStateMachineBlocksAllInputWhileLockedAndPassesThroughDuringAuth() {
        let config = LockScreenConfiguration()
        var sm = LockScreenStateMachine()
        XCTAssertFalse(sm.isCoveringScreen)
        XCTAssertFalse(sm.shouldBlockInput)

        // Unlocked: normal keys pass through, hotkey triggers lock
        XCTAssertEqual(sm.decideKeyDown(keyCode: 0, rawModifiers: 0, configuration: config), .passThrough)
        XCTAssertEqual(
            sm.decideKeyDown(keyCode: 37, rawModifiers: LockScreenHotkey.commandFlag | LockScreenHotkey.shiftFlag, configuration: config),
            .triggerLock
        )

        // Locked: arbitrary keys & Cmd+Tab blocked; Space/Return/hotkey trigger unlock
        XCTAssertTrue(sm.lock())
        XCTAssertTrue(sm.isCoveringScreen)
        XCTAssertTrue(sm.shouldBlockInput)
        XCTAssertEqual(sm.decideKeyDown(keyCode: 48, rawModifiers: LockScreenHotkey.commandFlag, configuration: config), .block)
        XCTAssertEqual(sm.decideKeyDown(keyCode: 12, rawModifiers: LockScreenHotkey.commandFlag, configuration: config), .block)
        XCTAssertEqual(sm.decideKeyDown(keyCode: 49, rawModifiers: 0, configuration: config), .triggerUnlock)
        XCTAssertEqual(sm.decideKeyDown(keyCode: 36, rawModifiers: 0, configuration: config), .triggerUnlock)
        XCTAssertEqual(
            sm.decideKeyDown(keyCode: 37, rawModifiers: LockScreenHotkey.commandFlag | LockScreenHotkey.shiftFlag, configuration: config),
            .triggerUnlock
        )

        // Authenticating: screen stays covered, input passes through so Touch ID / password sheet works
        XCTAssertTrue(sm.beginAuthentication())
        XCTAssertTrue(sm.isCoveringScreen)
        XCTAssertFalse(sm.shouldBlockInput)
        XCTAssertTrue(sm.shouldFilterKeys)
        XCTAssertEqual(sm.decideKeyDown(keyCode: 0, rawModifiers: 0, configuration: config), .passThrough)
        // Paste and IME toggle (Ctrl+Space) pass through for password entry
        XCTAssertEqual(sm.decideKeyDown(keyCode: 9, rawModifiers: LockScreenHotkey.commandFlag, configuration: config), .passThrough)
        XCTAssertEqual(sm.decideKeyDown(keyCode: 49, rawModifiers: LockScreenHotkey.controlFlag, configuration: config), .passThrough)
        // App-switching / Spotlight / Mission Control shortcuts remain blocked during authentication
        XCTAssertEqual(sm.decideKeyDown(keyCode: 48, rawModifiers: LockScreenHotkey.commandFlag, configuration: config), .block)
        XCTAssertEqual(sm.decideKeyDown(keyCode: 49, rawModifiers: LockScreenHotkey.commandFlag, configuration: config), .block)
        XCTAssertEqual(sm.decideKeyDown(keyCode: 12, rawModifiers: LockScreenHotkey.commandFlag, configuration: config), .block)
        XCTAssertEqual(sm.decideKeyDown(keyCode: 126, rawModifiers: LockScreenHotkey.controlFlag, configuration: config), .block)
        XCTAssertEqual(sm.decideKeyDown(keyCode: 160, rawModifiers: 0, configuration: config), .block)
        // Esc cleanly cancels sign-in back to the lock curtain
        XCTAssertEqual(sm.decideKeyDown(keyCode: 53, rawModifiers: 0, configuration: config), .cancelAuthentication)
        // Emergency escapes always pass through
        XCTAssertEqual(
            sm.decideKeyDown(keyCode: 53, rawModifiers: LockScreenHotkey.commandFlag | LockScreenHotkey.optionFlag, configuration: config),
            .passThrough
        )
        XCTAssertEqual(
            sm.decideKeyDown(keyCode: 12, rawModifiers: LockScreenHotkey.controlFlag | LockScreenHotkey.commandFlag, configuration: config),
            .passThrough
        )
        // Pressing the lock hotkey again while authenticating re-triggers unlock instead of deadlocking
        XCTAssertEqual(
            sm.decideKeyDown(keyCode: 37, rawModifiers: LockScreenHotkey.commandFlag | LockScreenHotkey.shiftFlag, configuration: config),
            .triggerUnlock
        )

        // Cancel returns cleanly to locked input-blocking state
        sm.authenticationCancelled()
        XCTAssertTrue(sm.shouldBlockInput)

        // Success unlocks completely
        XCTAssertTrue(sm.beginAuthentication())
        sm.authenticationSucceeded()
        XCTAssertEqual(sm.phase, .unlocked)
        XCTAssertFalse(sm.isCoveringScreen)
    }

    func testLockConfigurationRoundTripsWithTaskbarConfiguration() throws {
        var config = TaskbarConfiguration()
        config.language = .english
        config.lockScreen.customMessage = "Working in background"
        config.lockScreen.showStatusMessage = true
        config.lockScreen.backgroundStyle = .customImage
        config.lockScreen.customImagePath = "/tmp/wallpaper.png"
        config.lockScreen.colorTheme = .twilightPurple
        config.lockScreen.customPrimaryHex = "#1A2B3C"
        config.lockScreen.customAccentHex = "#FF8800"
        config.lockScreen.blurIntensity = 0.65
        config.lockScreen.dimIntensity = 0.45
        config.lockScreen.clockPosition = .bottomLeft
        config.lockScreen.clockSize = .large
        config.lockScreen.clockFontStyle = .thin
        config.lockScreen.showDate = false
        config.lockScreen.showSeconds = true
        config.lockScreen.requireAuthentication = false
        config.constrainVisibleFrameWindows = false
        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(TaskbarConfiguration.self, from: data)
        XCTAssertEqual(decoded.language, .english)
        XCTAssertEqual(decoded.lockScreen.customMessage, "Working in background")
        XCTAssertTrue(decoded.lockScreen.showStatusMessage)
        XCTAssertEqual(decoded.lockScreen.backgroundStyle, .customImage)
        XCTAssertEqual(decoded.lockScreen.customImagePath, "/tmp/wallpaper.png")
        XCTAssertEqual(decoded.lockScreen.colorTheme, .twilightPurple)
        XCTAssertEqual(decoded.lockScreen.customPrimaryHex, "#1A2B3C")
        XCTAssertEqual(decoded.lockScreen.customAccentHex, "#FF8800")
        XCTAssertEqual(decoded.lockScreen.blurIntensity, 0.65, accuracy: 0.001)
        XCTAssertEqual(decoded.lockScreen.dimIntensity, 0.45, accuracy: 0.001)
        XCTAssertEqual(decoded.lockScreen.clockPosition, .bottomLeft)
        XCTAssertEqual(decoded.lockScreen.clockSize, .large)
        XCTAssertEqual(decoded.lockScreen.clockFontStyle, .thin)
        XCTAssertFalse(decoded.lockScreen.showDate)
        XCTAssertTrue(decoded.lockScreen.showSeconds)
        XCTAssertFalse(decoded.lockScreen.requireAuthentication)
        XCTAssertFalse(decoded.constrainVisibleFrameWindows)
    }

    func testHexColorParsingAndClamping() {
        let parsed = LockScreenRGBColor(hex: "#389CFF")
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.hexString, "#389CFF")
        XCTAssertNil(LockScreenRGBColor(hex: "invalid"))
        let clamped = LockScreenConfiguration(blurIntensity: 2.5, dimIntensity: -0.3)
        XCTAssertEqual(clamped.clampedBlurIntensity, 1.0)
        XCTAssertEqual(clamped.clampedDimIntensity, 0.0)
    }

    func testIndependentPINLengthValidationSaltedHashingAndFallback() throws {
        XCTAssertFalse(LockScreenPINHasher.isValidLength(""))
        XCTAssertFalse(LockScreenPINHasher.isValidLength("12345"))
        XCTAssertTrue(LockScreenPINHasher.isValidLength("123456"))
        XCTAssertTrue(LockScreenPINHasher.isValidLength("abc123!@#XYZ9876"))
        XCTAssertFalse(LockScreenPINHasher.isValidLength("12345678901234567"))
        XCTAssertFalse(LockScreenPINHasher.isValidLength("123\n456"))

        let r1 = try XCTUnwrap(LockScreenPINHasher.makeRecord(pin: "246810", iterations: 20_000))
        let r2 = try XCTUnwrap(LockScreenPINHasher.makeRecord(pin: "246810", iterations: 20_000))
        XCTAssertNotEqual(r1.saltHex, r2.saltHex)
        XCTAssertNotEqual(r1.hashHex, r2.hashHex)
        XCTAssertTrue(LockScreenPINHasher.verify(pin: "246810", against: r1))
        XCTAssertTrue(LockScreenPINHasher.verify(pin: "246810", against: r2))
        XCTAssertFalse(LockScreenPINHasher.verify(pin: "246811", against: r1))
        XCTAssertFalse(LockScreenPINHasher.verify(pin: "12345", against: r1))

        // Unconfigured PIN safely falls back to systemPassword so users cannot be locked out
        var config = LockScreenConfiguration(authMode: .independentPIN, pinHash: nil)
        XCTAssertFalse(config.hasConfiguredPIN)
        XCTAssertEqual(config.effectiveAuthMode, .systemPassword)

        config.pinHash = r1
        XCTAssertTrue(config.hasConfiguredPIN)
        XCTAssertEqual(config.effectiveAuthMode, .independentPIN)

        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(TaskbarConfiguration.self, from: JSONEncoder().encode(TaskbarConfiguration(lockScreen: config)))
        XCTAssertEqual(decoded.lockScreen.effectiveAuthMode, .independentPIN)
        XCTAssertEqual(decoded.lockScreen.pinHash, r1)
        _ = data
    }
}
