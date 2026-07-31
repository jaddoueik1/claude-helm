import Foundation
import CoreGraphics

/// Parses `adb`/`emulator` command output, builds `adb shell input` argument lists, and maps a
/// tap/drag point in Helm's mirrored display to device pixel coordinates. Pure — no subprocess
/// execution here; callers run these via `ProcessRunner` and hand the raw output in.
public enum AndroidEmulatorService {

    /// Parses `emulator -list-avds` output (one AVD name per line) into a list of names.
    public static func parseAVDList(_ output: String) -> [String] {
        output.split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Parses `adb shell getprop sys.boot_completed` output ("1" once boot finishes).
    public static func isBootCompleted(_ output: String) -> Bool {
        output.trimmingCharacters(in: .whitespacesAndNewlines) == "1"
    }

    /// Parses `adb shell wm size` output, e.g. "Physical size: 1080x2400".
    public static func parseScreenSize(_ output: String) -> (width: Int, height: Int)? {
        guard let range = output.range(of: "Physical size:") else { return nil }
        let afterColon = output[range.upperBound...]
        // Extract just this line (up to the next newline or end of string)
        let lineEnd = afterColon.range(of: "\n")?.lowerBound ?? afterColon.endIndex
        let dims = String(afterColon[..<lineEnd]).trimmingCharacters(in: .whitespaces)
        let parts = dims.split(separator: "x")
        guard parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]) else { return nil }
        return (w, h)
    }

    /// `adb shell input tap <x> <y>` arguments (device pixel coordinates).
    public static func tapArguments(x: Int, y: Int) -> [String] {
        ["shell", "input", "tap", "\(x)", "\(y)"]
    }

    /// `adb shell input swipe <x1> <y1> <x2> <y2> <durationMs>` arguments.
    public static func swipeArguments(x1: Int, y1: Int, x2: Int, y2: Int, durationMs: Int = 200) -> [String] {
        ["shell", "input", "swipe", "\(x1)", "\(y1)", "\(x2)", "\(y2)", "\(durationMs)"]
    }

    /// `adb shell input text <escaped>` arguments. `adb input text` requires spaces encoded as
    /// `%s`; newlines are flattened to spaces since they can't be typed this way.
    public static func textArguments(_ text: String) -> [String] {
        let escaped = text
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: " ", with: "%s")
        return ["shell", "input", "text", escaped]
    }

    /// Maps a tap/drag point within an aspect-fit, letterboxed image display to device pixel
    /// coordinates, clamped to the device's bounds.
    public static func devicePoint(
        viewPoint: CGPoint, displaySize: CGSize, imageWidth: Int, imageHeight: Int,
        deviceWidth: Int, deviceHeight: Int
    ) -> (x: Int, y: Int) {
        guard imageWidth > 0, imageHeight > 0, displaySize.width > 0, displaySize.height > 0 else {
            return (0, 0)
        }
        let imageAspect = CGFloat(imageWidth) / CGFloat(imageHeight)
        let displayAspect = displaySize.width / displaySize.height
        let scale: CGFloat
        var offsetX: CGFloat = 0
        var offsetY: CGFloat = 0
        if imageAspect > displayAspect {
            scale = displaySize.width / CGFloat(imageWidth)
            offsetY = (displaySize.height - CGFloat(imageHeight) * scale) / 2
        } else {
            scale = displaySize.height / CGFloat(imageHeight)
            offsetX = (displaySize.width - CGFloat(imageWidth) * scale) / 2
        }
        let imageX = (viewPoint.x - offsetX) / scale
        let imageY = (viewPoint.y - offsetY) / scale
        let deviceX = Int((imageX / CGFloat(imageWidth)) * CGFloat(deviceWidth))
        let deviceY = Int((imageY / CGFloat(imageHeight)) * CGFloat(deviceHeight))
        return (max(0, min(deviceWidth, deviceX)), max(0, min(deviceHeight, deviceY)))
    }
}
