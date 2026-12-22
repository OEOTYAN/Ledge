import CoreGraphics

public struct TitlebarElement {
    public let role: String
    public let actions: [String]
    public let hasMutableValue: Bool
    public let hasChildren: Bool

    public init(role: String, actions: [String] = [], hasMutableValue: Bool = false, hasChildren: Bool = false) {
        self.role = role
        self.actions = actions
        self.hasMutableValue = hasMutableValue
        self.hasChildren = hasChildren
    }
}

public enum TitlebarHitPolicy {
    private static let passiveActions: Set<String> = [
        "AXShowMenu",
        "AXScrollToVisible"
    ]

    public static func canBeBackground(role: String) -> Bool {
        ["AXWindow", "AXTitleBar", "AXGroup", "AXStaticText", "AXScrollArea", "AXWebArea"].contains(role)
    }

    public static func canBeAncestorContainer(role: String) -> Bool {
        canBeBackground(role: role) || role == "AXTabGroup"
    }

    public static func hasInteractiveAction(_ actions: [String]) -> Bool {
        actions.contains { !passiveActions.contains($0) }
    }

    public static func isDraggable(_ ancestry: [TitlebarElement]) -> Bool {
        guard let hit = ancestry.first, ancestry.last?.role == "AXWindow" else { return false }
        if ancestry.count == 1 { return true }
        guard canBeBackground(role: hit.role),
              !hasInteractiveAction(hit.actions),
              !hit.hasMutableValue else { return false }

        let between = ancestry.dropLast()
        let inTabGroup = between.dropFirst().contains { $0.role == "AXTabGroup" }
        if inTabGroup {
            // In Chromium/Chrome, empty titlebar drag space is an empty AXGroup directly under AXTabGroup,
            // whereas nested AXGroups inside the tab-strip container overlap tabs and must pass through.
            guard hit.role == "AXGroup", !hit.hasChildren,
                  ancestry.count >= 3, ancestry[1].role == "AXTabGroup" else { return false }
        }

        return between.allSatisfy { element in
            canBeAncestorContainer(role: element.role)
                && element.role != "AXWindow"
                && !hasInteractiveAction(element.actions)
                && !element.hasMutableValue
        }
    }
}

public struct TitlebarGesture {
    public enum Motion {
        case pendingClick, beginDrag, continueDrag
    }

    public let mouseDown: CGPoint
    public private(set) var started = false
    public var shouldForwardClick: Bool { !started }

    public init(mouseDown: CGPoint) {
        self.mouseDown = mouseDown
    }

    public mutating func move(to point: CGPoint) -> Motion {
        if started { return .continueDrag }
        guard hypot(point.x - mouseDown.x, point.y - mouseDown.y) >= 4 else { return .pendingClick }
        started = true
        return .beginDrag
    }
}
