# Android/iOS project-type detection (Phase 1) — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Detect whether a Helm-managed project directory is an Android app, an iOS app, both, or neither, cache the result on `Project`, and surface it in the sidebar and project header — with no subprocess, just filesystem checks.

**Architecture:** A pure `PlatformDetectionService.detect(at:) -> Set<ProjectPlatform>` in `HelmCore` (bounded, explicit-path `FileManager` checks — no recursion). `WorkspaceStore` calls it on `addProject`, exposes a `rescanPlatform(id:)` for manual re-scan, and a `backfillPlatformDetection()` that fills in any project whose `detectedPlatforms` is still `nil` (saved before this feature existed) — called once from `AppState.bootstrap()`. Two small SwiftUI touch points (`ProjectDetailView` header badges + rescan button, `SidebarView` row glyphs) read the cached value; neither view triggers detection itself.

**Tech Stack:** Swift 6 package (Swift 5 language mode), XCTest, `HelmCore` library + `Helm` app targets.

**Spec:** `docs/superpowers/specs/2026-07-31-android-ios-platform-detection-design.md`

---

## Background the implementer needs

- `Project` (`Sources/HelmCore/Models/Workspace.swift`) is a `Codable, Identifiable, Hashable, Sendable` struct. It already has one optional field with a default (`description: String? = nil`) that decodes fine from old JSON missing that key — the same pattern this plan uses for the two new fields.
- `WorkspaceStore` (`Sources/HelmCore/Services/WorkspaceStore.swift`) is `@MainActor @Observable`. All mutation methods follow the same shape: find the space/project by id, mutate the in-memory `spaces` array, call `save()`. `save()` re-serializes the whole `WorkspaceDocument` — safe to call once per logical operation.
- `GitService` (`Sources/HelmCore/Services/GitService.swift`) is the existing precedent for a static-namespace `HelmCore` service that inspects a project directory — but it shells out to `git` and is called asynchronously. `PlatformDetectionService` does **not** need that: it's just `FileManager.fileExists`/`contentsOfDirectory`/`String(contentsOfFile:)` calls, cheap enough to call synchronously on the main actor (this is explicitly called out in the spec).
- `AppState` (`Sources/Helm/AppState.swift`) is `@MainActor @Observable final class`. Its `init()` constructs `WorkspaceStore` synchronously; its `func bootstrap() async` (called once at launch) does the rest of startup (shell environment resolution, `graphifyPath`/`ngrokPath` resolution, `refreshAllDashboard()`, etc.) — all still MainActor-isolated (no `nonisolated`/actor hops), so a plain synchronous call to a `WorkspaceStore` method needs no `await`.
- `ProjectDetailView` (`Sources/Helm/Views/ProjectDetailView.swift`) already renders a git-branch capsule pill in its `header` computed property (`Label(git.branch ?? "—", systemImage: "arrow.triangle.branch")` styled with `Theme.surfaceHover`/`Theme.stroke`) — the platform badges reuse that exact style.
- `SidebarView` (`Sources/Helm/Views/SidebarView.swift`)'s `projectRow(_:)` renders `Text(project.name)` then a `Spacer(minLength: 4)` then a live-session-count pill — the platform glyphs go between the name and the spacer.
- Theme tokens used below (`Theme.surfaceHover`, `Theme.stroke`, `Theme.textSecondary`, `Theme.textTertiary`) already exist and are used exactly this way elsewhere in these two files — no new tokens needed.

Baseline: `swift build` clean, `swift test` = **286 tests, 0 failures** (confirmed 2026-07-31). Re-run `swift test` after every task; the count should only ever go up.

## File map

- `Sources/HelmCore/Models/Workspace.swift` — `ProjectPlatform` enum + two new `Project` fields.
- `Sources/HelmCore/Services/PlatformDetectionService.swift` — **new**, the detection logic.
- `Sources/HelmCore/Services/WorkspaceStore.swift` — `addProject` runs detection; new `rescanPlatform(id:)` and `backfillPlatformDetection()`.
- `Sources/Helm/AppState.swift` — one-line call to `backfillPlatformDetection()` in `bootstrap()`.
- `Sources/Helm/Views/ProjectDetailView.swift` — header platform badges + rescan button.
- `Sources/Helm/Views/SidebarView.swift` — project row platform glyphs.
- `Tests/HelmCoreTests/ProjectPlatformTests.swift` — **new**.
- `Tests/HelmCoreTests/PlatformDetectionServiceTests.swift` — **new**.
- `Tests/HelmCoreTests/WorkspaceStoreTests.swift` — new test methods appended.

