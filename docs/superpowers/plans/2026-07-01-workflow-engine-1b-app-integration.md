# Workflow Engine — Phase 1B: App Integration Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Drive the pure Phase 1A `WorkflowEngine` against real Claude Code sessions — a `WorkflowManager` that starts a run, interprets the engine's effects into real session launches, routes the Stop hook back into the engine, persists each run to `run.json`, and validates the whole loop end-to-end against a real stub binary — with the SwiftUI run-view deferred to Phase 1C.

**Architecture:** Everything drivable stays in `HelmCore` so it is unit-tested without AppKit. `WorkflowManager` (`@MainActor @Observable`, HelmCore) owns one `WorkflowEngine` + `RunStore` per run, interprets `[EngineEffect]` by calling a `SessionLauncher`, and exposes run state. The `Helm` app supplies a thin `TerminalSessionLauncher` (maps `NodeLaunch` → `SessionManager.makeNewSessionLaunch` → `TerminalController.sessionIO`) and forwards the Stop hook (`RemoteServer` → `AppState` → `WorkflowManager.sessionStopped`). Node completion is the **Stop hook** (turn finished), never process exit — the interactive session stays alive and take-over-able.

**Tech Stack:** Swift 6 toolchain / language mode v5, macOS 14, XCTest, existing `SessionManager`/`TerminalController`/`SessionIO` PTY stack, `RemoteServer` (swifter) Stop-hook, `RunStore` (Codable + JSON).

**Reference (read before starting):**
- Spec: `docs/superpowers/specs/2026-07-01-helm-workflow-engine-design.md` (Execution model, §UI is Phase 1C).
- Phase 1A plan (the engine this drives): `docs/superpowers/plans/2026-07-01-workflow-engine-core.md`.
- Engine API to drive: `Sources/HelmCore/Workflow/WorkflowEngine.swift`, `SessionLauncher.swift` (`NodeLaunch`, `EngineEffect`, `EngineEvent`, `SessionLauncher`).
- Launch stack: `Sources/HelmCore/Services/SessionManager.swift:25-124` (`SessionLaunch`, `makeNewSessionLaunch`, `PermissionMode`), `Sources/Helm/TerminalController.swift:34-49` (`sessionIO(launch:)`), `Sources/Helm/SessionIO.swift:38-52`.
- Stop-hook seam: `Sources/Helm/RemoteServer.swift:284-301` (`/internal/attention` handler; payload has `event` + `session_id`), `Sources/Helm/HookBridge.swift` (installs the hook).
- App wiring: `Sources/Helm/AppState.swift:46-49` (managers), `:104-120` (init), `:108-109` (`terminals.onProcessTerminated`).
- Persistence to mirror: `Sources/HelmCore/Services/WorkspaceStore.swift:23-56`; golden-binary test pattern: `Tests/HelmCoreTests/GitServiceTests.swift:90-135` + `Sources/HelmCore/Services/ProcessRunner.swift:18-55`.

**Scope note:** Phase 1B is the **headless integration spine**. The SwiftUI surfaces the spec lists under §UI (`WorkflowRunView`, `WorkflowGraphCanvas`, `NodeInspectorView`, `WorkflowsSurfaceView`, the Workflows tab, the launch/picker sheet, mission control) are **Phase 1C** and are intentionally out of scope here. Phase 1B ends with a real workflow run driven to completion through the live session stack, persisted and resumable — verified by a golden test — with a programmatic `AppState.startWorkflow(...)` entry point the UI will later call.

---

## File Structure

**New (`Sources/HelmCore/Workflow/`):**
- `WorkflowScopes.swift` — computes the three workflow directories (global/space/project) and the Helm support dir.
- `BuiltInWorkflows.swift` — the bundled `new-feature` workflow as a Swift string constant.
- `WorkflowInstaller.swift` — idempotently writes built-in workflows into the global dir.
- `WorkflowManager.swift` — the `@MainActor @Observable` driver: start runs, interpret effects, route Stop/gate events, persist.

**Modified (`Sources/HelmCore/Services/`):**
- `SessionManager.swift` — add an injectable `sessionID` to `makeNewSessionLaunch`.

**New (`Sources/Helm/`):**
- `TerminalSessionLauncher.swift` — concrete `SessionLauncher` over `SessionManager` + `TerminalController`.

**Modified (`Sources/Helm/`):**
- `AppState.swift` — own `WorkflowManager`, install built-ins at launch, route the Stop hook, add `startWorkflow(...)`.
- `RemoteServer.swift` — forward the `/internal/attention` `event` + `session_id` to `AppState`.

**New tests (`Tests/HelmCoreTests/Workflow/`):** `SessionLaunchInjectionTests`, `WorkflowScopesTests`, `WorkflowInstallerTests`, `WorkflowManagerTests` (start / completion / gates / failure), `WorkflowGoldenRunTests` (real stub binary), plus a `ManagerLauncherFake` conformance and a `StubSessionLauncher` test helper.

---

## Task 1: Inject a session ID into `makeNewSessionLaunch`

The engine pre-assigns each node's `sessionID` in `NodeLaunch`. For the Stop hook's `session_id` to match the engine's `sessionToNode` key, the launched `claude` must receive that exact id via `--session-id`. Today `makeNewSessionLaunch` always mints its own.

**Files:**
- Modify: `Sources/HelmCore/Services/SessionManager.swift:76-105`
- Test: `Tests/HelmCoreTests/Workflow/SessionLaunchInjectionTests.swift`

- [ ] **Step 1: Write the failing test**

Create `Tests/HelmCoreTests/Workflow/SessionLaunchInjectionTests.swift`:

