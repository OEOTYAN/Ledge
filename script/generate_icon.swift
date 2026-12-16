#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

func drawLedgeIcon(size: CGFloat) -> NSBitmapImageRep {
    let px = Int(size)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: size, height: size)

    NSGraphicsContext.saveGraphicsState()
    let nsCtx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = nsCtx
    nsCtx.imageInterpolation = .high
    let ctx = nsCtx.cgContext
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    let s = size
    // Standard macOS HIG icon canvas: 824/1024 inset so it matches Apple icons optically
    let margin = s * (100.0 / 1024.0)
    let cardRect = CGRect(x: margin, y: margin, width: s - margin * 2, height: s - margin * 2)
    let corner = cardRect.width * 0.225

    // 1. Subtle drop shadow behind squircle
    ctx.saveGState()
    let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: corner, yRadius: corner)
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.32)
    shadow.shadowBlurRadius = s * 0.032
    shadow.shadowOffset = NSSize(width: 0, height: -s * 0.016)
    shadow.set()
    NSColor(calibratedRed: 0.08, green: 0.11, blue: 0.18, alpha: 1.0).setFill()
    cardPath.fill()
    ctx.restoreGState()

    // 2. Clip to squircle and draw rich deep slate-indigo backdrop gradient
    ctx.saveGState()
    cardPath.addClip()

    let bgGradient = NSGradient(colorsAndLocations:
        (NSColor(calibratedRed: 0.16, green: 0.23, blue: 0.37, alpha: 1.0), 0.0),
        (NSColor(calibratedRed: 0.10, green: 0.15, blue: 0.26, alpha: 1.0), 0.55),
        (NSColor(calibratedRed: 0.07, green: 0.10, blue: 0.18, alpha: 1.0), 1.0)
    )!
    bgGradient.draw(in: cardRect, angle: -90)

    // Soft ambient sky-blue glow at bottom center behind the taskbar ledge
    let glowCenter = CGPoint(x: cardRect.midX, y: cardRect.minY + cardRect.height * 0.20)
    let glowGrad = NSGradient(
        starting: NSColor(calibratedRed: 0.25, green: 0.72, blue: 1.0, alpha: 0.30),
        ending: NSColor(calibratedRed: 0.25, green: 0.72, blue: 1.0, alpha: 0.0)
    )!
    glowGrad.draw(fromCenter: glowCenter, radius: 0, toCenter: glowCenter, radius: cardRect.width * 0.55, options: [])

    // 3. Upper split/floating window panes (representing window management + tiling)
    let padX = cardRect.width * 0.115
    let ledgeHeight = cardRect.height * 0.185
    let ledgeBottom = cardRect.minY + cardRect.height * 0.105
    let paneBottom = ledgeBottom + ledgeHeight + cardRect.height * 0.075
    let paneTop = cardRect.maxY - cardRect.height * 0.125
    let paneHeight = paneTop - paneBottom
    let gap = cardRect.width * 0.045
    let totalW = cardRect.width - padX * 2
    let leftW = totalW * 0.35
    let rightW = totalW - leftW - gap

    // Left secondary tiled pane
    let leftRect = CGRect(x: cardRect.minX + padX, y: paneBottom, width: leftW, height: paneHeight)
    let paneRadius = cardRect.width * 0.075
    let leftPath = NSBezierPath(roundedRect: leftRect, xRadius: paneRadius, yRadius: paneRadius)
    let leftGrad = NSGradient(
        starting: NSColor.white.withAlphaComponent(0.18),
        ending: NSColor.white.withAlphaComponent(0.08)
    )!
    leftGrad.draw(in: leftPath, angle: -90)
    NSColor.white.withAlphaComponent(0.22).setStroke()
    leftPath.lineWidth = max(s * 0.004, 1.0)
    leftPath.stroke()

    // Subtle content lines inside left sidebar pane
    for i in 0..<3 {
        let barW = leftRect.width * (i == 0 ? 0.58 : (i == 1 ? 0.44 : 0.50))
        let barH = s * 0.022
        let barY = leftRect.maxY - leftRect.height * (0.24 + CGFloat(i) * 0.16)
        let barRect = CGRect(x: leftRect.minX + leftRect.width * 0.18, y: barY, width: barW, height: barH)
        NSColor.white.withAlphaComponent(i == 0 ? 0.42 : 0.20).setFill()
        NSBezierPath(roundedRect: barRect, xRadius: barH / 2, yRadius: barH / 2).fill()
    }

    // Right primary active window pane
    let rightRect = CGRect(x: leftRect.maxX + gap, y: paneBottom, width: rightW, height: paneHeight)
    let rightPath = NSBezierPath(roundedRect: rightRect, xRadius: paneRadius, yRadius: paneRadius)
    let rightGrad = NSGradient(
        starting: NSColor(calibratedRed: 0.92, green: 0.96, blue: 1.0, alpha: 0.30),
        ending: NSColor(calibratedRed: 0.72, green: 0.85, blue: 1.0, alpha: 0.14)
    )!
    rightGrad.draw(in: rightPath, angle: -90)
    NSColor.white.withAlphaComponent(0.38).setStroke()
    rightPath.lineWidth = max(s * 0.0045, 1.0)
    rightPath.stroke()

    // Top-right window controls pill inside the primary window!
    let ctrlW = rightRect.width * 0.38
    let ctrlH = rightRect.height * 0.155
    let ctrlRect = CGRect(
        x: rightRect.maxX - ctrlW - rightRect.width * 0.075,
        y: rightRect.maxY - ctrlH - rightRect.height * 0.085,
        width: ctrlW,
        height: ctrlH
    )
    let ctrlPath = NSBezierPath(roundedRect: ctrlRect, xRadius: ctrlH / 2, yRadius: ctrlH / 2)
    NSColor.white.withAlphaComponent(0.24).setFill()
    ctrlPath.fill()
    NSColor.white.withAlphaComponent(0.35).setStroke()
    ctrlPath.lineWidth = max(s * 0.003, 0.8)
    ctrlPath.stroke()

    let dotD = ctrlH * 0.34
    let dotSpacing = (ctrlRect.width - dotD * 3) / 4
    for idx in 0..<3 {
        let dx = ctrlRect.minX + dotSpacing + CGFloat(idx) * (dotD + dotSpacing)
        let dy = ctrlRect.midY - dotD / 2
        let dotColor: NSColor = idx == 2
            ? NSColor(calibratedRed: 1.0, green: 0.45, blue: 0.43, alpha: 0.95)
            : NSColor.white.withAlphaComponent(0.92)
        dotColor.setFill()
        NSBezierPath(ovalIn: CGRect(x: dx, y: dy, width: dotD, height: dotD)).fill()
    }

    // 4. Bottom Ledge / Taskbar dock shelf (hero element!)
    let ledgeRect = CGRect(x: cardRect.minX + padX, y: ledgeBottom, width: totalW, height: ledgeHeight)
    let ledgeRadius = ledgeHeight * 0.34
    let ledgePath = NSBezierPath(roundedRect: ledgeRect, xRadius: ledgeRadius, yRadius: ledgeRadius)
    let ledgeGrad = NSGradient(
        starting: NSColor(calibratedRed: 0.32, green: 0.78, blue: 1.0, alpha: 0.96),
        ending: NSColor(calibratedRed: 0.14, green: 0.50, blue: 0.96, alpha: 0.96)
    )!
    ledgeGrad.draw(in: ledgePath, angle: -90)

    // Crisp top specular highlight along the ledge
    NSColor.white.withAlphaComponent(0.50).setStroke()
    ledgePath.lineWidth = max(s * 0.0045, 1.0)
    ledgePath.stroke()

    // Taskbar slots inside the bottom ledge
    let slotCount = 4
    let slotSide = ledgeHeight * 0.54
    let slotGap = ledgeHeight * 0.24
    let slotStartX = ledgeRect.minX + ledgeHeight * 0.26
    let slotY = ledgeRect.midY - slotSide / 2 + ledgeHeight * 0.04
    for i in 0..<slotCount {
        let sx = slotStartX + CGFloat(i) * (slotSide + slotGap)
        let slotRect = CGRect(x: sx, y: slotY, width: slotSide, height: slotSide)
        let slotPath = NSBezierPath(roundedRect: slotRect, xRadius: slotSide * 0.28, yRadius: slotSide * 0.28)
        let fillAlpha: CGFloat = i == 0 ? 0.96 : (i == 1 ? 0.88 : 0.45)
        NSColor.white.withAlphaComponent(fillAlpha).setFill()
        slotPath.fill()

        if i == 1 {
            let pillW = slotSide * 0.80
            let pillH = max(ledgeHeight * 0.11, 2.0)
            let pillRect = CGRect(x: slotRect.midX - pillW / 2, y: ledgeRect.minY + ledgeHeight * 0.09, width: pillW, height: pillH)
            NSColor.white.setFill()
            NSBezierPath(roundedRect: pillRect, xRadius: pillH / 2, yRadius: pillH / 2).fill()
        }
    }

    // Subtle outer glass rim around the whole squircle
    let rimPath = NSBezierPath(roundedRect: cardRect.insetBy(dx: s * 0.003, dy: s * 0.003), xRadius: corner, yRadius: corner)
    NSColor.white.withAlphaComponent(0.16).setStroke()
    rimPath.lineWidth = max(s * 0.006, 1.0)
    rimPath.stroke()

    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let outputDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "script"
let iconsetURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Ledge-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

let entries: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (name, pixels) in entries {
    let rep = drawLedgeIcon(size: CGFloat(pixels))
    guard let png = rep.representation(using: .png, properties: [:]) else { continue }
    try png.write(to: iconsetURL.appendingPathComponent(name))
}

// Also write a preview PNG to /tmp for quick inspection if requested
if CommandLine.arguments.contains("--preview") {
    let preview = drawLedgeIcon(size: 512)
    if let png = preview.representation(using: .png, properties: [:]) {
        try png.write(to: URL(fileURLWithPath: "/tmp/ledge_icon_preview.png"))
    }
}

let icnsPath = URL(fileURLWithPath: outputDir).appendingPathComponent("AppIcon.icns").path
let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", iconsetURL.path, "-o", icnsPath]
try proc.run()
proc.waitUntilExit()
try? FileManager.default.removeItem(at: iconsetURL)
guard proc.terminationStatus == 0 else {
    fputs("iconutil failed with status \(proc.terminationStatus)\n", stderr)
    exit(1)
}
print("Generated \(icnsPath)")