---

## Task 1: `ProjectPlatform` model + `Project` fields

**Files:**
- Modify: `Sources/HelmCore/Models/Workspace.swift`
- Test: `Tests/HelmCoreTests/ProjectPlatformTests.swift`

- [ ] **Step 1: Write the failing tests**

```swift
import XCTest
@testable import HelmCore

final class ProjectPlatformTests: XCTestCase {
    func testDisplayNameAndSymbol() {
        XCTAssertEqual(ProjectPlatform.android.displayName, "Android")
        XCTAssertEqual(ProjectPlatform.android.symbolName, "candybarphone")
        XCTAssertEqual(ProjectPlatform.ios.displayName, "iOS")
        XCTAssertEqual(ProjectPlatform.ios.symbolName, "apple.logo")
    }

    /// Simulates a `workspace.json` written before this feature existed: the two new keys
    /// are simply absent. Decoding must succeed with both fields `nil`, not throw.
    func testProjectDecodesWithoutPlatformKeys() throws {
        let json = """
        {
            "id": "00000000-0000-0000-0000-000000000001",
            "name": "Proj",
            "path": "/tmp/proj",
            "addedAt": "2026-01-01T00:00:00Z"
        }
        """.data(using: .utf8)!
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let project = try decoder.decode(Project.self, from: json)
        XCTAssertNil(project.detectedPlatforms)
        XCTAssertNil(project.platformDetectedAt)
    }

    func testProjectRoundTripsPlatforms() throws {
        var project = Project(name: "Proj", path: "/tmp/proj")
        project.detectedPlatforms = [.android, .ios]
        project.platformDetectedAt = Date(timeIntervalSince1970: 0)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let data = try encoder.encode(project)
        let decoded = try decoder.decode(Project.self, from: data)
        XCTAssertEqual(decoded.detectedPlatforms, [.android, .ios])
        XCTAssertNotNil(decoded.platformDetectedAt)
    }
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `swift test --filter ProjectPlatformTests`
Expected: FAIL to build — `ProjectPlatform` and `Project.detectedPlatforms`/`platformDetectedAt` don't exist yet.

- [ ] **Step 3: Add the enum and fields**

In `Sources/HelmCore/Models/Workspace.swift`, add this new type above `Project`:

```swift
/// A mobile platform a project targets, detected from filesystem markers.
public enum ProjectPlatform: String, Codable, Sendable, CaseIterable, Hashable {
    case android
    case ios

    public var displayName: String {
        switch self {
        case .android: return "Android"
        case .ios: return "iOS"
        }
    }

    /// SF Symbol shown next to the platform badge. SF Symbols has no Apple-authored Android
    /// mark, so Android uses a neutral generic-phone glyph rather than a brand mark.
    public var symbolName: String {
        switch self {
        case .android: return "candybarphone"
        case .ios: return "apple.logo"
        }
    }
}
```

Then add these two stored properties to `Project`, right after `description`:

```swift
    /// Optional free-form notes, set via the Edit dialog. `nil` when unset.
    public var description: String? = nil
    /// Detected mobile platform(s), or `nil` if never scanned (e.g. a project persisted before
    /// this feature existed). An empty set means "scanned, no Android/iOS markers found".
    public var detectedPlatforms: Set<ProjectPlatform>? = nil
    /// When `detectedPlatforms` was last computed.
    public var platformDetectedAt: Date? = nil
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `swift test --filter ProjectPlatformTests`
Expected: PASS, 3 tests.

- [ ] **Step 5: Commit**

```bash
git add Sources/HelmCore/Models/Workspace.swift Tests/HelmCoreTests/ProjectPlatformTests.swift
git commit -m "feat(platform): add ProjectPlatform model + Project.detectedPlatforms fields"
```

---

## Task 2: `PlatformDetectionService`

**Files:**
- Create: `Sources/HelmCore/Services/PlatformDetectionService.swift`
- Test: `Tests/HelmCoreTests/PlatformDetectionServiceTests.swift`

- [ ] **Step 1: Write the failing tests**