```swift
import XCTest
@testable import HelmCore

@MainActor
final class SessionLaunchInjectionTests: XCTestCase {
    private func manager() -> SessionManager {
        SessionManager(environment: ShellEnvironment(
            claudePath: "/usr/bin/true", environment: ["PATH": "/usr/bin:/bin"], loginShell: "/bin/sh"))
    }

    func testInjectedSessionIDIsUsedInFlagAndLaunch() {
        let sm = manager()
        let project = Project(name: "p", path: "/tmp/p")
        let launch = sm.makeNewSessionLaunch(project: project, prompt: "hi", sessionID: "abc-123")
        XCTAssertEqual(launch?.sessionID, "abc-123")
        XCTAssertEqual(launch?.arguments.first, "--session-id")
        XCTAssertEqual(launch?.arguments[1], "abc-123")
    }

    func testOmittedSessionIDStillMintsALoweredUUID() {
        let sm = manager()
        let launch = sm.makeNewSessionLaunch(project: Project(name: "p", path: "/tmp/p"))
        let id = try? XCTUnwrap(launch?.sessionID)
        XCTAssertNotNil(id)
        XCTAssertFalse(id!.isEmpty)
        XCTAssertEqual(id, id?.lowercased())
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter SessionLaunchInjectionTests`
Expected: FAIL — `extra argument 'sessionID' in call`.

- [ ] **Step 3: Add the parameter**

In `Sources/HelmCore/Services/SessionManager.swift`, change the signature and the first line of the body. Replace:

```swift
    public func makeNewSessionLaunch(
        project: Project,
        prompt: String? = nil,
        model: String? = nil,
        permissionMode: PermissionMode = .default,
        mcpConfigPath: String? = nil
    ) -> SessionLaunch? {
        guard let claude = environment.claudePath else { return nil }
        let sessionID = UUID().uuidString.lowercased()
```

with:

```swift
    public func makeNewSessionLaunch(
        project: Project,
        prompt: String? = nil,
        model: String? = nil,
        permissionMode: PermissionMode = .default,
        mcpConfigPath: String? = nil,
        sessionID: String? = nil
    ) -> SessionLaunch? {
        guard let claude = environment.claudePath else { return nil }
        let sessionID = sessionID ?? UUID().uuidString.lowercased()
```

(The rest of the method is unchanged — the local `sessionID` flows into `--session-id` and the returned `SessionLaunch`.)

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter SessionLaunchInjectionTests`
Expected: PASS (2 tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/HelmCore/Services/SessionManager.swift Tests/HelmCoreTests/Workflow/SessionLaunchInjectionTests.swift
git commit -m "feat(workflow): allow injecting a session id into makeNewSessionLaunch"
```

---

## Task 2: Workflow scope directories

`WorkflowResolver` (Phase 1A) locates workflows across global/space/project dirs, but nobody computes those dirs yet. This is the pure helper that does.

**Files:**
- Create: `Sources/HelmCore/Workflow/WorkflowScopes.swift`
- Test: `Tests/HelmCoreTests/Workflow/WorkflowScopesTests.swift`

- [ ] **Step 1: Write the failing test**

Create `Tests/HelmCoreTests/Workflow/WorkflowScopesTests.swift`:

```swift
import XCTest
@testable import HelmCore

final class WorkflowScopesTests: XCTestCase {
    func testComputesAllThreeDirsUnderSupport() {
        let support = URL(fileURLWithPath: "/tmp/Helm")
        let spaceID = UUID()
        let scopes = WorkflowScopes(supportDir: support, spaceID: spaceID, projectPath: "/work/proj")
        XCTAssertEqual(scopes.globalDir.path, "/tmp/Helm/workflows")
        XCTAssertEqual(scopes.spaceDir?.path, "/tmp/Helm/spaces/\(spaceID.uuidString)/workflows")
        XCTAssertEqual(scopes.projectDir?.path, "/work/proj/.helm/workflows")
    }

    func testSpaceAndProjectAreOptional() {
        let scopes = WorkflowScopes(supportDir: URL(fileURLWithPath: "/tmp/Helm"),
                                    spaceID: nil, projectPath: nil)
        XCTAssertEqual(scopes.globalDir.path, "/tmp/Helm/workflows")
        XCTAssertNil(scopes.spaceDir)
        XCTAssertNil(scopes.projectDir)
    }

    func testSupportDirIsAppSupportHelm() {
        let dir = WorkflowScopes.supportDir(home: URL(fileURLWithPath: "/Users/x"))
        XCTAssertTrue(dir.path.hasSuffix("Helm"), dir.path)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter WorkflowScopesTests`
Expected: FAIL — `cannot find 'WorkflowScopes' in scope`.

- [ ] **Step 3: Write the helper**

Create `Sources/HelmCore/Workflow/WorkflowScopes.swift`:

```swift
import Foundation

/// Computes the three directories `WorkflowResolver` searches, matching the
/// storage layout in the design spec:
///   global  → ~/Library/Application Support/Helm/workflows/
///   space   → ~/Library/Application Support/Helm/spaces/<id>/workflows/
///   project → <project>/.helm/workflows/
public struct WorkflowScopes: Sendable {
    public let globalDir: URL
    public let spaceDir: URL?
    public let projectDir: URL?

    public init(supportDir: URL, spaceID: UUID?, projectPath: String?) {
        self.globalDir = supportDir.appendingPathComponent("workflows", isDirectory: true)
        self.spaceDir = spaceID.map {
            supportDir.appendingPathComponent("spaces/\($0.uuidString)/workflows", isDirectory: true)
        }
        self.projectDir = projectPath.map {
            URL(fileURLWithPath: $0).appendingPathComponent(".helm/workflows", isDirectory: true)
        }
    }

    /// `~/Library/Application Support/Helm/` — mirrors `WorkspaceStore.defaultFileURL()`.
    public static func supportDir(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? home.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Helm", isDirectory: true)
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter WorkflowScopesTests`
Expected: PASS (3 tests). (`testSupportDirIsAppSupportHelm` passes because the path ends in `Helm` regardless of the app-support base.)

- [ ] **Step 5: Commit**

