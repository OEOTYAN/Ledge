import AppKit

final class FixtureClickSurface: NSView {
    private var clicks = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.separatorColor.cgColor
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Raw Clicks: 0")
    }

    required init?(coder: NSCoder) { nil }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        clicks += 1
        setAccessibilityLabel("Raw Clicks: \(clicks)")
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let title = "Raw Clicks: \(clicks)" as NSString
        title.draw(at: CGPoint(x: 12, y: 7), withAttributes: [.font: NSFont.systemFont(ofSize: 12),
                                                            .foregroundColor: NSColor.labelColor])
    }
}
