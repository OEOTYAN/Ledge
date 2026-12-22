import Foundation
import CommonCrypto
import CoreGraphics
import Security

public enum LockScreenAuthMode: String, Codable, CaseIterable, Equatable {
    case systemPassword
    case independentPIN
}

public struct LockScreenPINHash: Codable, Equatable {
    public let saltHex: String
    public let hashHex: String
    public let iterations: UInt32

    public init(saltHex: String, hashHex: String, iterations: UInt32) {
        self.saltHex = saltHex
        self.hashHex = hashHex
        self.iterations = iterations
    }
}

public enum LockScreenPINHasher {
    public static let minLength = 6
    public static let maxLength = 16
    public static let defaultIterations: UInt32 = 120_000
    private static let saltByteCount = 16
    private static let hashByteCount = 32

    public static func isValidLength(_ pin: String) -> Bool {
        let count = pin.count
        guard count >= minLength && count <= maxLength else { return false }
        return !pin.unicodeScalars.contains { CharacterSet.newlines.contains($0) || CharacterSet.controlCharacters.contains($0) }
    }

    public static func makeRecord(pin: String, iterations: UInt32 = defaultIterations) -> LockScreenPINHash? {
        guard isValidLength(pin) else { return nil }
        var salt = [UInt8](repeating: 0, count: saltByteCount)
        guard SecRandomCopyBytes(kSecRandomDefault, salt.count, &salt) == errSecSuccess else { return nil }
        guard let derived = derive(pin: pin, salt: salt, iterations: iterations) else { return nil }
        return LockScreenPINHash(
            saltHex: hexEncode(salt),
            hashHex: hexEncode(derived),
            iterations: iterations
        )
    }

    public static func verify(pin: String, against record: LockScreenPINHash) -> Bool {
        guard isValidLength(pin),
              let salt = hexDecode(record.saltHex),
              let expected = hexDecode(record.hashHex),
              expected.count == hashByteCount,
              record.iterations >= 10_000,
              let actual = derive(pin: pin, salt: salt, iterations: record.iterations),
              actual.count == expected.count else {
            return false
        }
        // Constant-time comparison to avoid timing side channels.
        var diff: UInt8 = 0
        for i in 0..<expected.count {
            diff |= actual[i] ^ expected[i]
        }
        return diff == 0
    }