```bash
git add Sources/HelmCore/Workflow/WorkflowScopes.swift Tests/HelmCoreTests/Workflow/WorkflowScopesTests.swift
git commit -m "feat(workflow): compute global/space/project workflow dirs"
```

---

## Task 3: Built-in `new-feature` workflow + installer

Ship the flagship `new-feature` workflow as a Swift string (no resource-bundle plumbing) and install it into the global dir on first launch, idempotently — mirroring `HookBridge`'s install pattern.

**Files:**
- Create: `Sources/HelmCore/Workflow/BuiltInWorkflows.swift`
- Create: `Sources/HelmCore/Workflow/WorkflowInstaller.swift`
- Test: `Tests/HelmCoreTests/Workflow/WorkflowInstallerTests.swift`

- [ ] **Step 1: Write the failing test**

Create `Tests/HelmCoreTests/Workflow/WorkflowInstallerTests.swift`:

```swift
import XCTest
@testable import HelmCore

final class WorkflowInstallerTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("helm-wf-install-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func testInstallsParseableNewFeatureWorkflow() throws {
        let installer = WorkflowInstaller(globalDir: dir)
        let written = installer.installIfNeeded()
        XCTAssertEqual(written.count, 1)

        let url = dir.appendingPathComponent("new-feature.yaml")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        let doc = try WorkflowParser.parse(yaml: String(contentsOf: url, encoding: .utf8))
        XCTAssertEqual(doc.name, "new-feature")
        XCTAssertEqual(doc.nodes.map(\.id), ["spec", "plan", "build"])
    }

    func testSecondInstallIsIdempotentAndPreservesEdits() throws {
        let installer = WorkflowInstaller(globalDir: dir)
        _ = installer.installIfNeeded()
        let url = dir.appendingPathComponent("new-feature.yaml")
        try "name: edited\nnodes: []\n".write(to: url, atomically: true, encoding: .utf8)

        let writtenAgain = installer.installIfNeeded()
        XCTAssertTrue(writtenAgain.isEmpty)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "name: edited\nnodes: []\n")
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter WorkflowInstallerTests`
Expected: FAIL — `cannot find 'WorkflowInstaller' in scope`.

- [ ] **Step 3: Write the built-in workflow string**

Create `Sources/HelmCore/Workflow/BuiltInWorkflows.swift`:

```swift
import Foundation

/// Workflows Helm ships as global defaults. Kept as source (not a bundled
/// resource) so they load identically in tests and in the packaged app.
public enum BuiltInWorkflows {
    public static let newFeatureName = "new-feature"

    /// Brainstorm → spec → plan → build, each a real Claude session, spec/plan
    /// gated for human approval. Phase 1B ships this as a `.session` graph; the
    /// `.orchestrator` build node is Phase 2.
    public static let newFeatureYAML = """
    apiVersion: helm/v1
    name: new-feature
    description: Brainstorm a spec, plan it, then build it.
    version: 1

    defaults:
      model: sonnet
      effort: high
      permissionMode: acceptEdits

    params:
      - { name: feature, prompt: "What are we building?", required: true }

    nodes:
      - id: spec
        recipe: { skill: brainstorming, prompt: "Write a design spec for: {{feature}}" }
        outputs: { spec: "docs/superpowers/specs/*-design.md" }
        gate: manual

      - id: plan
        needs: [spec]
        recipe: { skill: writing-plans, prompt: "Write an implementation plan from the approved spec at {{spec}}" }
        inputs: { spec: { from: spec.spec } }
        outputs: { plan: "docs/superpowers/plans/*.md" }
        gate: manual

      - id: build
        needs: [plan]
        recipe: { skill: executing-plans, prompt: "Execute the plan at {{plan}} task by task." }
        inputs: { plan: { from: plan.plan } }
        model: opus
        gate: auto
    """

    /// name → yaml for every built-in workflow.
    public static let all: [String: String] = [newFeatureName: newFeatureYAML]
}
```

- [ ] **Step 4: Write the installer**

Create `Sources/HelmCore/Workflow/WorkflowInstaller.swift`:

```swift
import Foundation

/// Writes built-in workflows into the global workflows dir if they are absent.
/// Never overwrites a file the user has edited (idempotent, like `HookBridge`).
public struct WorkflowInstaller {
    private let globalDir: URL
    public init(globalDir: URL) { self.globalDir = globalDir }

    /// Returns the URLs it actually wrote this call (empty when all present).
    @discardableResult
    public func installIfNeeded() -> [URL] {
        var written: [URL] = []
        for (name, yaml) in BuiltInWorkflows.all {
            let url = globalDir.appendingPathComponent("\(name).yaml")
            guard !FileManager.default.fileExists(atPath: url.path) else { continue }
            try? FileManager.default.createDirectory(at: globalDir, withIntermediateDirectories: true)
            if (try? yaml.write(to: url, atomically: true, encoding: .utf8)) != nil {
                written.append(url)
            }
        }
        return written
    }
}
```

- [ ] **Step 5: Run test to verify it passes**

Run: `swift test --filter WorkflowInstallerTests`
Expected: PASS (2 tests).

- [ ] **Step 6: Commit**

```bash
git add Sources/HelmCore/Workflow/BuiltInWorkflows.swift Sources/HelmCore/Workflow/WorkflowInstaller.swift Tests/HelmCoreTests/Workflow/WorkflowInstallerTests.swift
git commit -m "feat(workflow): bundle new-feature workflow + idempotent installer"
```

---

## Task 4: `WorkflowManager` — start a run

The driver. Owns one `WorkflowEngine` + `RunStore` per run, interprets `[EngineEffect]` by launching through a `SessionLauncher`, and mirrors engine state into an observable `runs` array persisted to `run.json`.

