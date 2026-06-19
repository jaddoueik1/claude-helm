import AppKit
import Foundation

/// Renders the Helm app icon (violet gradient + white "helm" mark) as PNG for
/// the PWA, so the phone's Home-Screen icon matches the macOS app. Same artwork
/// as `scripts/make-icon.swift`, but full-bleed (iOS applies its own corner
/// mask). Results are cached per pixel size.
enum RemoteIcon {
    private static var cache: [Int: Data] = [:]
    private static let lock = NSLock()

    static func png(size pixels: Int) -> Data {
        lock.lock(); defer { lock.unlock() }
        if let cached = cache[pixels] { return cached }
        let data = render(pixels: pixels)
        cache[pixels] = data
        return data
    }

    private static func tint(_ image: NSImage, _ color: NSColor) -> NSImage {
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

    private static func render(pixels: Int) -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = NSSize(width: pixels, height: pixels)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let s = CGFloat(pixels)
        let rect = NSRect(x: 0, y: 0, width: s, height: s)

        // Full-bleed violet gradient (iOS masks the corners itself).
        let gradient = NSGradient(
            starting: NSColor(srgbRed: 0.55, green: 0.47, blue: 0.99, alpha: 1),
            ending: NSColor(srgbRed: 0.34, green: 0.28, blue: 0.78, alpha: 1))!
        gradient.draw(in: rect, angle: -90)

        // White "helm" mark, centered (kept within the maskable safe zone).
        let config = NSImage.SymbolConfiguration(pointSize: s * 0.5, weight: .semibold)
        if let symbol = NSImage(systemSymbolName: "helm", accessibilityDescription: nil)?
            .withSymbolConfiguration(config) {
            let white = tint(symbol, .white)
            let size = white.size
            let scale = min((s * 0.56) / size.width, (s * 0.56) / size.height)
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
        return rep.representation(using: .png, properties: [:]) ?? Data()
    }
}