```swift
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
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `swift test --filter PlatformDetectionServiceTests`
Expected: FAIL to build — `PlatformDetectionService` doesn't exist yet.

- [ ] **Step 3: Implement the service**

```swift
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
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `swift test --filter PlatformDetectionServiceTests`
Expected: PASS, 8 tests.

- [ ] **Step 5: Commit**

```bash
git add Sources/HelmCore/Services/PlatformDetectionService.swift Tests/HelmCoreTests/PlatformDetectionServiceTests.swift
git commit -m "feat(platform): add PlatformDetectionService"
```

---

## Task 3: `WorkspaceStore` integration (detect on add, rescan, backfill)

**Files:**
- Modify: `Sources/HelmCore/Services/WorkspaceStore.swift`
- Test: `Tests/HelmCoreTests/WorkspaceStoreTests.swift`

- [ ] **Step 1: Write the failing tests**

Append these methods to `WorkspaceStoreTests` (it already has a private `tempURL()` helper for the workspace JSON file — reuse it):

```swift
    func testAddProjectRunsPlatformDetection() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("helm-ws-proj-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try? "".write(to: dir.appendingPathComponent("settings.gradle"), atomically: true, encoding: .utf8)
        try? "".write(to: dir.appendingPathComponent("build.gradle"), atomically: true, encoding: .utf8)

        let store = WorkspaceStore(fileURL: tempURL())
        let space = store.addSpace(name: "S")
        let project = store.addProject(path: dir.path, toSpace: space.id)
        XCTAssertEqual(project?.detectedPlatforms, [.android])
        XCTAssertNotNil(project?.platformDetectedAt)
    }

    func testRescanPlatformUpdatesExistingProject() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("helm-ws-rescan-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = WorkspaceStore(fileURL: tempURL())
        let space = store.addSpace(name: "S")
        let project = store.addProject(path: dir.path, toSpace: space.id)!
        XCTAssertEqual(project.detectedPlatforms, [])

        // Markers appear after the project was already added to Helm.
        try? FileManager.default.createDirectory(
            at: dir.appendingPathComponent("App.xcodeproj"), withIntermediateDirectories: true)

        store.rescanPlatform(id: project.id)
        XCTAssertEqual(store.spaces.first?.projects.first?.detectedPlatforms, [.ios])
    }

    func testBackfillPlatformDetectionFillsNeverScannedProjects() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("helm-ws-backfill-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(
            at: dir.appendingPathComponent("App.xcodeproj"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Hand-write a workspace.json in the pre-feature shape: no detectedPlatforms key at all.
        let json = """
        {
            "version": 1,
            "spaces": [
                {
                    "id": "11111111-1111-1111-1111-111111111111",
                    "name": "S",
                    "symbol": "folder",
                    "projects": [
                        {
                            "id": "22222222-2222-2222-2222-222222222222",
                            "name": "Proj",
                            "path": "\(dir.path)",
                            "addedAt": "2026-01-01T00:00:00Z"
                        }
                    ]
                }
            ]
        }
        """
        let url = tempURL()
        try json.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        let store = WorkspaceStore(fileURL: url)
        XCTAssertNil(store.spaces.first?.projects.first?.detectedPlatforms)

        store.backfillPlatformDetection()
        XCTAssertEqual(store.spaces.first?.projects.first?.detectedPlatforms, [.ios])
    }

    func testBackfillPlatformDetectionSkipsAlreadyScannedProjects() throws {
        // Directory now has Android markers, but the saved project already has an EMPTY
        // (not nil) detectedPlatforms — i.e. it was already scanned once and found nothing.
        // Backfill must leave it alone; that's what rescan is for.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("helm-ws-backfill-skip-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? "".write(to: dir.appendingPathComponent("settings.gradle"), atomically: true, encoding: .utf8)
        try? "".write(to: dir.appendingPathComponent("build.gradle"), atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: dir) }

        let json = """
        {
            "version": 1,
            "spaces": [
                {
                    "id": "11111111-1111-1111-1111-111111111111",
                    "name": "S",
                    "symbol": "folder",
                    "projects": [
                        {
                            "id": "22222222-2222-2222-2222-222222222222",
                            "name": "Proj",
                            "path": "\(dir.path)",
                            "addedAt": "2026-01-01T00:00:00Z",
                            "detectedPlatforms": [],
                            "platformDetectedAt": "2026-01-01T00:00:00Z"
                        }
                    ]
                }
            ]
        }
        """
        let url = tempURL()
        try json.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        let store = WorkspaceStore(fileURL: url)
        store.backfillPlatformDetection()
        XCTAssertEqual(store.spaces.first?.projects.first?.detectedPlatforms, [])
    }

    func testBackfillPlatformDetectionSkipsMissingDirectories() throws {
        // Never-scanned project whose directory doesn't currently exist (e.g. an unmounted
        // drive) — backfill must leave it `nil` so a later launch can retry.
        let missingPath = "/tmp/helm-does-not-exist-\(UUID().uuidString)"
        let json = """
        {
            "version": 1,
            "spaces": [
                {
                    "id": "11111111-1111-1111-1111-111111111111",
                    "name": "S",
                    "symbol": "folder",
                    "projects": [
                        {
                            "id": "22222222-2222-2222-2222-222222222222",
                            "name": "Proj",
                            "path": "\(missingPath)",
                            "addedAt": "2026-01-01T00:00:00Z"
                        }
                    ]
                }
            ]
        }
        """
        let url = tempURL()
        try json.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        let store = WorkspaceStore(fileURL: url)
        store.backfillPlatformDetection()
        XCTAssertNil(store.spaces.first?.projects.first?.detectedPlatforms)
    }
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `swift test --filter WorkspaceStoreTests`
Expected: FAIL to build — `rescanPlatform(id:)` and `backfillPlatformDetection()` don't exist yet, and `addProject` doesn't set `detectedPlatforms`.

- [ ] **Step 3: Implement**

In `addProject` (`Sources/HelmCore/Services/WorkspaceStore.swift`), change:

```swift
        let project = Project(
            name: name ?? URL(fileURLWithPath: standardized).lastPathComponent,
            path: standardized
        )
        spaces[idx].projects.append(project)
        save()
        return project