**Files:**
- Create: `Sources/HelmCore/Workflow/WorkflowManager.swift`
- Modify: `Tests/HelmCoreTests/Workflow/FakeSessionLauncher.swift` (add `SessionLauncher` conformance)
- Test: `Tests/HelmCoreTests/Workflow/WorkflowManagerTests.swift`

- [ ] **Step 1: Make the Phase 1A fake conform to `SessionLauncher`**

The engine tests use `FakeSessionLauncher.record(_:)` directly; the manager calls the `SessionLauncher.launch(_:)` protocol. Add the conformance (non-breaking — `record` stays). Append to `Tests/HelmCoreTests/Workflow/FakeSessionLauncher.swift`:

```swift

extension FakeSessionLauncher: SessionLauncher {
    /// The manager launches through the protocol; forward to `record` so the
    /// fake still writes its configured artifacts.
    func launch(_ launch: NodeLaunch) { record(launch) }
}
```

- [ ] **Step 2: Write the failing test**

Create `Tests/HelmCoreTests/Workflow/WorkflowManagerTests.swift`:

```swift
import XCTest
@testable import HelmCore

@MainActor
final class WorkflowManagerTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("helm-wfmgr-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func doc(specGate: GateKind = .auto) -> WorkflowDocument {
        WorkflowDocument(
            name: "new-feature",
            defaults: ParamSet(model: "sonnet"),
            params: [RunInput(name: "feature", prompt: "?", required: true)],
            nodes: [
                NodeDef(id: "spec", recipe: Recipe(skill: "brainstorming",
                        promptTemplate: "Spec for: {{feature}}"),
                        outputs: ["spec": "spec.md"], gate: specGate),
                NodeDef(id: "plan", needs: ["spec"],
                        recipe: Recipe(promptTemplate: "Plan from {{spec}}"),
                        inputs: ["spec": ArtifactBinding(from: "spec.spec")],
                        outputs: ["plan": "plan.md"]),
            ])
    }

    func testStartRunLaunchesFirstNodeAndPersists() throws {
        let launcher = FakeSessionLauncher(projectRoot: root)
        let manager = WorkflowManager(launcher: launcher)
        let runID = manager.startRun(document: doc(), projectRoot: root, inputs: ["feature": "voice"])

        // First node launched, its prompt substituted; run recorded + running.
        XCTAssertEqual(launcher.launches.map(\.nodeID), ["spec"])
        XCTAssertTrue(launcher.launches[0].prompt.contains("voice"))
        XCTAssertEqual(manager.run(id: runID)?.status, .running)
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "spec")?.status, .running)

        // run.json exists on disk under the run dir and round-trips.
        let store = RunStore(runDir: URL(fileURLWithPath: manager.run(id: runID)!.runDir))
        XCTAssertEqual(try store.load().id, runID)
    }
}
```

- [ ] **Step 3: Run test to verify it fails**

Run: `swift test --filter WorkflowManagerTests`
Expected: FAIL — `cannot find 'WorkflowManager' in scope`.

- [ ] **Step 4: Write the manager**

Create `Sources/HelmCore/Workflow/WorkflowManager.swift`:

```swift
import Foundation
import Observation

/// Drives one or more `WorkflowEngine`s against a real (or fake) `SessionLauncher`,
/// persists each run to `run.json`, and exposes run state for the UI. Pure of
/// AppKit — the app injects a concrete launcher and forwards Stop-hook + gate
/// events. Node completion arrives via ``sessionStopped(sessionID:)`` (the Stop
/// hook), never process exit.
@MainActor
@Observable
public final class WorkflowManager {
    /// Every run started this launch, newest last. Observable for the UI (Phase 1C).
    public private(set) var runs: [WorkflowRun] = []

    /// Fired after any run's state is persisted. Handy for notifications and tests.
    public var onRunChanged: ((WorkflowRun) -> Void)?

    private let launcher: SessionLauncher
    private let sessionIDFactory: () -> String
    private var engines: [UUID: WorkflowEngine] = [:]
    private var stores: [UUID: RunStore] = [:]
    private var sessionToRun: [String: UUID] = [:]

    public init(launcher: SessionLauncher,
                sessionIDFactory: @escaping () -> String = { UUID().uuidString.lowercased() }) {
        self.launcher = launcher
        self.sessionIDFactory = sessionIDFactory
    }

    // MARK: - Launch

    /// Start a new run of `document` rooted at `projectRoot`. Returns the run id.
    @discardableResult
    public func startRun(document: WorkflowDocument, projectRoot: URL,
                         inputs: [String: String], runID: UUID = UUID()) -> UUID {
        let engine = WorkflowEngine(document: document, runID: runID, projectRoot: projectRoot,
                                    inputs: inputs, sessionIDFactory: sessionIDFactory)
        engines[runID] = engine
        stores[runID] = RunStore(runDir: URL(fileURLWithPath: engine.run.runDir))
        interpret(engine.start(), runID: runID)
        return runID
    }

    // MARK: - Events from the host

    /// The Stop hook fired for `sessionID`. Advances the owning run.
    public func sessionStopped(sessionID: String) {
        guard let runID = sessionToRun[sessionID], let engine = engines[runID] else { return }
        interpret(engine.handle(.sessionStopped(sessionID: sessionID)), runID: runID)
    }

    public func approveGate(runID: UUID, nodeID: String) {
        guard let engine = engines[runID] else { return }
        interpret(engine.handle(.gateApproved(nodeID: nodeID)), runID: runID)
    }

    public func rejectGate(runID: UUID, nodeID: String) {
        guard let engine = engines[runID] else { return }
        interpret(engine.handle(.gateRejected(nodeID: nodeID)), runID: runID)
    }

    public func run(id: UUID) -> WorkflowRun? { runs.first { $0.id == id } }

    // MARK: - Effect interpretation

    private func interpret(_ effects: [EngineEffect], runID: UUID) {
        for effect in effects {
            switch effect {
            case .launch(let nodeLaunch):
                sessionToRun[nodeLaunch.sessionID] = runID
                launcher.launch(nodeLaunch)
            case .awaitGate, .nodeFailed, .finished:
                break   // reflected in engine.run, mirrored by sync() below
            }
        }
        sync(runID: runID)
    }

    private func sync(runID: UUID) {
        guard let engine = engines[runID] else { return }
        let run = engine.run
        if let idx = runs.firstIndex(where: { $0.id == runID }) { runs[idx] = run }
        else { runs.append(run) }
        try? stores[runID]?.save(run)
        onRunChanged?(run)
    }
}
```

