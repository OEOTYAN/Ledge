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
        config.lockScreen.customMessage = "Working in background"
        config.lockScreen.backgroundStyle = .minimalDark
        config.lockScreen.requireAuthentication = false
        config.constrainVisibleFrameWindows = false
        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(TaskbarConfiguration.self, from: data)
        XCTAssertEqual(decoded.lockScreen.customMessage, "Working in background")
        XCTAssertEqual(decoded.lockScreen.backgroundStyle, .minimalDark)
        XCTAssertFalse(decoded.lockScreen.requireAuthentication)
        XCTAssertFalse(decoded.constrainVisibleFrameWindows)
    }
}
