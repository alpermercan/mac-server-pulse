#!/usr/bin/env swift
//
// Draws the app icon from scratch so the repository stays free of binary assets.
// Usage: swift Scripts/MakeAppIcon.swift Resources/AppIcon.icns
//

import AppKit
import Foundation

let outputPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources/AppIcon.icns"
let outputURL = URL(fileURLWithPath: outputPath)

/// Draws into an explicit bitmap rather than using `NSImage.lockFocus()`, which needs a window
/// server connection and would fail on a headless CI runner.
func drawIcon(pixels: Int) -> NSBitmapImageRep? {
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil,
                                        pixelsWide: pixels,
                                        pixelsHigh: pixels,
                                        bitsPerSample: 8,
                                        samplesPerPixel: 4,
                                        hasAlpha: true,
                                        isPlanar: false,
                                        colorSpaceName: .calibratedRGB,
                                        bytesPerRow: 0,
                                        bitsPerPixel: 0),
          let graphicsContext = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }

    let previous = NSGraphicsContext.current
    NSGraphicsContext.current = graphicsContext
    defer { NSGraphicsContext.current = previous }

    let size = CGFloat(pixels)
    let context = graphicsContext.cgContext
    context.setShouldAntialias(true)

    // Squircle-ish background inset the way macOS app icons are.
    let inset = size * 0.085
    let rect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
    let radius = rect.width * 0.2237
    let background = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)

    context.saveGState()
    background.addClip()
    let gradient = NSGradient(colors: [
        NSColor(calibratedRed: 0.10, green: 0.13, blue: 0.24, alpha: 1),
        NSColor(calibratedRed: 0.13, green: 0.24, blue: 0.42, alpha: 1),
        NSColor(calibratedRed: 0.16, green: 0.36, blue: 0.55, alpha: 1)
    ])
    gradient?.draw(in: rect, angle: -60)

    // Soft highlight across the top edge.
    NSColor.white.withAlphaComponent(0.16).setFill()
    NSBezierPath(ovalIn: CGRect(x: rect.minX - rect.width * 0.2,
                                y: rect.midY,
                                width: rect.width * 1.4,
                                height: rect.height * 0.9)).fill()
    context.restoreGState()

    // Three server slats.
    let slatWidth = rect.width * 0.60
    let slatHeight = rect.height * 0.13
    let slatX = rect.midX - slatWidth / 2
    for row in 0..<3 {
        let y = rect.minY + rect.height * (0.24 + CGFloat(row) * 0.18)
        let slat = NSBezierPath(roundedRect: CGRect(x: slatX, y: y, width: slatWidth, height: slatHeight),
                                xRadius: slatHeight * 0.3, yRadius: slatHeight * 0.3)
        NSColor.white.withAlphaComponent(0.92).setFill()
        slat.fill()
        let dot = slatHeight * 0.28
        NSColor(calibratedRed: 0.16, green: 0.78, blue: 0.45, alpha: 1).setFill()
        NSBezierPath(ovalIn: CGRect(x: slatX + slatWidth - slatHeight * 0.65, y: y + (slatHeight - dot) / 2,
                                    width: dot, height: dot)).fill()
    }

    // Heartbeat line across the slats.
    let pulse = NSBezierPath()
    let baseline = rect.minY + rect.height * 0.50
    let points: [(CGFloat, CGFloat)] = [
        (0.12, 0), (0.36, 0), (0.43, 0.16), (0.50, -0.22), (0.57, 0.30), (0.63, 0), (0.88, 0)
    ]
    for (index, point) in points.enumerated() {
        let p = CGPoint(x: rect.minX + rect.width * point.0, y: baseline + rect.height * point.1)
        if index == 0 { pulse.move(to: p) } else { pulse.line(to: p) }
    }
    pulse.lineWidth = rect.width * 0.045
    pulse.lineCapStyle = .round
    pulse.lineJoinStyle = .round
    NSColor(calibratedRed: 1.0, green: 0.36, blue: 0.40, alpha: 1).setStroke()
    context.saveGState()
    context.setShadow(offset: .zero, blur: rect.width * 0.03, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    pulse.stroke()
    context.restoreGState()

    graphicsContext.flushGraphics()
    return bitmap
}

let sizes: [(name: String, pixels: Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024)
]

let iconset = FileManager.default.temporaryDirectory
    .appendingPathComponent("ServerPulse-\(UUID().uuidString).iconset")

do {
    try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: iconset) }

    for entry in sizes {
        guard let bitmap = drawIcon(pixels: entry.pixels),
              let png = bitmap.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "MakeAppIcon", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Could not encode \(entry.name)"])
        }
        try png.write(to: iconset.appendingPathComponent("\(entry.name).png"))
    }

    try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    process.arguments = ["-c", "icns", iconset.path, "-o", outputURL.path]
    try process.run()
    process.waitUntilExit()

    guard process.terminationStatus == 0 else {
        throw NSError(domain: "MakeAppIcon", code: Int(process.terminationStatus),
                      userInfo: [NSLocalizedDescriptionKey: "iconutil failed"])
    }

    print("Wrote \(outputURL.path)")
} catch {
    FileHandle.standardError.write("Icon generation failed: \(error.localizedDescription)\n".data(using: .utf8)!)
    exit(1)
}
