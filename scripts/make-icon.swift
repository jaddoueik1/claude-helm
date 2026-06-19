#!/usr/bin/env swift
// Generates Helm.icns — a violet gradient squircle with a white ship's-wheel
// ("helm") mark. Usage: swift scripts/make-icon.swift <output.icns>
import AppKit
import Foundation

let outPath = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : FileManager.default.currentDirectoryPath + "/Helm.icns"

func tint(_ image: NSImage, _ color: NSColor) -> NSImage {
    let out = NSImage(size: image.size)
    out.lockFocus()
    let rect = NSRect(origin: .zero, size: image.size)
    image.draw(in: rect, from: rect, operation: .sourceOver, fraction: 1)
    color.set()
    rect.fill(using: .sourceAtop)
    out.unlockFocus()
    out.isTemplate = false
    return out
}

func renderPNG(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: pixels, height: pixels)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(pixels)

    // Violet gradient squircle with a small margin.
    let margin = s * 0.06
    let rect = NSRect(x: margin, y: margin, width: s - 2 * margin, height: s - 2 * margin)
    let radius = rect.width * 0.2237
    let squircle = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    NSGraphicsContext.current?.saveGraphicsState()
    squircle.addClip()
    let gradient = NSGradient(
        starting: NSColor(srgbRed: 0.55, green: 0.47, blue: 0.99, alpha: 1),
        ending: NSColor(srgbRed: 0.34, green: 0.28, blue: 0.78, alpha: 1))!
    gradient.draw(in: rect, angle: -90)
    NSGraphicsContext.current?.restoreGraphicsState()

    // White "helm" mark, centered.
    let config = NSImage.SymbolConfiguration(pointSize: s * 0.5, weight: .semibold)
    if let symbol = NSImage(systemSymbolName: "helm", accessibilityDescription: nil)?
        .withSymbolConfiguration(config) {
        let white = tint(symbol, .white)
        let size = white.size
        let scale = min((rect.width * 0.62) / size.width, (rect.height * 0.62) / size.height)
        let drawn = NSSize(width: size.width * scale, height: size.height * scale)
        let origin = NSPoint(x: (s - drawn.width) / 2, y: (s - drawn.height) / 2)
        white.draw(in: NSRect(origin: origin, size: drawn))
    } else {
        let str = "H" as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .foregroundColor: NSColor.white,
            .font: NSFont.systemFont(ofSize: s * 0.52, weight: .heavy)]
        let sz = str.size(withAttributes: attrs)
        str.draw(at: NSPoint(x: (s - sz.width) / 2, y: (s - sz.height) / 2), withAttributes: attrs)
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

// Build the .iconset, then convert with iconutil.
let tmp = NSTemporaryDirectory() + "Helm-\(UUID().uuidString).iconset"
try! FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
let entries: [(String, Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
]
for (name, px) in entries {
    try! renderPNG(pixels: px).write(to: URL(fileURLWithPath: tmp + "/" + name))
}

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", tmp, "-o", outPath]
try! proc.run()
proc.waitUntilExit()
try? FileManager.default.removeItem(atPath: tmp)
print(proc.terminationStatus == 0 ? "✓ wrote \(outPath)" : "✗ iconutil failed")
exit(proc.terminationStatus)
