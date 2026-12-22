import AppKit
import QuartzCore

enum RoundedPanelSurface {
    private static var maskCache: [Int: NSImage] = [:]

    /// Stretchable 9-slice alpha mask so macOS WindowServer composites behind-window blur
    /// and window drop shadow strictly inside the rounded contour with zero square corner bleed.
    static func maskImage(cornerRadius: CGFloat) -> NSImage {
        let key = Int(round(cornerRadius * 10))
        if let cached = maskCache[key] { return cached }
        let r = max(cornerRadius, 1)
        let edge = ceil(r * 2 + 2)
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
        image.resizingMode = .stretch
        maskCache[key] = image
        return image
    }

    static func configure(
        _ effectView: NSVisualEffectView,
        cornerRadius: CGFloat,
        material: NSVisualEffectView.Material = .popover
    ) {
        effectView.material = material
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.maskImage = maskImage(cornerRadius: cornerRadius)
        // Avoid double-masking CALayer over NSVisualEffectView's WindowServer maskImage.
        effectView.layer?.cornerRadius = 0
        effectView.layer?.borderWidth = 0
        effectView.layer?.masksToBounds = false
    }
}

final class RoundedRimOverlayView: NSView {
    private let cornerRadius: CGFloat

    init(frame: NSRect = .zero, cornerRadius: CGFloat) {
        self.cornerRadius = cornerRadius
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) { nil }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 2, bounds.height > 2 else { return }
        let inset = bounds.insetBy(dx: 0.5, dy: 0.5)
        let r = max(cornerRadius - 0.5, 0)
        let path = NSBezierPath(roundedRect: inset, xRadius: r, yRadius: r)
        path.lineWidth = 1
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let stroke = isDark
            ? NSColor.white.withAlphaComponent(0.14)
            : NSColor.black.withAlphaComponent(0.10)
        stroke.setStroke()
        path.stroke()
    }
}

