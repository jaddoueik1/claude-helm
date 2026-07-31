# Embedded Android emulator viewer (Phase 2) — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A new "Emulator" tab (Android-only, gated on Phase 1's platform detection) that boots an AVD from Helm, mirrors its screen via `adb` screenshot polling, and forwards taps/swipes/typed text into it.

**Architecture:** Pure output-parsing/argument-building/geometry functions live in `HelmCore` (`AndroidEmulatorService`, testable). A new `EmulatorController` (app target, `@Observable`, one per project, owned by `AppState` like `BrowserModel`) owns the live `emulator` process, a boot-completion poll loop, a screenshot-mirroring poll loop, and input-forwarding methods — all built on `ProcessRunner`, including a new `runAsyncBinary` for binary (PNG) subprocess output. `EmulatorPane` (new SwiftUI view, structured like `BrowserPane`) renders the AVD picker / boot progress / live mirror, and is added as a new `ProjectDetailView` tab visible only when `project.detectedPlatforms` contains `.android`.

**Tech Stack:** Swift 6 package (Swift 5 language mode), XCTest, `HelmCore` library + `Helm` app targets, `adb`/`emulator` (Android SDK platform-tools).

**Spec:** `docs/superpowers/specs/2026-07-31-android-emulator-viewer-design.md`

---

## Background the implementer needs

- Phase 1 (already shipped) added `Project.detectedPlatforms: Set<ProjectPlatform>?` and `ProjectPlatform.android`/`.ios` with `.symbolName` (`"candybarphone"` for Android). This plan reuses both.
- `ProcessRunner` (`Sources/HelmCore/Services/ProcessRunner.swift`) is a static-namespace `enum` used everywhere subprocess output is needed. `run`/`runStreaming`/`runAsync` all decode stdout as a UTF-8 `String` — **not suitable for binary PNG bytes** from `adb exec-out screencap -p`, which is why Task 2 adds a new `runAsyncBinary` returning raw `Data`, rather than touching the existing (already-tested) string-based functions.
- The `graphifyPath`/`ngrokPath` resolution pattern in `AppState.swift` (candidate paths, then a login-shell probe, resolved once in `bootstrap()`) is the precedent Task 3 follows for Android SDK discovery. The `claudePath` override pattern in `SettingsView.swift` (`TextField` + `NSOpenPanel` + "Apply" button, session-only — **not persisted to disk across launches**, same as `claudePath` today) is what Task 4 follows.
- `BrowserModel`/`AppState.browsers: [UUID: BrowserModel]`/`AppState.browser(for:)` (`Sources/Helm/BrowserModel.swift`, `AppState.swift:60,502-508`) is the exact shape `EmulatorController`/`AppState.emulators`/`AppState.emulator(for:)` follow — a live object per project, created lazily, outside the SwiftUI view lifecycle, so it survives tab switches. `BrowserPane.swift` shows the corresponding view-side pattern (`@State private var model: BrowserModel?`, created in `.onAppear`).
- `ProjectDetailView`'s `content` computed property (`Sources/Helm/Views/ProjectDetailView.swift:117-150`) is a plain `switch app.detailTab { ... }` for most tabs (including `.browser: BrowserPane(project: project)`) — no special "kept mounted" trick needed there, because the tab's state lives in `AppState`, not in the view. Only `.editor` needs the special always-mounted-but-hidden treatment (Monaco is too expensive to reload). `.emulator` follows the plain `.browser`-style case — no special treatment needed, since `EmulatorController`'s state (including `currentFrame`) also lives in `AppState`, independent of whether `EmulatorPane` is currently in the view tree.
- `AppState.DetailTab` (`AppState.swift:27-47`) is a `String, CaseIterable, Identifiable` enum; `ProjectDetailView.tabBar` currently does `ForEach(AppState.DetailTab.allCases)`.

Baseline: `swift build` clean, `swift test` = **302 tests, 0 failures** (confirmed 2026-07-31, after Phase 1 merged to `main`).

## File map

- `Sources/HelmCore/Services/AndroidEmulatorService.swift` — **new**; pure output parsing, adb-argument builders, tap/drag coordinate mapping.
- `Sources/HelmCore/Services/ProcessRunner.swift` — add `runAsyncBinary`.
- `Sources/Helm/AppState.swift` — Android SDK path resolution, `emulators: [UUID: EmulatorController]`, `emulator(for:)`, new `.emulator` `DetailTab` case.
- `Sources/Helm/Views/SettingsView.swift` — Android SDK path override field.
- `Sources/Helm/EmulatorController.swift` — **new**; boot lifecycle, screen mirroring, input forwarding.
- `Sources/Helm/Views/ProjectDetailView.swift` — tab-bar filtering by `project.detectedPlatforms`, `.emulator` case in `content`.
- `Sources/Helm/Views/EmulatorPane.swift` — **new**; the SwiftUI view.
- `Tests/HelmCoreTests/AndroidEmulatorServiceTests.swift` — **new**.
- `Tests/HelmCoreTests/ProcessRunnerTests.swift` — **new**.

