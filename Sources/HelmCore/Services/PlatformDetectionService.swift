import Foundation

/// Detects whether a project directory looks like an Android app, an iOS app, both, or
/// neither — from filesystem markers only (no subprocess). Best-effort: a repo with an
/// unconventional layout may not be recognized.
public enum PlatformDetectionService {

    public static func detect(at path: String) -> Set<ProjectPlatform> {
        var platforms: Set<ProjectPlatform> = []
        if isAndroid(at: path) { platforms.insert(.android) }
        if isIOS(at: path) { platforms.insert(.ios) }
        return platforms
    }

    // MARK: - Android

    private static func isAndroid(at root: String) -> Bool {
        if hasGradleProject(at: root) { return true }
        if hasGradleProject(at: root + "/android") { return true }
        if fileExists(root + "/app/src/main/AndroidManifest.xml") { return true }
        if fileExists(root + "/android/app/src/main/AndroidManifest.xml") { return true }
        return false
    }

    private static func hasGradleProject(at dir: String) -> Bool {
        let hasSettings = fileExists(dir + "/settings.gradle") || fileExists(dir + "/settings.gradle.kts")
        let hasBuild = fileExists(dir + "/build.gradle") || fileExists(dir + "/build.gradle.kts")
        return hasSettings && hasBuild
    }

    // MARK: - iOS

    private static func isIOS(at root: String) -> Bool {
        if hasXcodeProject(at: root) { return true }
        if hasXcodeProject(at: root + "/ios") { return true }
        if fileExists(root + "/Podfile") { return true }
        if fileExists(root + "/ios/Podfile") { return true }
        if declaresIOSPlatform(packageSwiftAt: root + "/Package.swift") { return true }
        return false
    }

    private static func hasXcodeProject(at dir: String) -> Bool {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return false }
        return entries.contains { $0.hasSuffix(".xcodeproj") || $0.hasSuffix(".xcworkspace") }
    }

    private static func declaresIOSPlatform(packageSwiftAt path: String) -> Bool {
        guard let contents = try? String(contentsOfFile: path, encoding: .utf8) else { return false }
        return contents.contains(".iOS(")
    }

    // MARK: - Shared

    private static func fileExists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }
}
