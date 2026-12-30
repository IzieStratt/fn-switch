// Draws Resources/AppIcon.icns. Run from the repo: swift tools/icon.swift
import AppKit

func color(_ hex: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: 1)
}

func rounded(_ rect: NSRect, _ radius: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
}

/// Drawn on a 1024 point canvas and scaled to the wanted size.
func draw(pixels: Int) -> Data {
    let image = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
    let scale = NSAffineTransform()
    scale.scale(by: CGFloat(pixels) / 1024)
    scale.concat()

    // Background tile, with the usual macOS margin.
    NSGradient(starting: color(0x2E9E6B), ending: color(0x135C45))!
        .draw(in: rounded(NSRect(x: 100, y: 100, width: 824, height: 824), 186), angle: -90)

    // Key side, then its face.
    color(0xB9C4C0).setFill()
    rounded(NSRect(x: 252, y: 220, width: 520, height: 540), 96).fill()
    NSGradient(starting: color(0xFFFFFF), ending: color(0xE8EEEC))!
        .draw(in: rounded(NSRect(x: 252, y: 278, width: 520, height: 500), 96), angle: -90)

    let text = NSAttributedString(string: "fn", attributes: [
        .font: NSFont.systemFont(ofSize: 270, weight: .semibold),
        .foregroundColor: color(0x17352B),
    ])
    let size = text.size()
    text.draw(at: NSPoint(x: 512 - size.width / 2, y: 540 - size.height / 2))

    NSGraphicsContext.restoreGraphicsState()
    return image.representation(using: .png, properties: [:])!
}

let set = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    try draw(pixels: points).write(to: set.appendingPathComponent("icon_\(points)x\(points).png"))
    try draw(pixels: points * 2).write(to: set.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", set.path, "-o", "Resources/AppIcon.icns"]
try iconutil.run()
iconutil.waitUntilExit()
exit(iconutil.terminationStatus)