    private static func derive(pin: String, salt: [UInt8], iterations: UInt32) -> [UInt8]? {
        let passwordData = Array(pin.utf8)
        var derived = [UInt8](repeating: 0, count: hashByteCount)
        let status = derived.withUnsafeMutableBytes { derivedBuf in
            salt.withUnsafeBytes { saltBuf in
                passwordData.withUnsafeBytes { passBuf in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passBuf.baseAddress?.assumingMemoryBound(to: Int8.self),
                        passwordData.count,
                        saltBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        iterations,
                        derivedBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        hashByteCount
                    )
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return derived
    }

    private static func hexEncode(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func hexDecode(_ hex: String) -> [UInt8]? {
        guard hex.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(hex.count / 2)
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            guard let byte = UInt8(hex[idx..<next], radix: 16) else { return nil }
            bytes.append(byte)
            idx = next
        }
        return bytes
    }
}

public enum LockScreenBackgroundStyle: String, Codable, CaseIterable, Equatable {
    case wallpaper
    case customImage
    case minimalDark
    case solidColor
}

public enum LockScreenColorTheme: String, Codable, CaseIterable, Equatable {
    case oceanBlue
    case midnightBlack
    case twilightPurple
    case forestEmerald
    case warmAmber
    case custom
}

public enum LockScreenClockPosition: String, Codable, CaseIterable, Equatable {
    case topCenter
    case center
    case bottomLeft
}

public enum LockScreenClockSize: String, Codable, CaseIterable, Equatable {
    case small
    case medium
    case large
}

public enum LockScreenClockFontStyle: String, Codable, CaseIterable, Equatable {
    case modern
    case thin
    case rounded
}

public struct LockScreenRGBColor: Equatable {
    public let red: Double
    public let green: Double
    public let blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = min(max(red, 0), 1)
        self.green = min(max(green, 0), 1)
        self.blue = min(max(blue, 0), 1)
    }

    public init?(hex: String) {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        guard cleaned.count == 6, let value = UInt32(cleaned, radix: 16) else { return nil }
        self.red = Double((value >> 16) & 0xFF) / 255.0
        self.green = Double((value >> 8) & 0xFF) / 255.0
        self.blue = Double(value & 0xFF) / 255.0
    }

    public var hexString: String {
        String(
            format: "#%02X%02X%02X",
            Int(round(red * 255)),
            Int(round(green * 255)),
            Int(round(blue * 255))
        )
    }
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

    /// macOS system escape hatches that should never be swallowed:
    /// Force Quit (Cmd+Opt+Esc) and macOS System Lock (Ctrl+Cmd+Q).
    public static func isEmergencyEscape(keyCode: UInt16, rawModifiers: UInt64) -> Bool {
        let relevant = rawModifiers & relevantMask
        if keyCode == 53 && relevant == (commandFlag | optionFlag) { return true }
        if keyCode == 12 && relevant == (controlFlag | commandFlag) { return true }
        return false
    }

    /// System/app-switching shortcuts blocked while the in-window sign-in prompt is visible
    /// so desktop apps, Spotlight, and Mission Control cannot be surfaced before unlock.
    /// Note: Ctrl+Space is intentionally allowed so users can switch IME to type passwords.
    public static func isBlockedDuringAuthentication(keyCode: UInt16, rawModifiers: UInt64) -> Bool {
        if isEmergencyEscape(keyCode: keyCode, rawModifiers: rawModifiers) { return false }
        let relevant = rawModifiers & relevantMask
        let hasCmd = (relevant & commandFlag) != 0
        let hasCtrl = (relevant & controlFlag) != 0

        if hasCmd {
            // Cmd+Tab (48), Cmd+Space (49), Cmd+Q (12), Cmd+H (4), Cmd+M (46), Cmd+W (13), Cmd+, (43), Cmd+backtick (50)
            if [48, 49, 12, 4, 46, 13, 43, 50].contains(keyCode) {
                return true
            }
        }
        if hasCtrl && !hasCmd {
            // Mission Control / Spaces arrow keys (Left 123, Right 124, Down 125, Up 126)
            if [123, 124, 125, 126].contains(keyCode) {
                return true
            }
        }
        // Mission Control (F3: 99 / 160), Launchpad (F4: 118 / 131), Show Desktop (F11: 103)
        if [99, 160, 118, 131, 103].contains(keyCode) {
            return true
        }
        return false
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
    public var authMode: LockScreenAuthMode
    public var pinHash: LockScreenPINHash?
    public var preventSleep: Bool
    public var backgroundStyle: LockScreenBackgroundStyle
    public var customImagePath: String
    public var colorTheme: LockScreenColorTheme
    public var customPrimaryHex: String
    public var customAccentHex: String
    public var blurIntensity: Double
    public var dimIntensity: Double
    public var clockPosition: LockScreenClockPosition
    public var clockSize: LockScreenClockSize
    public var clockFontStyle: LockScreenClockFontStyle
    public var showDate: Bool
    public var showSeconds: Bool
    public var showStatusMessage: Bool
    public var customMessage: String

    public var clampedBlurIntensity: Double { min(max(blurIntensity, 0.0), 1.0) }
    public var clampedDimIntensity: Double { min(max(dimIntensity, 0.0), 0.85) }
    public var hasConfiguredPIN: Bool { pinHash != nil }
    public var effectiveAuthMode: LockScreenAuthMode {
        (authMode == .independentPIN && pinHash != nil) ? .independentPIN : .systemPassword
    }

    public init(
        enabled: Bool = true,
        hotkey: LockScreenHotkey = .defaultHotkey,
        requireAuthentication: Bool = true,
        authMode: LockScreenAuthMode = .systemPassword,
        pinHash: LockScreenPINHash? = nil,
        preventSleep: Bool = true,
        backgroundStyle: LockScreenBackgroundStyle = .wallpaper,
        customImagePath: String = "",
        colorTheme: LockScreenColorTheme = .oceanBlue,
        customPrimaryHex: String = "#14223B",
        customAccentHex: String = "#389CFF",
        blurIntensity: Double = 0.42,
        dimIntensity: Double = 0.36,
        clockPosition: LockScreenClockPosition = .topCenter,
        clockSize: LockScreenClockSize = .medium,
        clockFontStyle: LockScreenClockFontStyle = .modern,
        showDate: Bool = true,
        showSeconds: Bool = false,
        showStatusMessage: Bool = false,
        customMessage: String = ""
    ) {
        self.enabled = enabled
        self.hotkey = hotkey
        self.requireAuthentication = requireAuthentication
        self.authMode = authMode
        self.pinHash = pinHash
        self.preventSleep = preventSleep
        self.backgroundStyle = backgroundStyle
        self.customImagePath = customImagePath
        self.colorTheme = colorTheme
        self.customPrimaryHex = customPrimaryHex
        self.customAccentHex = customAccentHex
        self.blurIntensity = blurIntensity
        self.dimIntensity = dimIntensity
        self.clockPosition = clockPosition
        self.clockSize = clockSize
        self.clockFontStyle = clockFontStyle
        self.showDate = showDate
        self.showSeconds = showSeconds
        self.showStatusMessage = showStatusMessage
        self.customMessage = customMessage
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, hotkey, requireAuthentication, authMode, pinHash, preventSleep, backgroundStyle, customMessage
        case customImagePath, colorTheme, customPrimaryHex, customAccentHex
        case blurIntensity, dimIntensity, clockPosition, clockSize, clockFontStyle, showDate, showSeconds, showStatusMessage
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        hotkey = try container.decodeIfPresent(LockScreenHotkey.self, forKey: .hotkey) ?? .defaultHotkey
        requireAuthentication = try container.decodeIfPresent(Bool.self, forKey: .requireAuthentication) ?? true
        authMode = try container.decodeIfPresent(LockScreenAuthMode.self, forKey: .authMode) ?? .systemPassword
        pinHash = try container.decodeIfPresent(LockScreenPINHash.self, forKey: .pinHash)
        preventSleep = try container.decodeIfPresent(Bool.self, forKey: .preventSleep) ?? true
        backgroundStyle = try container.decodeIfPresent(LockScreenBackgroundStyle.self, forKey: .backgroundStyle) ?? .wallpaper
        customImagePath = try container.decodeIfPresent(String.self, forKey: .customImagePath) ?? ""
        colorTheme = try container.decodeIfPresent(LockScreenColorTheme.self, forKey: .colorTheme) ?? .oceanBlue
        customPrimaryHex = try container.decodeIfPresent(String.self, forKey: .customPrimaryHex) ?? "#14223B"
        customAccentHex = try container.decodeIfPresent(String.self, forKey: .customAccentHex) ?? "#389CFF"
        blurIntensity = try container.decodeIfPresent(Double.self, forKey: .blurIntensity) ?? 0.42
        dimIntensity = try container.decodeIfPresent(Double.self, forKey: .dimIntensity) ?? 0.36
        clockPosition = try container.decodeIfPresent(LockScreenClockPosition.self, forKey: .clockPosition) ?? .topCenter
        clockSize = try container.decodeIfPresent(LockScreenClockSize.self, forKey: .clockSize) ?? .medium
        clockFontStyle = try container.decodeIfPresent(LockScreenClockFontStyle.self, forKey: .clockFontStyle) ?? .modern
        showDate = try container.decodeIfPresent(Bool.self, forKey: .showDate) ?? true
        showSeconds = try container.decodeIfPresent(Bool.self, forKey: .showSeconds) ?? false
        showStatusMessage = try container.decodeIfPresent(Bool.self, forKey: .showStatusMessage) ?? false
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
    case cancelAuthentication
}

public struct LockScreenStateMachine: Equatable {
    public private(set) var phase: LockScreenPhase = .unlocked

    public init() {}

    public var isCoveringScreen: Bool { phase != .unlocked }
    public var shouldBlockInput: Bool { phase == .locked }
    public var shouldFilterKeys: Bool { phase != .unlocked }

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
        if LockScreenHotkey.isEmergencyEscape(keyCode: keyCode, rawModifiers: rawModifiers) {
            return .passThrough
        }
        let relevant = rawModifiers & LockScreenHotkey.relevantMask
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
            if relevant == 0 && (keyCode == 36 || keyCode == 49 || keyCode == 76) { // Return, Space, Enter
                return .triggerUnlock
            }
            return .block
        case .authenticating:
            if configuration.hotkey.matches(keyCode: keyCode, rawModifiers: rawModifiers) {
                return .triggerUnlock
            }
            if relevant == 0 && keyCode == 53 { // Esc returns to lock curtain
                return .cancelAuthentication
            }
            if LockScreenHotkey.isBlockedDuringAuthentication(keyCode: keyCode, rawModifiers: rawModifiers) {
                return .block
            }
            return .passThrough
        }
    }
}