```

to:

```swift
        var project = Project(
            name: name ?? URL(fileURLWithPath: standardized).lastPathComponent,
            path: standardized
        )
        project.detectedPlatforms = PlatformDetectionService.detect(at: standardized)
        project.platformDetectedAt = Date()
        spaces[idx].projects.append(project)
        save()
        return project
```

Then add these two new methods after `updateProjectPath(id:to:)`:

```swift
    /// Re-runs platform detection for one project (manual rescan, e.g. after the user adds
    /// Android/iOS marker files following the initial add). A no-op if the directory is
    /// currently missing (e.g. an unmounted drive) — leaves the prior result untouched rather
    /// than overwriting it with an empty scan.
    public func rescanPlatform(id: Project.ID) {
        for i in spaces.indices {
            if let j = spaces[i].projects.firstIndex(where: { $0.id == id }) {
                guard spaces[i].projects[j].exists else { return }
                spaces[i].projects[j].detectedPlatforms = PlatformDetectionService.detect(at: spaces[i].projects[j].path)
                spaces[i].projects[j].platformDetectedAt = Date()
                save()
                return
            }
        }
    }

    /// Runs platform detection for any project that has never been scanned
    /// (`detectedPlatforms == nil` — persisted before this feature existed) and whose directory
    /// currently exists (a missing directory is left `nil` so a later launch can retry once it
    /// reappears). Call once at startup. Cheap (filesystem checks only), so this runs
    /// synchronously.
    public func backfillPlatformDetection() {
        var changed = false
        for i in spaces.indices {
            for j in spaces[i].projects.indices {
                guard spaces[i].projects[j].detectedPlatforms == nil, spaces[i].projects[j].exists else { continue }
                spaces[i].projects[j].detectedPlatforms = PlatformDetectionService.detect(at: spaces[i].projects[j].path)
                spaces[i].projects[j].platformDetectedAt = Date()
                changed = true
            }
        }
        if changed { save() }
    }
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `swift test --filter WorkspaceStoreTests`
Expected: PASS, 17 tests (12 existing + 5 new).

- [ ] **Step 5: Run the full suite**

Run: `swift test`
Expected: PASS, 302 tests (286 baseline + 3 from Task 1 + 8 from Task 2 + 5 from Task 3), 0 failures.

- [ ] **Step 6: Commit**

```bash
git add Sources/HelmCore/Services/WorkspaceStore.swift Tests/HelmCoreTests/WorkspaceStoreTests.swift
git commit -m "feat(platform): detect on addProject; add rescanPlatform + backfillPlatformDetection"
```

---

## Task 4: Startup backfill wiring