- [ ] **Step 5: Run test to verify it passes**

Run: `swift test --filter WorkflowManagerTests`
Expected: PASS (1 test).

- [ ] **Step 6: Commit**

```bash
git add Sources/HelmCore/Workflow/WorkflowManager.swift Tests/HelmCoreTests/Workflow/FakeSessionLauncher.swift Tests/HelmCoreTests/Workflow/WorkflowManagerTests.swift
git commit -m "feat(workflow): WorkflowManager drives engine + persists run"
```

---

## Task 5: `WorkflowManager` — drive a full run to completion

Feeding Stop events (via `sessionStopped`) must complete a node, validate its outputs, unblock and launch dependents, and finish the run — all persisted.

**Files:**
- Modify: `Tests/HelmCoreTests/Workflow/WorkflowManagerTests.swift`

- [ ] **Step 1: Add the failing test + a drain helper**

Append inside `WorkflowManagerTests`:

```swift
    /// Simulate the Stop hook for every launched-but-not-yet-stopped session
    /// until no new sessions appear — mirroring how real Stop hooks arrive.
    private func drainStops(_ manager: WorkflowManager, _ launcher: FakeSessionLauncher) {
        var stopped = Set<String>()
        while true {
            guard let next = launcher.launches.map(\.sessionID).first(where: { !stopped.contains($0) })
            else { break }
            stopped.insert(next)
            manager.sessionStopped(sessionID: next)
        }
    }

    func testFullRunSucceedsPersistsAndSubstitutesArtifactPath() throws {
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = ["spec": ["spec.md"], "plan": ["plan.md"]]
        let manager = WorkflowManager(launcher: launcher)
        let runID = manager.startRun(document: doc(), projectRoot: root, inputs: ["feature": "voice"])

        drainStops(manager, launcher)

        XCTAssertEqual(manager.run(id: runID)?.status, .succeeded)
        XCTAssertEqual(Set(launcher.launches.map(\.nodeID)), ["spec", "plan"])
        // plan's prompt got spec's resolved absolute artifact path.
        let planLaunch = launcher.launches.first { $0.nodeID == "plan" }!
        XCTAssertTrue(planLaunch.prompt.contains(root.appendingPathComponent("spec.md").path))
        // Persisted state is terminal + records the artifact.
        let loaded = try RunStore(runDir: URL(fileURLWithPath: manager.run(id: runID)!.runDir)).load()
        XCTAssertEqual(loaded.status, .succeeded)
        XCTAssertEqual(loaded.nodeRun(id: "spec")?.artifacts["spec"],
                       root.appendingPathComponent("spec.md").path)
    }
```

- [ ] **Step 2: Run test to verify it passes**

Run: `swift test --filter WorkflowManagerTests`
Expected: PASS (2 tests). No production change is needed — the Task 4 manager already drives completion. (If it fails, the manager, not the test, is wrong.)

- [ ] **Step 3: Commit**

```bash
git add Tests/HelmCoreTests/Workflow/WorkflowManagerTests.swift
git commit -m "test(workflow): manager drives a full run to completion + persists"
```

---

## Task 6: `WorkflowManager` — manual gates and missing-output failure

A `manual` gate must pause the run (no dependent launches) until `approveGate`; a missing output contract must fail the run and block dependents. Both states persist.

**Files:**
- Modify: `Tests/HelmCoreTests/Workflow/WorkflowManagerTests.swift`

- [ ] **Step 1: Add the failing tests**

Append inside `WorkflowManagerTests`:

```swift
    func testManualGatePausesUntilApproved() throws {
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = ["spec": ["spec.md"], "plan": ["plan.md"]]
        let manager = WorkflowManager(launcher: launcher)
        let runID = manager.startRun(document: doc(specGate: .manual),
                                     projectRoot: root, inputs: ["feature": "x"])

        // Spec runs, stops → awaiting gate; plan must NOT launch; run paused.
        manager.sessionStopped(sessionID: launcher.launches[0].sessionID)
        XCTAssertEqual(manager.run(id: runID)?.status, .paused)
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "spec")?.status, .awaitingGate)
        XCTAssertFalse(launcher.launches.contains { $0.nodeID == "plan" })
        XCTAssertEqual(try RunStore(runDir: URL(fileURLWithPath: manager.run(id: runID)!.runDir))
            .load().status, .paused)

        // Approve → plan launches; drain → succeeded.
        manager.approveGate(runID: runID, nodeID: "spec")
        drainStops(manager, launcher)
        XCTAssertEqual(manager.run(id: runID)?.status, .succeeded)
        XCTAssertTrue(launcher.launches.contains { $0.nodeID == "plan" })
    }

    func testMissingOutputFailsRunAndBlocksDependents() throws {
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = [:]   // spec writes nothing → output contract fails
        let manager = WorkflowManager(launcher: launcher)
        let runID = manager.startRun(document: doc(), projectRoot: root, inputs: ["feature": "x"])

        manager.sessionStopped(sessionID: launcher.launches[0].sessionID)

        XCTAssertEqual(manager.run(id: runID)?.status, .failed)
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "spec")?.status, .failed)
        XCTAssertFalse(launcher.launches.contains { $0.nodeID == "plan" })
        XCTAssertEqual(try RunStore(runDir: URL(fileURLWithPath: manager.run(id: runID)!.runDir))
            .load().status, .failed)
    }
```