---

## Task 1: `AndroidEmulatorService` (parsing, argument-building, coordinate mapping)

**Files:**
- Create: `Sources/HelmCore/Services/AndroidEmulatorService.swift`
- Test: `Tests/HelmCoreTests/AndroidEmulatorServiceTests.swift`

- [ ] **Step 1: Write the failing tests**

```swift
import XCTest
@testable import HelmCore

final class AndroidEmulatorServiceTests: XCTestCase {
    func testParseAVDListSplitsLines() {
        XCTAssertEqual(
            AndroidEmulatorService.parseAVDList("Pixel_7_API_34\nPixel_Tablet_API_33\n"),
            ["Pixel_7_API_34", "Pixel_Tablet_API_33"])
    }

    func testParseAVDListEmptyOutput() {
        XCTAssertEqual(AndroidEmulatorService.parseAVDList(""), [])
    }

    func testIsBootCompletedTrue() {
        XCTAssertTrue(AndroidEmulatorService.isBootCompleted("1\n"))
    }

    func testIsBootCompletedFalse() {
        XCTAssertFalse(AndroidEmulatorService.isBootCompleted(""))
        XCTAssertFalse(AndroidEmulatorService.isBootCompleted("0\n"))
    }

    func testParseScreenSize() {
        let size = AndroidEmulatorService.parseScreenSize("Physical size: 1080x2400\n")
        XCTAssertEqual(size?.width, 1080)
        XCTAssertEqual(size?.height, 2400)
    }

    func testParseScreenSizeMalformedReturnsNil() {
        XCTAssertNil(AndroidEmulatorService.parseScreenSize("garbage"))
    }

    func testTapArguments() {
        XCTAssertEqual(
            AndroidEmulatorService.tapArguments(x: 100, y: 200),
            ["shell", "input", "tap", "100", "200"])
    }

    func testSwipeArguments() {
        XCTAssertEqual(
            AndroidEmulatorService.swipeArguments(x1: 0, y1: 0, x2: 100, y2: 200),
            ["shell", "input", "swipe", "0", "0", "100", "200", "200"])
    }

    func testTextArgumentsEscapesSpaces() {
        XCTAssertEqual(
            AndroidEmulatorService.textArguments("hello world"),
            ["shell", "input", "text", "hello%sworld"])
    }

    func testDevicePointCenterMapsToDeviceCenter() {
        // Display exactly matches the image's aspect ratio, so there's no letterboxing.
        let point = AndroidEmulatorService.devicePoint(
            viewPoint: CGPoint(x: 50, y: 100), displaySize: CGSize(width: 100, height: 200),
            imageWidth: 100, imageHeight: 200, deviceWidth: 1000, deviceHeight: 2000)
        XCTAssertEqual(point.x, 500)
        XCTAssertEqual(point.y, 1000)
    }

    func testDevicePointClampsToDeviceBounds() {
        let point = AndroidEmulatorService.devicePoint(
            viewPoint: CGPoint(x: -50, y: 9999), displaySize: CGSize(width: 100, height: 200),
            imageWidth: 100, imageHeight: 200, deviceWidth: 1000, deviceHeight: 2000)
        XCTAssertEqual(point.x, 0)
        XCTAssertEqual(point.y, 2000)
    }

    func testDevicePointHandlesLetterboxedWideDisplay() {
        // Image (100x200, aspect 0.5) shown in a wider 400x200 display area: scale = 200/200 = 1,
        // image drawn at width 100 centered horizontally, offsetX = (400 - 100)/2 = 150.
        let point = AndroidEmulatorService.devicePoint(
            viewPoint: CGPoint(x: 150, y: 0), displaySize: CGSize(width: 400, height: 200),
            imageWidth: 100, imageHeight: 200, deviceWidth: 1000, deviceHeight: 2000)
        XCTAssertEqual(point.x, 0)
        XCTAssertEqual(point.y, 0)
    }
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `swift test --filter AndroidEmulatorServiceTests`
Expected: FAIL to build — `AndroidEmulatorService` doesn't exist yet.

- [ ] **Step 3: Implement the service**

```swift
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
        guard let range = output.range(of: "size:") else { return nil }
        let dims = output[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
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
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `swift test --filter AndroidEmulatorServiceTests`
Expected: PASS, 12 tests.

- [ ] **Step 5: Commit**

```bash
git add Sources/HelmCore/Services/AndroidEmulatorService.swift Tests/HelmCoreTests/AndroidEmulatorServiceTests.swift
git commit -m "feat(emulator): add AndroidEmulatorService (parsing, args, coordinate mapping)"
```

---

## Task 2: `ProcessRunner.runAsyncBinary` (binary subprocess output)

**Files:**
- Modify: `Sources/HelmCore/Services/ProcessRunner.swift`
- Test: `Tests/HelmCoreTests/ProcessRunnerTests.swift`

- [ ] **Step 1: Write the failing tests**

```swift
import XCTest
@testable import HelmCore

final class ProcessRunnerTests: XCTestCase {
    func testRunAsyncBinaryReturnsRawNonUTF8Bytes() async {
        // 0xFF/0xFE are invalid UTF-8 lead bytes — proves this doesn't go through UTF-8 string
        // decoding, which is exactly the bug this function exists to avoid (needed for the
        // binary PNG frames `adb exec-out screencap -p` produces).
        let data = await ProcessRunner.runAsyncBinary(
            executable: "/usr/bin/printf", arguments: ["\\xff\\xfe\\x01\\x00"])
        XCTAssertEqual(data, Data([0xff, 0xfe, 0x01, 0x00]))
    }

    func testRunAsyncBinaryOnLaunchFailureReturnsEmptyData() async {
        let data = await ProcessRunner.runAsyncBinary(executable: "/nonexistent/binary/path", arguments: [])
        XCTAssertEqual(data, Data())
    }
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `swift test --filter ProcessRunnerTests`
Expected: FAIL to build — `runAsyncBinary` doesn't exist yet.

- [ ] **Step 3: Implement**

Add this method inside the existing `public enum ProcessRunner { ... }` body in
`Sources/HelmCore/Services/ProcessRunner.swift`, near `runAsync`:

```swift
    /// Runs a command to completion and returns raw stdout bytes, unlike `run`/`runAsync` which
    /// decode stdout as UTF-8 (and would corrupt binary output, e.g. PNG image data).
    public static func runAsyncBinary(
        executable: String,
        arguments: [String],
        currentDirectory: String? = nil,
        environment: [String: String]? = nil
    ) async -> Data {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                if let currentDirectory {
                    process.currentDirectoryURL = URL(fileURLWithPath: currentDirectory)
                }
                if let environment {
                    process.environment = environment
                }
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                guard (try? process.run()) != nil else {
                    continuation.resume(returning: Data())
                    return
                }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                continuation.resume(returning: data)
            }
        }
    }
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `swift test --filter ProcessRunnerTests`
Expected: PASS, 2 tests.