**Files:**
- Modify: `Sources/Helm/AppState.swift`

No new HelmCoreTests here — `AppState` has no existing unit test harness (it's the app-target coordinator; other startup wiring like `loadKGStatuses()`/`refreshAllDashboard()` isn't unit tested either). This task is build-verified, then confirmed manually in Task 7.

- [ ] **Step 1: Add the backfill call**

In `Sources/Helm/AppState.swift`, inside `func bootstrap() async`, the method currently starts with:

```swift
    func bootstrap() async {
        if remoteServer == nil { remoteServer = RemoteServer(app: self) }
```

Change to:

```swift
    func bootstrap() async {
        workspace.backfillPlatformDetection()
        if remoteServer == nil { remoteServer = RemoteServer(app: self) }
```

- [ ] **Step 2: Build**

Run: `swift build`
Expected: builds cleanly, no errors.

- [ ] **Step 3: Commit**

```bash
git add Sources/Helm/AppState.swift
git commit -m "feat(platform): backfill platform detection at startup"
```

---

## Task 5: `ProjectDetailView` — header badges + rescan button

**Files:**
- Modify: `Sources/Helm/Views/ProjectDetailView.swift:59-90` (the `header` computed property)

No HelmCoreTests here (pure SwiftUI in the `Helm` app target, which has no test target — consistent with how the existing git-branch pill isn't unit tested either). Build-verified, then confirmed manually in Task 7.

- [ ] **Step 1: Edit the header**

Replace the current `header` implementation:

```swift
    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(project.name).font(.title2.bold()).foregroundStyle(Theme.textPrimary)
                    Button { showEditProject = true } label: {
                        Image(systemName: "pencil")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.textTertiary)
                    .help("Edit project")
                }
                if let description = project.description, !description.isEmpty {
                    Text(description)
                        .font(.callout).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(project.path)
                    .font(.caption).foregroundStyle(Theme.textTertiary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if let git = app.gitStatuses[project.id], git.isRepository {
                Label(git.branch ?? "—", systemImage: "arrow.triangle.branch")
                    .font(.caption.weight(.medium)).foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Capsule().fill(Theme.surfaceHover))
                    .overlay(Capsule().stroke(Theme.stroke))
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }
```

with:

```swift
    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(project.name).font(.title2.bold()).foregroundStyle(Theme.textPrimary)
                    Button { showEditProject = true } label: {
                        Image(systemName: "pencil")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.textTertiary)
                    .help("Edit project")
                    Button { app.workspace.rescanPlatform(id: project.id) } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.textTertiary)
                    .help("Rescan Android/iOS platform detection")
                }
                if let description = project.description, !description.isEmpty {
                    Text(description)
                        .font(.callout).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(project.path)
                    .font(.caption).foregroundStyle(Theme.textTertiary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if let platforms = project.detectedPlatforms, !platforms.isEmpty {
                HStack(spacing: 6) {
                    ForEach(platforms.sorted(by: { $0.rawValue < $1.rawValue }), id: \.self) { platform in
                        Label(platform.displayName, systemImage: platform.symbolName)
                            .font(.caption.weight(.medium)).foregroundStyle(Theme.textSecondary)
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(Capsule().fill(Theme.surfaceHover))
                            .overlay(Capsule().stroke(Theme.stroke))
                    }
                }
            }
            if let git = app.gitStatuses[project.id], git.isRepository {
                Label(git.branch ?? "—", systemImage: "arrow.triangle.branch")
                    .font(.caption.weight(.medium)).foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Capsule().fill(Theme.surfaceHover))
                    .overlay(Capsule().stroke(Theme.stroke))
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }
```

- [ ] **Step 2: Build**

Run: `swift build`
Expected: builds cleanly.

- [ ] **Step 3: Commit**

```bash
git add Sources/Helm/Views/ProjectDetailView.swift
git commit -m "feat(platform): header platform badges + rescan button"
```

---

## Task 6: `SidebarView` — project row glyphs

**Files:**
- Modify: `Sources/Helm/Views/SidebarView.swift:131-163` (the `projectRow(_:)` function)

- [ ] **Step 1: Edit the row**

Replace:

```swift
    private func projectRow(_ project: Project) -> some View {
        let selected = app.selection == .project(project.id)
        let live = app.sessions.runningSessions(forProject: project.id).filter { $0.state == .running }.count
        return Button {
            app.select(project: project)
        } label: {
            HStack(spacing: 8) {
                statusDot(project).frame(width: 14)
                Text(project.name).lineLimit(1)
                    .foregroundStyle(project.exists ? Theme.textPrimary : Theme.danger)
                Spacer(minLength: 4)
                if live > 0 {
                    Text("\(live)").font(.caption2.monospacedDigit().bold())
                        .pill(Theme.running)
                }
            }
```

with:

```swift
    private func projectRow(_ project: Project) -> some View {
        let selected = app.selection == .project(project.id)
        let live = app.sessions.runningSessions(forProject: project.id).filter { $0.state == .running }.count
        return Button {
            app.select(project: project)
        } label: {
            HStack(spacing: 8) {
                statusDot(project).frame(width: 14)
                Text(project.name).lineLimit(1)
                    .foregroundStyle(project.exists ? Theme.textPrimary : Theme.danger)
                if let platforms = project.detectedPlatforms, !platforms.isEmpty {
                    HStack(spacing: 3) {
                        ForEach(platforms.sorted(by: { $0.rawValue < $1.rawValue }), id: \.self) { platform in
                            Image(systemName: platform.symbolName)
                                .font(.system(size: 9))
                                .foregroundStyle(Theme.textTertiary)
                        }
                    }
                }
                Spacer(minLength: 4)
                if live > 0 {
                    Text("\(live)").font(.caption2.monospacedDigit().bold())
                        .pill(Theme.running)
                }
            }
```

(the rest of the function — `.font(.callout)` through the closing `.contextMenu { ... }` — is unchanged)

- [ ] **Step 2: Build**

Run: `swift build`
Expected: builds cleanly.

- [ ] **Step 3: Commit**

```bash
git add Sources/Helm/Views/SidebarView.swift
git commit -m "feat(platform): sidebar row platform glyphs"
```

---

## Task 7: Full verification + manual smoke test

**Files:** none (verification only)

- [ ] **Step 1: Run the full test suite**

Run: `swift test`
Expected: PASS, 302 tests (286 baseline + 3 Task 1 + 8 Task 2 + 5 Task 3), 0 failures.

- [ ] **Step 2: Build the app bundle**

Run: `./scripts/bundle.sh release`
Expected: succeeds, produces `Helm.app`.

- [ ] **Step 3: Create scratch fixture directories for manual testing**

```bash
mkdir -p /tmp/helm-manual-android/app/src/main
touch /tmp/helm-manual-android/settings.gradle /tmp/helm-manual-android/build.gradle
touch /tmp/helm-manual-android/app/src/main/AndroidManifest.xml

mkdir -p /tmp/helm-manual-ios/App.xcodeproj
mkdir -p /tmp/helm-manual-rn/android /tmp/helm-manual-rn/ios/App.xcworkspace
touch /tmp/helm-manual-rn/android/settings.gradle /tmp/helm-manual-rn/android/build.gradle
```

- [ ] **Step 4: Manual verification**

```bash
open Helm.app
```

In the app:
1. Add a new project pointing at `/tmp/helm-manual-android` → confirm the sidebar shows a small phone glyph next to the name, and the project detail header shows an "Android" pill.
2. Add a new project pointing at `/tmp/helm-manual-ios` → confirm an  Apple-logo glyph in the sidebar and an "iOS" pill in the header.
3. Add a new project pointing at `/tmp/helm-manual-rn` → confirm **both** glyphs/pills appear.
4. On the Android project, click the new rescan (⟳) button next to the pencil icon in the header — confirm it doesn't change anything (still Android-only) and doesn't crash.
5. Quit and relaunch Helm.app — confirm all three projects still show their badges (persisted + backfill path both exercised, since these projects were added *after* the feature shipped, this mainly confirms persistence; trust Task 3's `testBackfillPlatformDetectionFillsNeverScannedProjects` for the backfill-of-legacy-projects path itself).

- [ ] **Step 5: Clean up scratch fixtures**

```bash
rm -rf /tmp/helm-manual-android /tmp/helm-manual-ios /tmp/helm-manual-rn
```

(Remove the three scratch projects from Helm's sidebar too, via "Remove from Space" in the context menu, since they point at directories that no longer exist.)

- [ ] **Step 6: Final commit (if any cleanup edits were needed)**

Only if Steps 1-4 surfaced something to fix — otherwise this task has no code changes to commit.
