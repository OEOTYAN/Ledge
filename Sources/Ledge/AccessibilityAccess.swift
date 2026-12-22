import AppKit
import ApplicationServices
import LedgeCore

enum AXAccess {
    static let enhancedUI = "AXEnhancedUserInterface"
    static let fullScreen = "AXFullScreen"
    private static let selfPID = ProcessInfo.processInfo.processIdentifier
    private typealias WindowIDFunction = @convention(c) (CFTypeRef, UnsafeMutablePointer<UInt32>) -> Int32
    private static let getWindowID: WindowIDFunction? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(symbol, to: WindowIDFunction.self)
    }()

    static func windowID(_ element: AXUIElement) -> CGWindowID? {
        var id: UInt32 = 0
        guard getWindowID?(element, &id) == AXError.success.rawValue, id != 0 else { return nil }
        return id
    }

    /// Checks via WindowServer CGWindow metadata whether windowID belongs to this process.
    /// Never invokes AX APIs, so it is always safe to call from background queues.
    static func isOwnProcessWindow(windowID: CGWindowID) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
              let info = list.first,
              let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value else {
            return false
        }
        return pid == selfPID
    }

    /// Checks whether the frontmost visible CGWindow at point belongs to this process.
    /// Prevents calling AXUIElementCopyElementAtPosition on our own NSApplication from a
    /// background thread (which synchronously triggers MainActor AppKit/SwiftUI hit-testing on macOS 26).
    static func isOwnProcessWindow(at point: CGPoint) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        for info in list {
            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.contains(point) else { continue }
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            guard alpha > 0.01 else { continue }
            guard let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value else { continue }
            return pid == selfPID
        }
        return false
    }

    static func hitWindow(at point: CGPoint) -> (pid: pid_t, window: CGWindowID?)? {
        guard !isOwnProcessWindow(at: point) else { return nil }
        var element: AXUIElement?
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.08)
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &element) == .success,
              let element else { return nil }
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        let window: AXUIElement
        if let direct = AXAccess.element(value(element, kAXWindowAttribute)) {
            window = direct
        } else {
            var current = element
            for _ in 0..<12 {
                if (value(current, kAXRoleAttribute) as? String) == kAXWindowRole { break }
                guard let parent = AXAccess.element(value(current, kAXParentAttribute)) else { break }
                current = parent
            }
            window = current
        }
        return (pid, windowID(window))
    }

    static func isDraggableTitlebar(at point: CGPoint, pid: pid_t, expectedWindowID: CGWindowID?) -> Bool {
        guard pid != selfPID, !isOwnProcessWindow(at: point) else { return false }
        var hit: AXUIElement?
        let system = AXUIElementCreateSystemWide()
        let deadline = CFAbsoluteTimeGetCurrent() + 0.080
        AXUIElementSetMessagingTimeout(system, 0.030)
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success,
              let hit else { return false }
        var hitPID: pid_t = 0
        AXUIElementGetPid(hit, &hitPID)
        guard hitPID == pid else { return false }
        var ancestry: [TitlebarElement] = []
        var element = hit
        for depth in 0..<28 {
            let remaining = deadline - CFAbsoluteTimeGetCurrent()
            guard remaining > 0 else { return false }
            AXUIElementSetMessagingTimeout(element, Float(min(remaining, 0.020)))
            let queryAttributes = depth == 0
                ? [kAXRoleAttribute, kAXParentAttribute, kAXValueAttribute, kAXSelectedAttribute, kAXChildrenAttribute]
                : [kAXRoleAttribute, kAXParentAttribute, kAXValueAttribute, kAXSelectedAttribute]
            guard let attributes = values(element, queryAttributes),
                  let role = attributes[0] as? String else { return false }
            let roleAllowed = depth == 0
                ? TitlebarHitPolicy.canBeBackground(role: role)
                : TitlebarHitPolicy.canBeAncestorContainer(role: role)
            guard roleAllowed else { return false }
            if role == kAXWindowRole {
                if let expectedWindowID, let actual = windowID(element), actual != expectedWindowID { return false }
                ancestry.append(TitlebarElement(role: role))
                return TitlebarHitPolicy.isDraggable(ancestry)
            }
            var rawActions: CFArray?
            guard AXUIElementCopyActionNames(element, &rawActions) == .success else { return false }
            let actions = rawActions as? [String] ?? []
            let hasNonEmptyValue: Bool = {
                guard let rawValue = attributes[2] else { return false }
                if let text = rawValue as? String { return !text.isEmpty }
                return true
            }()
            let isEditable = boolean(value(element, "AXEditable")) == true
            let mutableValue = role != kAXStaticTextRole
                && (isEditable || (hasNonEmptyValue && settable(element, kAXValueAttribute)))
            let mutableSelection = attributes[3] != nil && settable(element, kAXSelectedAttribute)
            guard !TitlebarHitPolicy.hasInteractiveAction(actions), !mutableValue, !mutableSelection else { return false }
            let hasChildren = depth == 0 && ((attributes[4] as? [AXUIElement])?.isEmpty == false)
            ancestry.append(TitlebarElement(role: role, actions: actions,
                                            hasMutableValue: mutableValue || mutableSelection,
                                            hasChildren: hasChildren))
            guard let parent = AXAccess.element(attributes[1]) else { return false }
            element = parent
        }
        return false
    }

    static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &raw) == .success else { return nil }
        return raw
    }

    static func values(_ element: AXUIElement, _ names: [String]) -> [CFTypeRef?]? {
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &raw) == .success,
              let items = raw as? [CFTypeRef], items.count == names.count else { return nil }
        return items.map { item in
            if CFGetTypeID(item) == CFNullGetTypeID() { return nil }
            if CFGetTypeID(item) == AXValueGetTypeID(), AXValueGetType(item as! AXValue) == .axError { return nil }
            return item
        }
    }

    static func element(_ raw: CFTypeRef?) -> AXUIElement? {
        guard let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }

    static func point(_ raw: CFTypeRef?) -> CGPoint? {
        guard let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var result = CGPoint.zero
        return AXValueGetValue(raw as! AXValue, .cgPoint, &result) ? result : nil
    }

    static func size(_ raw: CFTypeRef?) -> CGSize? {
        guard let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var result = CGSize.zero
        return AXValueGetValue(raw as! AXValue, .cgSize, &result) ? result : nil
    }

    static func boolean(_ raw: CFTypeRef?) -> Bool? {
        guard let raw, CFGetTypeID(raw) == CFBooleanGetTypeID() else { return nil }
        return CFBooleanGetValue((raw as! CFBoolean))
    }

    static func frame(_ element: AXUIElement) -> CGRect? {
        guard let values = values(element, [kAXPositionAttribute, kAXSizeAttribute]),
              let origin = point(values[0]), let size = size(values[1]),
              origin.x.isFinite, origin.y.isFinite, size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: origin, size: size)
    }

    static func settable(_ element: AXUIElement, _ name: String) -> Bool {
        var result = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, name as CFString, &result) == .success && result.boolValue
    }

    @discardableResult static func set(_ element: AXUIElement, _ name: String, _ boolean: Bool) -> AXError {
        AXUIElementSetAttributeValue(element, name as CFString, boolean ? kCFBooleanTrue : kCFBooleanFalse)
    }

    @discardableResult static func position(_ element: AXUIElement, _ point: CGPoint) -> AXError {
        var point = point
        guard let value = AXValueCreate(.cgPoint, &point) else { return .illegalArgument }
        return AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value)
    }

    @discardableResult static func size(_ element: AXUIElement, _ size: CGSize) -> AXError {
        var size = size
        guard let value = AXValueCreate(.cgSize, &size) else { return .illegalArgument }
        return AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value)
    }

    static func press(_ button: AXUIElement?) -> AXError {
        guard let button else { return .attributeUnsupported }
        return AXUIElementPerformAction(button, kAXPressAction as CFString)
    }
}
