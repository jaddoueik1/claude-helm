import XCTest
@testable import HelmCore

final class PlatformDetectionServiceTests: XCTestCase {
    private var tempDir: URL!

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("helm-platform-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        tempDir = nil
        super.tearDown()
    }

    private func write(_ relativePath: String, contents: String = "") {
        let url = tempDir.appendingPathComponent(relativePath)
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? contents.write(to: url, atomically: true, encoding: .utf8)
    }

    private func makeDir(_ relativePath: String) {
        try? FileManager.default.createDirectory(
            at: tempDir.appendingPathComponent(relativePath), withIntermediateDirectories: true)
    }

    func testUnrelatedRepoDetectsNeither() {
        write("README.md", contents: "hello")
        XCTAssertEqual(PlatformDetectionService.detect(at: tempDir.path), [])
    }

    func testPlainGradleAndroidLayout() {
        write("settings.gradle")
        write("build.gradle")
        XCTAssertEqual(PlatformDetectionService.detect(at: tempDir.path), [.android])
    }

    func testAndroidManifestUnderAppSrcMainDetectsAndroid() {
        write("app/src/main/AndroidManifest.xml", contents: "<manifest/>")
        XCTAssertEqual(PlatformDetectionService.detect(at: tempDir.path), [.android])
    }

    func testPlainXcodeIOSLayout() {
        makeDir("App.xcodeproj")
        XCTAssertEqual(PlatformDetectionService.detect(at: tempDir.path), [.ios])
    }

    func testPodfileUnderIosDetectsIOS() {
        write("ios/Podfile", contents: "platform :ios, '15.0'")
        XCTAssertEqual(PlatformDetectionService.detect(at: tempDir.path), [.ios])
    }

    func testReactNativeStyleLayoutDetectsBoth() {
        write("android/settings.gradle")
        write("android/build.gradle")
        makeDir("ios/App.xcworkspace")
        XCTAssertEqual(PlatformDetectionService.detect(at: tempDir.path), [.android, .ios])
    }

    func testSPMBasedIOSAppDetectsIOS() {
        write("Package.swift", contents: """
        // swift-tools-version: 5.9
        import PackageDescription
        let package = Package(
            name: "App",
            platforms: [.iOS(.v16)],
            targets: []
        )
        """)
        XCTAssertEqual(PlatformDetectionService.detect(at: tempDir.path), [.ios])
    }

    /// Regression guard: a macOS-only SPM package (like Helm's own `Package.swift`) must not
    /// false-trigger the iOS heuristic.
    func testMacOSOnlyPackageSwiftDoesNotFalsePositive() {
        write("Package.swift", contents: """
        // swift-tools-version: 6.0
        import PackageDescription
        let package = Package(
            name: "Helm",
            platforms: [.macOS(.v14)],
            targets: []
        )
        """)
        XCTAssertEqual(PlatformDetectionService.detect(at: tempDir.path), [])
    }
}