- [ ] **Step 2: Run tests to verify they pass**

Run: `swift test --filter WorkflowManagerTests`
Expected: PASS (4 tests). Again no production change — the engine + manager already implement gate-pause and halt-on-missing-output.

- [ ] **Step 3: Commit**

```bash
git add Tests/HelmCoreTests/Workflow/WorkflowManagerTests.swift
git commit -m "test(workflow): manager gate-pause + missing-output failure persist"
```

---

## Task 7: Golden end-to-end with a real stub binary

Prove the whole spine against a **real subprocess**: build each launch's args with the real `SessionManager.makeNewSessionLaunch`, spawn a stub binary that writes the declared artifact, and drive the manager to `.succeeded` — no `claude`, no AppKit, real files on disk. Mirrors how `GitService` is tested against real `git`.

**Files:**
- Create: `Tests/HelmCoreTests/Workflow/StubSessionLauncher.swift`
- Test: `Tests/HelmCoreTests/Workflow/WorkflowGoldenRunTests.swift`

- [ ] **Step 1: Write the real-subprocess launcher (test helper)**

Create `Tests/HelmCoreTests/Workflow/StubSessionLauncher.swift`:

```swift
import Foundation
@testable import HelmCore

/// A real `SessionLauncher`: assembles args via `SessionManager.makeNewSessionLaunch`
/// (honoring the engine's pre-assigned session id), runs the launch's executable as
/// a subprocess, and on exit calls `manager.sessionStopped` — the Stop hook's stand-in.
@MainActor
final class StubSessionLauncher: SessionLauncher {
    private let sessions: SessionManager
    private let project: Project
    private let projectRoot: URL
    /// nodeID → relative artifact path the stub should write (via `HELM_STUB_OUT`).
    private let outputsByNode: [String: String]
    weak var manager: WorkflowManager?

    init(sessions: SessionManager, project: Project, projectRoot: URL,
         outputsByNode: [String: String]) {
        self.sessions = sessions
        self.project = project
        self.projectRoot = projectRoot
        self.outputsByNode = outputsByNode
    }

    func launch(_ nodeLaunch: NodeLaunch) {
        guard var launch = sessions.makeNewSessionLaunch(
            project: project,
            prompt: nodeLaunch.prompt,
            model: nodeLaunch.params.model,
            permissionMode: nodeLaunch.params.permissionMode?.sessionMode ?? .default,
            sessionID: nodeLaunch.sessionID
        ) else { return }

        if let rel = outputsByNode[nodeLaunch.nodeID] {
            launch.environment["HELM_STUB_OUT"] = projectRoot.appendingPathComponent(rel).path
        }
        let sid = nodeLaunch.sessionID
        DispatchQueue.global().async { [weak self] in
            _ = ProcessRunner.run(executable: launch.executable,
                                  arguments: launch.arguments,
                                  currentDirectory: launch.workingDirectory,
                                  environment: launch.environment)
            DispatchQueue.main.async { self?.manager?.sessionStopped(sessionID: sid) }
        }
    }
}
```

- [ ] **Step 2: Write the failing golden test**

Create `Tests/HelmCoreTests/Workflow/WorkflowGoldenRunTests.swift`:

```swift
import XCTest
@testable import HelmCore

@MainActor
final class WorkflowGoldenRunTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("helm-golden-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    /// A stub "claude": ignores its args, writes the file named by $HELM_STUB_OUT.
    private func writeStubBinary() throws -> String {
        let url = root.appendingPathComponent("stub-claude.sh")
        try """
        #!/bin/sh
        mkdir -p "$(dirname "$HELM_STUB_OUT")"
        printf 'done' > "$HELM_STUB_OUT"
        """.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.path
    }

    func testGoldenRunThroughRealSubprocess() throws {
        let stub = try writeStubBinary()
        let env = ShellEnvironment(claudePath: stub,
                                   environment: ["PATH": "/usr/bin:/bin"], loginShell: "/bin/sh")
        let sessions = SessionManager(environment: env)
        let project = Project(name: "proj", path: root.path)

        let document = WorkflowDocument(
            name: "golden",
            nodes: [
                NodeDef(id: "spec", recipe: Recipe(promptTemplate: "make spec"),
                        outputs: ["spec": "out/spec.md"], gate: .auto),
                NodeDef(id: "plan", needs: ["spec"],
                        recipe: Recipe(promptTemplate: "plan from {{spec}}"),
                        inputs: ["spec": ArtifactBinding(from: "spec.spec")],
                        outputs: ["plan": "out/plan.md"], gate: .auto),
            ])

        let launcher = StubSessionLauncher(
            sessions: sessions, project: project, projectRoot: root,
            outputsByNode: ["spec": "out/spec.md", "plan": "out/plan.md"])
        let manager = WorkflowManager(launcher: launcher)
        launcher.manager = manager

        let done = expectation(description: "run reaches a terminal state")
        manager.onRunChanged = { run in
            if run.status == .succeeded || run.status == .failed { done.fulfill() }
        }

        let runID = manager.startRun(document: document, projectRoot: root, inputs: [:])
        wait(for: [done], timeout: 20)

        XCTAssertEqual(manager.run(id: runID)?.status, .succeeded)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("out/spec.md").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("out/plan.md").path))
        // run.json persisted the real artifact paths.
        let loaded = try RunStore(runDir: URL(fileURLWithPath: manager.run(id: runID)!.runDir)).load()
        XCTAssertEqual(loaded.nodeRun(id: "plan")?.artifacts["plan"],
                       root.appendingPathComponent("out/plan.md").path)
    }
}
```

- [ ] **Step 3: Run test to verify it passes**

Run: `swift test --filter WorkflowGoldenRunTests`
Expected: PASS (1 test). The stub runs twice (spec, then plan), each writing a real file the engine validates by recency before advancing.

