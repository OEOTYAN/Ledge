import Foundation
import CoreGraphics

public enum LockScreenBackgroundStyle: String, Codable, CaseIterable, Equatable {
    case wallpaper
    case minimalDark
}

public struct LockScreenHotkey: Codable, Equatable {
    public static let commandFlag: UInt64 = 1 << 20
    public static let shiftFlag: UInt64 = 1 << 17
    public static let optionFlag: UInt64 = 1 << 19
    public static let controlFlag: UInt64 = 1 << 18
    public static let relevantMask: UInt64 = commandFlag | shiftFlag | optionFlag | controlFlag

    /// Default hotkey: Cmd + Shift + L (macOS virtual keyCode 37 = L)
    public static let defaultHotkey = LockScreenHotkey(
        keyCode: 37,
        modifiers: commandFlag | shiftFlag
    )

    public var keyCode: UInt16
    public var modifiers: UInt64

    public init(keyCode: UInt16, modifiers: UInt64) {
        self.keyCode = keyCode
        self.modifiers = modifiers & Self.relevantMask
    }

    public func matches(keyCode: UInt16, rawModifiers: UInt64) -> Bool {
        self.keyCode == keyCode && (rawModifiers & Self.relevantMask) == (self.modifiers & Self.relevantMask)
    }

    public var displayString: String {
        var parts = ""
        if (modifiers & Self.controlFlag) != 0 { parts += "⌃" }
        if (modifiers & Self.optionFlag) != 0 { parts += "⌥" }
        if (modifiers & Self.shiftFlag) != 0 { parts += "⇧" }
        if (modifiers & Self.commandFlag) != 0 { parts += "⌘" }
        return parts + Self.keyLabel(for: keyCode)
    }

    public static func keyLabel(for keyCode: UInt16) -> String {
        switch keyCode {
        case 0: return "A"
        case 1: return "S"
        case 2: return "D"
        case 3: return "F"
        case 4: return "H"
        case 5: return "G"
        case 6: return "Z"
        case 7: return "X"
        case 8: return "C"
        case 9: return "V"
        case 11: return "B"
        case 12: return "Q"
        case 13: return "W"
        case 14: return "E"
        case 15: return "R"
        case 16: return "Y"
        case 17: return "T"
        case 18: return "1"
        case 19: return "2"
        case 20: return "3"
        case 21: return "4"
        case 22: return "6"
        case 23: return "5"
        case 25: return "9"
        case 26: return "7"
        case 28: return "8"
        case 29: return "0"
        case 31: return "O"
        case 32: return "U"
        case 34: return "I"
        case 35: return "P"
        case 37: return "L"
        case 38: return "J"
        case 40: return "K"
        case 45: return "N"
        case 46: return "M"
        case 49: return "Space"
        default: return "Key(\(keyCode))"
        }
    }
}

public struct LockScreenConfiguration: Codable, Equatable {
    public var enabled: Bool
    public var hotkey: LockScreenHotkey
    public var requireAuthentication: Bool
    public var preventSleep: Bool
    public var backgroundStyle: LockScreenBackgroundStyle
    public var customMessage: String

    public init(
        enabled: Bool = true,
        hotkey: LockScreenHotkey = .defaultHotkey,
        requireAuthentication: Bool = true,
        preventSleep: Bool = true,
        backgroundStyle: LockScreenBackgroundStyle = .wallpaper,
        customMessage: String = ""
    ) {
        self.enabled = enabled
        self.hotkey = hotkey
        self.requireAuthentication = requireAuthentication
        self.preventSleep = preventSleep
        self.backgroundStyle = backgroundStyle
        self.customMessage = customMessage
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, hotkey, requireAuthentication, preventSleep, backgroundStyle, customMessage
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        hotkey = try container.decodeIfPresent(LockScreenHotkey.self, forKey: .hotkey) ?? .defaultHotkey
        requireAuthentication = try container.decodeIfPresent(Bool.self, forKey: .requireAuthentication) ?? true
        preventSleep = try container.decodeIfPresent(Bool.self, forKey: .preventSleep) ?? true
        backgroundStyle = try container.decodeIfPresent(LockScreenBackgroundStyle.self, forKey: .backgroundStyle) ?? .wallpaper
        customMessage = try container.decodeIfPresent(String.self, forKey: .customMessage) ?? ""
    }
}

public enum LockScreenPhase: Equatable {
    case unlocked
    case locked
    case authenticating
}

public enum LockKeyDecision: Equatable {
    case passThrough
    case block
    case triggerLock
    case triggerUnlock
}

public struct LockScreenStateMachine: Equatable {
    public private(set) var phase: LockScreenPhase = .unlocked

    public init() {}

    public var isCoveringScreen: Bool { phase != .unlocked }
    public var shouldBlockInput: Bool { phase == .locked }

    public mutating func lock() -> Bool {
        guard phase == .unlocked else { return false }
        phase = .locked
        return true
    }

    public mutating func beginAuthentication() -> Bool {
        guard phase == .locked else { return false }
        phase = .authenticating
        return true
    }

    public mutating func authenticationSucceeded() {
        phase = .unlocked
    }

    public mutating func authenticationCancelled() {
        if phase == .authenticating {
            phase = .locked
        }
    }

    public mutating func forceUnlock() {
        phase = .unlocked
    }

    public func decideKeyDown(
        keyCode: UInt16,
        rawModifiers: UInt64,
        configuration: LockScreenConfiguration
    ) -> LockKeyDecision {
        switch phase {
        case .unlocked:
            guard configuration.enabled,
                  configuration.hotkey.matches(keyCode: keyCode, rawModifiers: rawModifiers) else {
                return .passThrough
            }
            return .triggerLock
        case .locked:
            if configuration.hotkey.matches(keyCode: keyCode, rawModifiers: rawModifiers) {
                return .triggerUnlock
            }
            let hasMods = (rawModifiers & LockScreenHotkey.relevantMask) != 0
            if !hasMods && (keyCode == 36 || keyCode == 49 || keyCode == 76) { // Return, Space, Enter
                return .triggerUnlock
            }
            return .block
        case .authenticating:
            if configuration.hotkey.matches(keyCode: keyCode, rawModifiers: rawModifiers) {
                return .triggerUnlock
            }
            return .passThrough
        }
    }
}