- [ ] **Step 5: Run the full suite**

Run: `swift test`
Expected: PASS, 316 tests (302 baseline + 12 from Task 1 + 2 from Task 2), 0 failures.

- [ ] **Step 6: Commit**

```bash
git add Sources/HelmCore/Services/ProcessRunner.swift Tests/HelmCoreTests/ProcessRunnerTests.swift
git commit -m "feat(emulator): add ProcessRunner.runAsyncBinary for binary subprocess output"
```

---

## Task 3: Android SDK path resolution (`AppState`)

**Files:**
- Modify: `Sources/Helm/AppState.swift`

No new tests — `AppState` has no unit test harness (same as Phase 1's Task 4). Build-verified.

- [ ] **Step 1: Add the resolved-path property**

Near `var graphifyPath: String?` (`AppState.swift:83-84`), add:

```swift
    /// Root of the detected Android SDK (e.g. `~/Library/Android/sdk`), if found.
    var androidSDKPath: String?
    /// Derived from `androidSDKPath`; nil if the SDK itself wasn't found.
    var adbPath: String? { androidSDKPath.map { "\($0)/platform-tools/adb" } }
    var emulatorPath: String? { androidSDKPath.map { "\($0)/emulator/emulator" } }
```

- [ ] **Step 2: Add the resolver**

Near `resolveGraphify`/`resolveNgrok` (`AppState.swift:237-244`), add:

```swift
    nonisolated private static func resolveAndroidSDK(env: [String: String], explicitPath: String? = nil) -> String? {
        if let explicitPath, !explicitPath.isEmpty, FileManager.default.fileExists(atPath: explicitPath) {
            return explicitPath
        }
        if let home = env["ANDROID_HOME"], FileManager.default.fileExists(atPath: home) { return home }
        if let root = env["ANDROID_SDK_ROOT"], FileManager.default.fileExists(atPath: root) { return root }
        let defaultPath = "\(FileManager.default.homeDirectoryForCurrentUser.path)/Library/Android/sdk"
        return FileManager.default.fileExists(atPath: defaultPath) ? defaultPath : nil
    }
```

- [ ] **Step 3: Wire it into startup**

In `bootstrap()`, right after the existing `ngrokPath = await Task.detached(...)` line (`AppState.swift:187`, before `loadKGStatuses()`), add:

```swift
        androidSDKPath = await Task.detached(priority: .utility) { AppState.resolveAndroidSDK(env: env.environment) }.value
```

- [ ] **Step 4: Add the manual-override setter**

Near `setClaudePath` (`AppState.swift:473-477`), add:

```swift
    func setAndroidSDKPath(_ path: String?) {
        androidSDKPath = AppState.resolveAndroidSDK(
            env: sessions.environment.environment, explicitPath: path?.isEmpty == true ? nil : path)
    }
```

- [ ] **Step 5: Build**

Run: `swift build`
Expected: builds cleanly.

- [ ] **Step 6: Run the full suite**

Run: `swift test`
Expected: PASS, 316 tests, 0 failures (unchanged — no new tests this task).

- [ ] **Step 7: Commit**

```bash
git add Sources/Helm/AppState.swift
git commit -m "feat(emulator): resolve Android SDK path at startup"
```

---

## Task 4: Android SDK path override field (`SettingsView`)

**Files:**
- Modify: `Sources/Helm/Views/SettingsView.swift`

No new tests (SwiftUI, app target, build-verified — same as Phase 1's UI tasks).

- [ ] **Step 1: Add the field**

Add `@State private var androidSDKPathField = ""` next to the existing `@State private var claudePathField = ""` (`SettingsView.swift:7`).

Add a new `Section`, right after the existing `Section("Claude CLI") { ... }` block (`SettingsView.swift:55-86`) and before `Section("Storage")`:

```swift
            Section("Android SDK") {
                HStack {
                    Text("Status")
                    Spacer()
                    if let path = app.androidSDKPath {
                        Label("Found", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(path).font(.caption.monospaced()).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    } else {
                        Label("Not found", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }

                HStack {
                    TextField("Path to Android SDK", text: $androidSDKPathField)
                        .textFieldStyle(.roundedBorder)
                    Button("Browse…") {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = false
                        panel.canChooseDirectories = true
                        panel.allowsMultipleSelection = false
                        if panel.runModal() == .OK { androidSDKPathField = panel.url?.path ?? "" }
                    }
                    Button("Apply") {
                        app.setAndroidSDKPath(androidSDKPathField.isEmpty ? nil : androidSDKPathField)
                    }
                }
                Text("Leave empty to auto-detect from $ANDROID_HOME or ~/Library/Android/sdk.")
                    .font(.caption).foregroundStyle(.secondary)
            }
```

Update the existing `.onAppear` (`SettingsView.swift:96`) to also seed the new field:

```swift
        .onAppear {
            claudePathField = app.claudePath ?? ""
            androidSDKPathField = app.androidSDKPath ?? ""
            remoteOn = app.remoteRunning
        }
```

- [ ] **Step 2: Build**

Run: `swift build`
Expected: builds cleanly.

- [ ] **Step 3: Commit**

```bash
git add Sources/Helm/Views/SettingsView.swift
git commit -m "feat(emulator): Android SDK path override in Settings"
```

---

## Task 5: `EmulatorController` — boot lifecycle

**Files:**
- Create: `Sources/Helm/EmulatorController.swift`

No new tests (live process/timer state, app target — same "build-verified, manual later" convention as Phase 1's UI tasks; the parsing this depends on is already tested in Task 1).

- [ ] **Step 1: Create the file**

```swift
import Foundation
import AppKit
import Observation
import HelmCore

/// Owns one project's Android emulator: boot lifecycle, screen mirroring, and input forwarding.
/// A live object outside the SwiftUI view lifecycle (like `BrowserModel` for the in-app browser),
/// so the emulator — and its mirrored screen — survive tab switches. Tool paths (`adbPath`,
/// `emulatorPath`) are passed in per call rather than stored, so a Settings change mid-session is
/// always picked up.
@MainActor
@Observable
final class EmulatorController {
    enum BootState: Equatable {
        case notRunning
        case booting
        case ready
        case failed(String)
    }

    private(set) var bootState: BootState = .notRunning
    private(set) var bootedAVD: String?
    private(set) var deviceSize: (width: Int, height: Int)?

    private var process: Process?
    private var bootPollTask: Task<Void, Never>?

    /// Launches `<emulatorPath> -avd <avd>` and polls `adb shell getprop sys.boot_completed`
    /// until boot finishes, then caches the device's screen resolution via `adb shell wm size`.
    func boot(avd: String, emulatorPath: String, adbPath: String) {
        guard bootState == .notRunning || isFailed else { return }
        bootState = .booting
        bootedAVD = avd

        let process = Process()
        process.executableURL = URL(fileURLWithPath: emulatorPath)
        process.arguments = ["-avd", avd]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] _ in
            Task { @MainActor in self?.handleProcessTermination() }
        }
        do {
            try process.run()
        } catch {
            bootState = .failed("could not launch emulator: \(error.localizedDescription)")
            return
        }
        self.process = process

        bootPollTask = Task { [weak self] in
            guard let self else { return }
            for _ in 0..<150 { // ~5 minutes at 2s intervals
                if Task.isCancelled { return }
                let result = await ProcessRunner.runAsync(
                    executable: adbPath, arguments: ["shell", "getprop", "sys.boot_completed"])
                if AndroidEmulatorService.isBootCompleted(result.stdout) {
                    await self.finishBooting(adbPath: adbPath)
                    return
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
            self.bootState = .failed("emulator did not finish booting")
        }
    }

    private func finishBooting(adbPath: String) async {
        let sizeResult = await ProcessRunner.runAsync(executable: adbPath, arguments: ["shell", "wm", "size"])
        deviceSize = AndroidEmulatorService.parseScreenSize(sizeResult.stdout)
        bootState = .ready
    }

    /// Stops the emulator process and resets to `.notRunning`.
    func stop() {
        bootPollTask?.cancel()
        bootPollTask = nil
        process?.terminate()
        process = nil
        bootState = .notRunning
        bootedAVD = nil
        deviceSize = nil
    }

    private func handleProcessTermination() {
        process = nil
        bootPollTask?.cancel()
        bootPollTask = nil
        bootState = .notRunning
        bootedAVD = nil
        deviceSize = nil
    }

    private var isFailed: Bool {
        if case .failed = bootState { return true }
        return false
    }
}
```

- [ ] **Step 2: Build**

Run: `swift build`
Expected: builds cleanly.

- [ ] **Step 3: Commit**

```bash
git add Sources/Helm/EmulatorController.swift
git commit -m "feat(emulator): EmulatorController boot lifecycle"
```

---

## Task 6: `EmulatorController` — screen mirroring

**Files:**
- Modify: `Sources/Helm/EmulatorController.swift`

No new tests (live polling loop, app target).

- [ ] **Step 1: Add mirroring state and methods**

Add a new stored property next to `deviceSize`:

```swift
    private(set) var currentFrame: CGImage?
```

Add a new private property next to `bootPollTask`:

```swift
    private var mirrorTask: Task<Void, Never>?
```

Add these methods (e.g. after `stop()`):

```swift
    /// Starts polling `adb exec-out screencap -p` (~2 fps) and publishing decoded frames to
    /// `currentFrame`. A no-op if already mirroring or not booted. Call when the Emulator tab
    /// becomes visible; pair with `stopMirroring()` when it's hidden — the emulator process
    /// itself is unaffected either way.
    func startMirroring(adbPath: String) {
        guard bootState == .ready, mirrorTask == nil else { return }
        mirrorTask = Task { [weak self] in
            while !Task.isCancelled {
                let data = await ProcessRunner.runAsyncBinary(
                    executable: adbPath, arguments: ["exec-out", "screencap", "-p"])
                if let image = EmulatorController.decodeImage(data) {
                    guard let self, !Task.isCancelled else { return }
                    self.currentFrame = image
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    func stopMirroring() {
        mirrorTask?.cancel()
        mirrorTask = nil
    }

    private static func decodeImage(_ data: Data) -> CGImage? {
        guard !data.isEmpty else { return nil }
        return NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
```

- [ ] **Step 2: Update `stop()` and `handleProcessTermination()` to also stop mirroring**

`stop()` becomes:

```swift
    func stop() {
        bootPollTask?.cancel()
        bootPollTask = nil
        stopMirroring()
        process?.terminate()
        process = nil
        bootState = .notRunning
        bootedAVD = nil
        deviceSize = nil
        currentFrame = nil
    }
```

`handleProcessTermination()` becomes:

```swift
    private func handleProcessTermination() {
        process = nil
        bootPollTask?.cancel()
        bootPollTask = nil
        stopMirroring()
        bootState = .notRunning
        bootedAVD = nil
        deviceSize = nil
        currentFrame = nil
    }
```

- [ ] **Step 3: Build**

Run: `swift build`
Expected: builds cleanly.

- [ ] **Step 4: Commit**

```bash
git add Sources/Helm/EmulatorController.swift
git commit -m "feat(emulator): EmulatorController screen mirroring"
```

---

## Task 7: `EmulatorController` — input forwarding

**Files:**
- Modify: `Sources/Helm/EmulatorController.swift`

No new tests (thin wrappers over already-tested `AndroidEmulatorService` argument builders).

- [ ] **Step 1: Add input methods**

Add these methods (e.g. after `stopMirroring()`):

```swift
    // MARK: - Input forwarding

    func tap(x: Int, y: Int, adbPath: String) {
        Task {
            _ = await ProcessRunner.runAsync(
                executable: adbPath, arguments: AndroidEmulatorService.tapArguments(x: x, y: y))
        }
    }

    func swipe(from: (x: Int, y: Int), to: (x: Int, y: Int), adbPath: String) {
        Task {
            _ = await ProcessRunner.runAsync(
                executable: adbPath,
                arguments: AndroidEmulatorService.swipeArguments(x1: from.x, y1: from.y, x2: to.x, y2: to.y))
        }
    }

    func typeText(_ text: String, adbPath: String) {
        Task {
            _ = await ProcessRunner.runAsync(
                executable: adbPath, arguments: AndroidEmulatorService.textArguments(text))
        }
    }
```

- [ ] **Step 2: Build**

Run: `swift build`
Expected: builds cleanly.

- [ ] **Step 3: Commit**

```bash
git add Sources/Helm/EmulatorController.swift
git commit -m "feat(emulator): EmulatorController input forwarding"
```

---

## Task 8: `AppState` — emulator registry + `.emulator` tab

**Files:**
- Modify: `Sources/Helm/AppState.swift`

No new tests.

- [ ] **Step 1: Add the registry**

Next to `var browsers: [UUID: BrowserModel] = [:]` (`AppState.swift:60`), add:

```swift
    /// Per-project Android emulator controller (owns its running process + mirrored frame; kept
    /// across tab switches).
    var emulators: [UUID: EmulatorController] = [:]
```

Next to `func browser(for project: Project) -> BrowserModel { ... }` (`AppState.swift:502-508`), add:

```swift
    /// The lazily-created emulator controller for a project.
    func emulator(for project: Project) -> EmulatorController {
        if let existing = emulators[project.id] { return existing }
        let controller = EmulatorController()
        emulators[project.id] = controller
        return controller
    }
```

- [ ] **Step 2: Add the tab case**

In `enum DetailTab` (`AppState.swift:27-47`), add a case and its symbol:

```swift
    enum DetailTab: String, CaseIterable, Identifiable {
        case session = "Session"
        case diffs = "Source Control"
        case history = "History"
        case superpowers = "Superpowers"
        case workflows = "Workflows"
        case editor = "Editor"
        case browser = "Browser"
        case emulator = "Emulator"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .session: return "rectangle.split.2x1"
            case .diffs: return "arrow.triangle.branch"
            case .history: return "clock.arrow.circlepath"
            case .superpowers: return "sparkles"
            case .workflows: return "point.3.connected.trianglepath.dotted"
            case .editor: return "pencil.and.outline"
            case .browser: return "globe"
            case .emulator: return "candybarphone"
            }
        }
    }
```

- [ ] **Step 3: Build**

Run: `swift build`
Expected: builds cleanly. (`ProjectDetailView`'s `ForEach(AppState.DetailTab.allCases)` will now also render an "Emulator" tab for every project until Task 9 adds the platform filter — expected and fixed next task.)

- [ ] **Step 4: Commit**

```bash
git add Sources/Helm/AppState.swift
git commit -m "feat(emulator): emulators registry + .emulator DetailTab case"
```

---

## Task 9: `EmulatorPane` (the view)

**Files:**
- Create: `Sources/Helm/Views/EmulatorPane.swift`

No new tests. This creates the view standalone — nothing references it yet (that's Task 10), so
the build must stay green on its own after this task, same as every other task in this plan.

- [ ] **Step 1: Create the file**

```swift
import SwiftUI
import HelmCore

struct EmulatorPane: View {
    @Environment(AppState.self) private var app
    let project: Project

    @State private var controller: EmulatorController?
    @State private var selectedAVD: String?
    @State private var availableAVDs: [String] = []
    @State private var typedText = ""

    var body: some View {
        Group {
            if let controller {
                content(controller)
            } else {
                Color.clear
            }
        }
        .onAppear {
            if controller == nil { controller = app.emulator(for: project) }
            refreshAVDs()
        }
        .onDisappear {
            controller?.stopMirroring()
        }
    }

    @ViewBuilder
    private func content(_ controller: EmulatorController) -> some View {
        switch controller.bootState {
        case .notRunning:
            pickerState(controller)
        case .booting:
            bootingState(controller)
        case .ready:
            readyState(controller)
                .onAppear {
                    if let adb = app.adbPath { controller.startMirroring(adbPath: adb) }
                }
        case .failed(let message):
            failedState(controller, message)
        }
    }

    // MARK: - States

    @ViewBuilder
    private func pickerState(_ controller: EmulatorController) -> some View {
        if app.androidSDKPath == nil {
            emptyState(
                title: "Android SDK not found", message: "Set its path in Settings.",
                systemImage: "exclamationmark.triangle.fill")
        } else if availableAVDs.isEmpty {
            VStack(spacing: 14) {
                emptyState(
                    title: "No AVDs found", message: "Create one in Android Studio, then refresh.",
                    systemImage: "candybarphone")
                Button("Refresh") { refreshAVDs() }
                    .buttonStyle(.helmPrimary)
            }
        } else {
            VStack(spacing: 14) {
                Text("Choose a device").font(.headline).foregroundStyle(Theme.textPrimary)
                Picker("AVD", selection: $selectedAVD) {
                    ForEach(availableAVDs, id: \.self) { avd in
                        Text(avd).tag(Optional(avd))
                    }
                }
                .labelsHidden()
                .frame(width: 280)
                Button("Launch") {
                    guard let avd = selectedAVD, let emulatorPath = app.emulatorPath, let adb = app.adbPath else { return }
                    controller.boot(avd: avd, emulatorPath: emulatorPath, adbPath: adb)
                }
                .buttonStyle(.helmPrimary)
                .disabled(selectedAVD == nil || app.emulatorPath == nil || app.adbPath == nil)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func bootingState(_ controller: EmulatorController) -> some View {
        VStack(spacing: 14) {
            ProgressView()
            Text("Booting \(controller.bootedAVD ?? "emulator")…")
                .font(.headline).foregroundStyle(Theme.textPrimary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func failedState(_ controller: EmulatorController, _ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 32)).foregroundStyle(Theme.danger)
            Text(message).font(.callout).foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
            Button("Try Again") { controller.stop() }
                .buttonStyle(.helmPrimary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private func readyState(_ controller: EmulatorController) -> some View {
        VStack(spacing: 0) {
            toolbar(controller)
            Divider().overlay(Theme.stroke)
            GeometryReader { geo in
                if let frame = controller.currentFrame {
                    Image(frame, scale: 1, orientation: .up, label: Text(""))
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .gesture(tapGesture(controller, displaySize: geo.size, image: frame))
                        .gesture(swipeGesture(controller, displaySize: geo.size, image: frame))
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private func toolbar(_ controller: EmulatorController) -> some View {
        HStack(spacing: 10) {
            Text(controller.bootedAVD ?? "").font(.caption.weight(.medium)).foregroundStyle(Theme.textSecondary)
            TextField("Type text, press Return to send", text: $typedText)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    guard !typedText.isEmpty, let adb = app.adbPath else { return }
                    controller.typeText(typedText, adbPath: adb)
                    typedText = ""
                }
            Spacer()
            Button("Stop") { controller.stop() }
                .buttonStyle(.plain).foregroundStyle(Theme.danger)
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(Theme.sidebar)
    }

    // MARK: - Gestures

    private func tapGesture(_ controller: EmulatorController, displaySize: CGSize, image: CGImage) -> some Gesture {
        SpatialTapGesture().onEnded { value in
            guard let adb = app.adbPath, let device = controller.deviceSize else { return }
            let point = AndroidEmulatorService.devicePoint(
                viewPoint: value.location, displaySize: displaySize,
                imageWidth: image.width, imageHeight: image.height,
                deviceWidth: device.width, deviceHeight: device.height)
            controller.tap(x: point.x, y: point.y, adbPath: adb)
        }
    }

    private func swipeGesture(_ controller: EmulatorController, displaySize: CGSize, image: CGImage) -> some Gesture {
        DragGesture(minimumDistance: 8).onEnded { value in
            guard let adb = app.adbPath, let device = controller.deviceSize else { return }
            let start = AndroidEmulatorService.devicePoint(
                viewPoint: value.startLocation, displaySize: displaySize,
                imageWidth: image.width, imageHeight: image.height,
                deviceWidth: device.width, deviceHeight: device.height)
            let end = AndroidEmulatorService.devicePoint(
                viewPoint: value.location, displaySize: displaySize,
                imageWidth: image.width, imageHeight: image.height,
                deviceWidth: device.width, deviceHeight: device.height)
            controller.swipe(from: start, to: end, adbPath: adb)
        }
    }

    // MARK: - Helpers

    private func refreshAVDs() {
        guard let emulatorPath = app.emulatorPath else { availableAVDs = []; return }
        Task {
            let result = await ProcessRunner.runAsync(executable: emulatorPath, arguments: ["-list-avds"])
            let avds = AndroidEmulatorService.parseAVDList(result.stdout)
            availableAVDs = avds
            if selectedAVD == nil { selectedAVD = avds.first }
        }
    }

    private func emptyState(title: String, message: String, systemImage: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage).font(.system(size: 32)).foregroundStyle(Theme.textTertiary)
            Text(title).font(.headline).foregroundStyle(Theme.textPrimary)
            Text(message).font(.callout).foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
```

- [ ] **Step 2: Build**

Run: `swift build`
Expected: builds cleanly. Nothing references `EmulatorPane` yet (that's Task 10) — it just needs
to compile standalone.

- [ ] **Step 3: Run the full suite**

Run: `swift test`
Expected: PASS, 316 tests, 0 failures (unchanged — no new tests since Task 2).

- [ ] **Step 4: Commit**

```bash
git add Sources/Helm/Views/EmulatorPane.swift
git commit -m "feat(emulator): EmulatorPane — AVD picker, boot progress, live mirror, input"
```

---

## Task 10: `ProjectDetailView` — gated tab visibility + mount point

**Files:**
- Modify: `Sources/Helm/Views/ProjectDetailView.swift`

No new tests.

- [ ] **Step 1: Filter the tab bar by detected platform**

In the `tabBar` computed property (`ProjectDetailView.swift:94-113`), change:

```swift
            ForEach(AppState.DetailTab.allCases) { tab in
```

to:

```swift
            ForEach(visibleTabs) { tab in
```

Add a new computed property near `tabBar` (or directly above it):

```swift
    private var visibleTabs: [AppState.DetailTab] {
        AppState.DetailTab.allCases.filter { tab in
            tab != .emulator || project.detectedPlatforms?.contains(.android) == true
        }
    }
```

- [ ] **Step 2: Mount `EmulatorPane` in the content switch**

In the `content` computed property's `switch app.detailTab { ... }` (`ProjectDetailView.swift:121-138`), add a case right after `.browser`:

```swift
            case .browser:
                BrowserPane(project: project)
            case .emulator:
                EmulatorPane(project: project)
```

- [ ] **Step 3: Build**

Run: `swift build`
Expected: builds cleanly — `EmulatorPane` already exists from Task 9, and `AppState.DetailTab.emulator`
already exists from Task 8, so this task only ever adds references to things that already compile.

- [ ] **Step 4: Run the full suite**

Run: `swift test`
Expected: PASS, 316 tests, 0 failures (unchanged).

- [ ] **Step 5: Commit**

```bash
git add Sources/Helm/Views/ProjectDetailView.swift
git commit -m "feat(emulator): gate Emulator tab on detected Android platform"
```

---

## Task 11: Full verification + manual smoke test

**Files:** none (verification only)

- [ ] **Step 1: Run the full test suite**

Run: `swift test`
Expected: PASS, 316 tests, 0 failures.

- [ ] **Step 2: Build the app bundle**

Run: `./scripts/bundle.sh release`
Expected: succeeds, produces `Helm.app`.

- [ ] **Step 3: Check for a local Android SDK**

```bash
ls "$HOME/Library/Android/sdk/emulator/emulator" 2>/dev/null && echo "SDK present" || echo "no local Android SDK"
"$HOME/Library/Android/sdk/emulator/emulator" -list-avds 2>/dev/null
```

If this machine has no Android SDK, or has an SDK but no AVDs configured, **stop here and report
DONE_WITH_CONCERNS**: automated verification (Steps 1-2) passed, but the manual live-emulator check
below needs to happen on a machine with Android Studio's SDK + at least one AVD set up — likely the
user's own machine, not this environment. Say so explicitly; don't skip silently.

- [ ] **Step 4: Manual verification** (only if Step 3 found a usable SDK + AVD)

```bash
open Helm.app
```

In the app, on a project Phase 1 detected as Android (or add a fresh one — see Phase 1's plan for
how to construct a minimal Android-marker fixture directory):
1. Open the project, confirm an "Emulator" tab appears (and does NOT appear on a non-Android
   project).
2. Open the Emulator tab — confirm the AVD picker lists your AVD(s).
3. Pick one, click Launch — confirm a "Booting…" state appears, then (once the emulator finishes
   booting — can take a minute or more) the live mirrored screen appears.
4. Tap somewhere on the mirrored screen — confirm the tap registers on the actual emulator (e.g.
   opens an app icon).
5. Drag on the mirrored screen — confirm it registers as a swipe (e.g. scrolls a list or the app
   drawer).
6. Type something in the toolbar's text field and press Return — confirm it's typed into whatever
   currently has focus on the device (e.g. tap a text field on the device first).
7. Click Stop — confirm the mirror stops and the pane returns to the AVD picker; confirm (via
   Activity Monitor or `ps`) the `emulator` process is actually gone.
8. Switch to another tab and back — confirm the emulator (if still running) is still mirroring
   without a re-launch.

- [ ] **Step 5: Report results**

If manual verification (Step 4) ran: report pass/fail per sub-step, plus any rough edges (frame
rate, coordinate-mapping accuracy, gesture responsiveness) as DONE_WITH_CONCERNS if anything felt
off but wasn't a hard failure.

If Step 3 found no local SDK: report DONE_WITH_CONCERNS exactly as instructed there — automated
checks passed, live manual check deferred.