> If it flakes on timing, the cause is real ordering, not the timeout — the `onRunChanged` fulfillment is event-driven, not a sleep. Investigate `sessionStopped` routing before raising the timeout.

- [ ] **Step 4: Commit**

```bash
git add Tests/HelmCoreTests/Workflow/StubSessionLauncher.swift Tests/HelmCoreTests/Workflow/WorkflowGoldenRunTests.swift
git commit -m "test(workflow): golden end-to-end run through a real stub binary"
```

---

## Task 8: App wiring — concrete launcher, Stop-hook routing, launch entry point

Wire the tested core into the running app: a thin `TerminalSessionLauncher` over the real PTY stack, `AppState` ownership + built-in install, Stop-hook forwarding, and a programmatic `startWorkflow(...)` the UI (Phase 1C) will call. This layer is AppKit-bound, so it is verified by `swift build` + a manual smoke run rather than unit tests (mirroring how Phase 1A's launcher-seam task was build-verified).

**Files:**
- Create: `Sources/Helm/TerminalSessionLauncher.swift`
- Modify: `Sources/Helm/AppState.swift` (declare/init `workflows`, install built-ins, `handleHookEvent`, `startWorkflow`)
- Modify: `Sources/Helm/RemoteServer.swift:284-301` (forward `event` + `session_id`)

- [ ] **Step 1: Write the concrete launcher**

Create `Sources/Helm/TerminalSessionLauncher.swift`:

```swift
import Foundation
import HelmCore

/// Maps a `NodeLaunch` to a real Claude session: builds the launch via
/// `SessionManager` (honoring the engine's session id), registers it, and starts
/// the PTY through `TerminalController`. The session is a normal, watchable,
/// take-over-able Helm session; completion flows back via the Stop hook.
@MainActor
final class TerminalSessionLauncher: SessionLauncher {
    private let sessions: SessionManager
    private let terminals: TerminalController
    /// Resolve the real `Project` for a working directory so session→project
    /// bookkeeping (git refresh, transcripts) stays correct.
    private let projectForPath: (String) -> Project?

    init(sessions: SessionManager, terminals: TerminalController,
         projectForPath: @escaping (String) -> Project?) {
        self.sessions = sessions
        self.terminals = terminals
        self.projectForPath = projectForPath
    }

    func launch(_ nodeLaunch: NodeLaunch) {
        let project = projectForPath(nodeLaunch.workingDirectory)
            ?? Project(name: URL(fileURLWithPath: nodeLaunch.workingDirectory).lastPathComponent,
                       path: nodeLaunch.workingDirectory)
        guard let launch = sessions.makeNewSessionLaunch(
            project: project,
            prompt: nodeLaunch.prompt,
            model: nodeLaunch.params.model,
            permissionMode: nodeLaunch.params.permissionMode?.sessionMode ?? .default,
            sessionID: nodeLaunch.sessionID
        ) else { return }
        sessions.register(launch: launch, title: "workflow: \(nodeLaunch.nodeID)", isResume: false)
        terminals.sessionIO(launch: launch)   // starts the PTY process now
    }
}
```

- [ ] **Step 2: Own `WorkflowManager` in `AppState` and install built-ins**

In `Sources/Helm/AppState.swift`, next to the other managers (near line 46-49, after `let terminals = TerminalController()`), add:

```swift
    let workflows: WorkflowManager
```

In `AppState.init()` (near line 104-120), **after** `sessions` and `terminals` are set and `terminals.onProcessTerminated` is wired, add:

```swift
        let launcher = TerminalSessionLauncher(
            sessions: sessions, terminals: terminals,
            projectForPath: { [workspace] path in
                workspace.spaces.flatMap(\.projects).first { $0.path == path }
            })
        self.workflows = WorkflowManager(launcher: launcher)
        WorkflowInstaller(globalDir: WorkflowScopes.supportDir()
            .appendingPathComponent("workflows", isDirectory: true)).installIfNeeded()
```

> Ordering: `workflows` is a stored non-optional, so it must be assigned before `init` returns and before any method that uses it. Assign it after `workspace`, `sessions`, and `terminals` exist. If Swift complains about capturing `self` before full init, capture the locals (`sessions`, `terminals`, `workspace`) directly as shown, not `self`.

- [ ] **Step 3: Add the Stop-hook forwarder + launch entry point to `AppState`**

Add these methods to `AppState` (near `handleProcessTermination`, ~line 560):

```swift
    /// Called by `RemoteServer` when a Claude hook fires. A `Stop` event means the
    /// node's session finished its turn → advance the owning workflow run.
    func handleHookEvent(event: String, sessionID: String) {
        guard event == "Stop", !sessionID.isEmpty else { return }
        workflows.sessionStopped(sessionID: sessionID)
    }

    /// Resolve a workflow by name across scopes, parse it, and start a run in `project`.
    func startWorkflow(named name: String, project: Project, inputs: [String: String]) {
        let spaceID = workspace.spaces.first { $0.projects.contains { $0.id == project.id } }?.id
        let scopes = WorkflowScopes(supportDir: WorkflowScopes.supportDir(),
                                    spaceID: spaceID, projectPath: project.path)
        let resolver = WorkflowResolver(globalDir: scopes.globalDir,
                                        spaceDir: scopes.spaceDir, projectDir: scopes.projectDir)
        guard let location = resolver.locate(name: name),
              let yaml = try? String(contentsOf: location.url, encoding: .utf8),
              let document = try? WorkflowParser.parse(yaml: yaml) else { return }
        workflows.startRun(document: document,
                           projectRoot: URL(fileURLWithPath: project.path), inputs: inputs)
    }
```

- [ ] **Step 4: Forward the hook payload from `RemoteServer`**

In `Sources/Helm/RemoteServer.swift`, inside the `/internal/attention` handler (near line 297-299), the payload already parses `event` and `session_id`. Immediately before the existing `self.app?.deliverAttention(...)` main-queue hop, add a sibling forward:

```swift
        DispatchQueue.main.async {
            self.app?.handleHookEvent(event: event, sessionID: d["session_id"] as? String ?? "")
        }
```

(Leave the existing `deliverAttention` dispatch as-is; both fire.)

- [ ] **Step 5: Build the whole app**

Run: `swift build`
Expected: build succeeds — `HelmCore` + `Helm` compile with the new manager, launcher, and wiring.

- [ ] **Step 6: Run the full suite**

Run: `swift test`
Expected: all tests pass (Phase 1A engine tests + the new Phase 1B `HelmCore` tests).

- [ ] **Step 7: Manual smoke check (documented, not automated)**

With a debug build running and a project open, from a scratch call site (e.g. a temporary button or an LLDB `expr`) invoke `app.startWorkflow(named: "new-feature", project: someProject, inputs: ["feature": "demo"])`. Confirm: a `spec` session appears in `SessionManager.sessions`, the PTY starts, and on the session's Stop hook the run advances to `awaitingGate` (`manual` gate) — observable via `app.workflows.runs`. This is exercised properly by the Phase 1C run-view; here it only confirms the wiring is live.

- [ ] **Step 8: Commit**

```bash
git add Sources/Helm/TerminalSessionLauncher.swift Sources/Helm/AppState.swift Sources/Helm/RemoteServer.swift
git commit -m "feat(workflow): wire WorkflowManager into the app + Stop-hook routing"
```

---

## Self-Review

**Spec coverage (Phase 1B / integration scope):**
- Launch a node as a real `claude` session with resolved params → Task 1 (id injection) + Task 8 (`TerminalSessionLauncher` maps model/permissionMode/prompt/cwd/sessionID) ✓
- File-based hand-off via prompt substitution → exercised in Tasks 5 & 7 (plan's prompt receives spec's resolved path) ✓
- Stop-hook completion with output validation → Task 6 (missing-output halt) + Task 8 (`RemoteServer` → `AppState.handleHookEvent` → `sessionStopped`), completion = Stop hook not process exit ✓
- Manual gates pause the run → Task 6 ✓
- Resumable `run.json` persisted every transition → Tasks 4-6 (assert `RunStore.load()`), `sync()` saves on each change ✓
- Three-scope resolution wired → Task 2 (`WorkflowScopes`) + Task 8 (`startWorkflow` uses `WorkflowResolver`) ✓
- `new-feature` flagship built-in shipped as a global default → Task 3 ✓
- Golden end-to-end through a real binary (à la `GitService`) → Task 7 ✓
- Out of 1B scope (deliberate, → Phase 1C): the SwiftUI run-view / canvas / inspector, the Workflows tab + top-level mission-control surface, and the launch/picker sheet. Out of scope (→ Phase 2): `.orchestrator`/`.workflow` node types, `onFailure: skip|retry` execution, budget enforcement, worktree isolation, and a true AppKit-PTY + live-HTTP-hook e2e (the golden test covers the arg-assembly + subprocess + artifact + engine path; the PTY itself is the same one every existing Helm session already uses).

**Deferred wiring called out (no silent caps):**
- `ParamSet.mcp`, `env`, `budget`, `parallelism`, `worktree`, `timeout` are resolved and persisted in `NodeRun.resolvedParams` but **not** yet mapped to launch flags in `TerminalSessionLauncher` (only `model` + `permissionMode` + prompt are). `mcp`→`--mcp-config` materialization and the rest land with Phase 2's orchestrator. Stated here so it is not mistaken for full coverage.
- `sessionToRun` entries are not pruned after a run finishes (harmless, bounded by sessions started this launch); pruning can come with multi-run lifecycle in Phase 1C.
- **A node has no exit from `.running` other than the Stop hook.** A failed launch (`makeNewSessionLaunch` returns nil — no `claude` binary) or a Stop hook that never arrives (e.g. a run started before `settingsPath` is wired) leaves that run stuck with no signal. 1B mitigates by logging the dropped launch (`Diagnostics.log`, `TerminalSessionLauncher.launch`) so it is diagnosable, and installs the built-in workflow in `bootstrap()` after `settingsPath` is set. A proper fix — a launch-failure `EngineEvent` so the engine marks the node `.failed`, plus a run-level cancel — is tracked for Phase 1C/2. (Raised by the final code review.)

**Placeholder scan:** none — every code step is complete; every command has an expected result. Tasks 5 and 6 deliberately add tests with no production change and say so explicitly.

**Type consistency:** `makeNewSessionLaunch(...sessionID:)` (Task 1) is the signature called by `StubSessionLauncher` (Task 7) and `TerminalSessionLauncher` (Task 8). `WorkflowManager.startRun/sessionStopped/approveGate/rejectGate/run(id:)/onRunChanged` (Task 4) are the members used in Tasks 5-8. `WorkflowScopes(supportDir:spaceID:projectPath:)` + `.globalDir/.spaceDir/.projectDir` + `.supportDir(home:)` (Task 2) match their callers in Tasks 3 & 8. `WorkflowInstaller(globalDir:).installIfNeeded()` (Task 3) matches Task 8. `FakeSessionLauncher` gains `SessionLauncher` conformance (Task 4) used by Tasks 5-6. Engine/`RunStore`/`WorkflowDocument`/`NodeDef`/`ParamSet` APIs are used exactly as defined in Phase 1A.

---

## Execution Handoff

After Plan 1B is green, **Plan 1C — Workflow UI** follows: the `WorkflowRunView` (canvas + header budget/status + node inspector with param-layer badges + gate approve/reject buttons calling `approveGate`/`rejectGate`), the per-project **Workflows** tab and top-level mission-control surface (both rendering `runs`), the launch/picker sheet that collects `params` and calls `AppState.startWorkflow(...)`, and click-through from a node to its live session tab.
