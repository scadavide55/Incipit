#!/usr/bin/env swift
// Draws the app icon: a serif capital I with a text cursor right after it.
// Writes every size into Incipit/Resources/Assets.xcassets/AppIcon.appiconset.
import AppKit

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let folder = root.appendingPathComponent("Incipit/Resources/Assets.xcassets/AppIcon.appiconset")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func draw(pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let context = NSGraphicsContext.current!.cgContext
    // All coordinates are on a 1024 grid.
    context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)

    // The macOS icon grid: a rounded square with a margin around it.
    NSColor(srgbRed: 0.17, green: 0.361, blue: 0.541, alpha: 1).setFill()
    NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186).fill()

    // Small sizes get heavier strokes so the shapes stay readable.
    let small = pixels <= 32
    let stem: CGFloat = small ? 150 : 108
    let serifWidth: CGFloat = small ? 340 : 300
    let serifHeight: CGFloat = small ? 100 : 62
    let letterHeight: CGFloat = small ? 500 : 470
    let cursorWidth: CGFloat = small ? 88 : 46
    let cursorHeight: CGFloat = small ? 610 : 590
    let gap: CGFloat = small ? 70 : 76

    let total = serifWidth + gap + cursorWidth
    let left = (1024 - total) / 2
    let bottom = (1024 - letterHeight) / 2
    let center = left + serifWidth / 2

    // At 16 pixels every edge sits on a whole pixel (one pixel is 64 units).
    if pixels == 16 {
        NSColor(srgbRed: 0.985, green: 0.978, blue: 0.962, alpha: 1).setFill()
        NSRect(x: 256, y: 256, width: 384, height: 64).fill()
        NSRect(x: 384, y: 256, width: 128, height: 512).fill()
        NSRect(x: 256, y: 704, width: 384, height: 64).fill()
        NSColor(srgbRed: 0.62, green: 0.80, blue: 0.97, alpha: 1).setFill()
        NSRect(x: 704, y: 192, width: 64, height: 640).fill()
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using: .png, properties: [:])!
    }

    NSColor(srgbRed: 0.985, green: 0.978, blue: 0.962, alpha: 1).setFill()
    NSRect(x: center - stem / 2, y: bottom, width: stem, height: letterHeight).fill()
    for (y, up) in [(bottom, true), (bottom + letterHeight - serifHeight, false)] {
        NSRect(x: left, y: y, width: serifWidth, height: serifHeight).fill()
        guard !small else { continue }
        // Curved brackets where the stem meets each serif.
        let edge = up ? y + serifHeight : y
        let direction: CGFloat = up ? 1 : -1
        for side: CGFloat in [-1, 1] {
            let bracket = NSBezierPath()
            let joint = center + side * stem / 2
            bracket.move(to: NSPoint(x: joint, y: edge))
            bracket.line(to: NSPoint(x: joint + side * 44, y: edge))
            bracket.curve(to: NSPoint(x: joint, y: edge + direction * 44),
                          controlPoint1: NSPoint(x: joint + side * 14, y: edge),
                          controlPoint2: NSPoint(x: joint, y: edge + direction * 14))
            bracket.close()
            bracket.fill()
        }
    }

    NSColor(srgbRed: 0.62, green: 0.80, blue: 0.97, alpha: 1).setFill()
    let cursor = NSRect(x: left + serifWidth + gap, y: (1024 - cursorHeight) / 2,
                        width: cursorWidth, height: cursorHeight)
    NSBezierPath(roundedRect: cursor, xRadius: cursorWidth / 2, yRadius: cursorWidth / 2).fill()

    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)@\(scale)x.png"
        try draw(pixels: points * scale).write(to: folder.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: folder.appendingPathComponent("Contents.json"))
print("Icon written to \(folder.path)")
