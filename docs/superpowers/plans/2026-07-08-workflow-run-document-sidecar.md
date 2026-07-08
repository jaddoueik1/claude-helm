# Persisted run document — relaunch-safety (Phase 2, slice D2b) — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Persist each run's exact `WorkflowDocument` as a `<runDir>/document.yaml` sidecar at start, and rehydrate from it in preference to name-resolution — so approved orchestrator teams (and any run whose named source was edited/renamed/deleted) resume correctly after an app relaunch.

**Architecture:** `RunStore` (which owns the run dir) gains `saveDocument`/`loadDocument` over the existing `WorkflowYAML.encode` ⇄ `WorkflowParser.parse`. `WorkflowManager.startRun` writes the sidecar for every run. `AppState.rehydrateWorkflowRuns` prefers the sidecar, falling back to name-resolution only for sidecar-less (pre-existing) runs.

**Tech Stack:** Swift 6 package (Swift 5 language mode), XCTest, `HelmCore` library + `Helm` app targets, Yams.

**Spec:** `docs/superpowers/specs/2026-07-08-workflow-run-document-sidecar-design.md`

---

## Background the implementer needs

- `RunStore(runDir:)` persists `<runDir>/run.json` (its `save`/`load`). It holds `private let fileURL` = `<runDir>/run.json`.
- `WorkflowYAML.encode(_ doc:) throws -> String` (in `WorkflowWriter.swift`) serializes a `WorkflowDocument` to YAML (Yams). `WorkflowParser.parse(yaml:) throws -> WorkflowDocument` is the inverse (and validates). Node `type` round-trips: `NodeDef.encode` emits `type:` only when `!= .session`; `parse` defaults a missing `type` to `.session`.
- `WorkflowManager.startRun(document:projectRoot:inputs:runID:depth:chain:)` creates `engines`/`documents`/`stores[runID]` then `interpret(engine.start(), …)`. The document lives only in memory in `documents[runID]` — never persisted today.
- `WorkflowManager.rehydrate(run:document:)` rebuilds a resuming engine, restores `sessionInfo` for `.running` nodes, and calls `relinkSubRuns()` (order-independent) — so a nested child, once rehydrated, relinks to its parent regardless of load order.
- An approved orchestrator team is an ordinary nested run (`startProposedRun` → `startRun`); its `run.json` persists, but its `workflowName` is the LLM-authored team name, resolvable in no `workflows/` scope dir — hence the relaunch gap this slice closes.

Baseline: `swift build` clean, `swift test` = **266 tests, 0 failures**. Ignore stale editor diagnostics — trust `swift build`/`swift test`.

## File map

- `Sources/HelmCore/Workflow/RunStore.swift` — `saveDocument`/`loadDocument` + `documentURL`.
- `Sources/HelmCore/Workflow/WorkflowManager.swift` — write the sidecar in `startRun`.
- `Sources/Helm/AppState.swift` — prefer `loadDocument()` in `rehydrateWorkflowRuns`.
- Tests under `Tests/HelmCoreTests/Workflow/`.

---

## Task 1: `RunStore` document sidecar

**Files:**
- Modify: `Sources/HelmCore/Workflow/RunStore.swift`
- Test: `Tests/HelmCoreTests/Workflow/RunStoreTests.swift` (create if absent)

- [ ] **Step 1: Write the failing tests**

Create `Tests/HelmCoreTests/Workflow/RunStoreTests.swift` (or add these to the existing file):

```swift
import XCTest
@testable import HelmCore

final class RunStoreTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("helm-runstore-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func testSaveLoadDocumentRoundTrips() throws {
        let doc = WorkflowDocument(name: "team", nodes: [
            NodeDef(id: "orch", type: .orchestrator, recipe: Recipe(promptTemplate: "plan")),
            NodeDef(id: "wf", type: .workflow, recipe: Recipe(), workflowRef: "sub", with: [:]),
            NodeDef(id: "s", needs: ["orch"], recipe: Recipe(promptTemplate: "go")),
        ])
        let store = RunStore(runDir: dir)
        try store.saveDocument(doc)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("document.yaml").path))
        let loaded = store.loadDocument()
        XCTAssertEqual(loaded?.name, "team")
        XCTAssertEqual(loaded?.nodes.map(\.id), ["orch", "wf", "s"])
        XCTAssertEqual(loaded?.nodes.map(\.type), [.orchestrator, .workflow, .session])
    }

    func testLoadDocumentNilWhenAbsent() {
        XCTAssertNil(RunStore(runDir: dir).loadDocument())   // no document.yaml written
    }

    func testSaveDocumentCreatesRunDir() throws {
        let sub = dir.appendingPathComponent("nested/run-x")   // does not exist yet
        try RunStore(runDir: sub).saveDocument(WorkflowDocument(name: "w", nodes: [
            NodeDef(id: "a", recipe: Recipe(promptTemplate: "a")),
        ]))
        XCTAssertEqual(RunStore(runDir: sub).loadDocument()?.name, "w")
    }
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `swift test --filter RunStoreTests.testSaveLoadDocumentRoundTrips`
Expected: FAIL to compile — `RunStore` has no `saveDocument`/`loadDocument`.

- [ ] **Step 3: Add the sidecar methods**

In `Sources/HelmCore/Workflow/RunStore.swift`, add to the `RunStore` struct (after `load()`):

```swift
    /// `<runDir>/document.yaml` — the run's definition, persisted beside run.json.
    private var documentURL: URL {
        fileURL.deletingLastPathComponent().appendingPathComponent("document.yaml")
    }

    /// Persist the run's `WorkflowDocument` so rehydration never depends on a mutable, possibly-absent
    /// named workflow source. Creates the run dir if needed.
    public func saveDocument(_ doc: WorkflowDocument) throws {
        let yaml = try WorkflowYAML.encode(doc)
        try FileManager.default.createDirectory(
            at: documentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try yaml.write(to: documentURL, atomically: true, encoding: .utf8)
    }

    /// The run's persisted definition, or `nil` when there is no sidecar (a run predating this change)
    /// or it fails to parse.
    public func loadDocument() -> WorkflowDocument? {
        guard let yaml = try? String(contentsOf: documentURL, encoding: .utf8) else { return nil }
        return try? WorkflowParser.parse(yaml: yaml)
    }
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `swift test --filter RunStoreTests`
Expected: PASS (all three).

- [ ] **Step 5: Full suite + commit**

Run: `swift build && swift test`
Expected: `Build complete!`, 269 tests, 0 failures (266 + 3).

```bash
git add Sources/HelmCore/Workflow/RunStore.swift Tests/HelmCoreTests/Workflow/RunStoreTests.swift
git commit -m "feat(workflow): RunStore document.yaml sidecar (save/load a run's definition)"
```

---

## Task 2: Persist the sidecar at run start + prove the approved-team relaunch

**Files:**
- Modify: `Sources/HelmCore/Workflow/WorkflowManager.swift` (`startRun`)
- Test: `Tests/HelmCoreTests/Workflow/WorkflowManagerTests.swift`

- [ ] **Step 1: Write the failing tests**

Add to `WorkflowManagerTests.swift` (the class has `root: URL!`, `FakeSessionLauncher`):

```swift
    func testStartRunPersistsDocumentSidecar() {
        let manager = WorkflowManager(launcher: FakeSessionLauncher(projectRoot: root))
        let doc = WorkflowDocument(name: "w", nodes: [NodeDef(id: "a", recipe: Recipe(promptTemplate: "a"))])
        let runID = manager.startRun(document: doc, projectRoot: root, inputs: [:])
        let runDir = URL(fileURLWithPath: manager.run(id: runID)!.runDir)
        XCTAssertEqual(RunStore(runDir: runDir).loadDocument()?.name, "w")
    }

    func testApprovedOrchestratorTeamRehydratesAndCompletes() throws {
        // Simulate a relaunch of an APPROVED orchestrator team: a parent orchestrator run (.running,
        // orch node .running with a childRunID) and its child team run (.running), rehydrated with
        // their documents (as AppState would, from the sidecars). Completing the team's worker must
        // advance the orchestrator node + parent run to .succeeded — proving the approved team resumes
        // (before this slice, the child couldn't be name-resolved and the parent stranded .running).
        let parentID = UUID(); let childID = UUID()
        let parentDir = root.appendingPathComponent(".helm/runs/\(parentID.uuidString)").path
        let childDir = root.appendingPathComponent(".helm/runs/\(childID.uuidString)").path
        let rootDoc = WorkflowDocument(name: "root", nodes: [
            NodeDef(id: "orch", type: .orchestrator, recipe: Recipe(promptTemplate: "plan")),
        ])
        let teamDoc = WorkflowDocument(name: "team", nodes: [
            NodeDef(id: "worker", recipe: Recipe(promptTemplate: "go")),
        ])
        let parentRun = WorkflowRun(
            id: parentID, workflowName: "root", workflowVersion: 1, runDir: parentDir,
            inputs: [:], status: .running,
            nodeRuns: [NodeRun(nodeID: "orch", status: .running, sessionIDs: ["so"], attempts: 1,
                               startedAt: Date(), completionToken: "TO", childRunID: childID)])
        let childRun = WorkflowRun(
            id: childID, workflowName: "team", workflowVersion: 1, runDir: childDir,
            inputs: [:], status: .running,
            nodeRuns: [NodeRun(nodeID: "worker", status: .running, sessionIDs: ["sw"], attempts: 1,
                               startedAt: Date(), completionToken: "TW")])
        let manager = WorkflowManager(launcher: FakeSessionLauncher(projectRoot: root))
        manager.rehydrate(run: parentRun, document: rootDoc)
        manager.rehydrate(run: childRun, document: teamDoc)
        manager.completeByToken("TW")   // the team's worker completes
        XCTAssertEqual(manager.run(id: childID)?.status, .succeeded)
        XCTAssertEqual(manager.run(id: parentID)?.nodeRun(id: "orch")?.status, .succeeded)
        XCTAssertEqual(manager.run(id: parentID)?.status, .succeeded)
    }
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `swift test --filter WorkflowManagerTests.testStartRunPersistsDocumentSidecar`
Expected: FAIL — `startRun` doesn't write a sidecar yet, so `loadDocument()` is `nil`.

(Note: `testApprovedOrchestratorTeamRehydratesAndCompletes` may already PASS at this step — the relink machinery exists; it's a regression guard for the behavior this slice makes reachable in production. If it passes now, that's expected; keep it.)

- [ ] **Step 3: Write the sidecar in `startRun`**

In `Sources/HelmCore/Workflow/WorkflowManager.swift`, in `startRun(...)`, immediately after
`stores[runID] = RunStore(runDir: URL(fileURLWithPath: engine.run.runDir))` and before the
`if depth == 0 { … }` budget block, insert:

```swift
        try? stores[runID]?.saveDocument(document)   // sidecar: rehydrate from this exact doc, not a mutable named source
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `swift test --filter WorkflowManagerTests`
Expected: PASS — both new tests + all prior manager tests (the sidecar write is additive; `saveDocument` failures are swallowed by `try?`).

- [ ] **Step 5: Full suite + commit**

Run: `swift build && swift test`
Expected: `Build complete!`, 271 tests, 0 failures (269 + 2).

```bash
git add Sources/HelmCore/Workflow/WorkflowManager.swift Tests/HelmCoreTests/Workflow/WorkflowManagerTests.swift
git commit -m "feat(workflow): persist each run's document sidecar at start"
```

---

## Task 3: Rehydrate from the sidecar (prefer over name-resolution)

**Files:**
- Modify: `Sources/Helm/AppState.swift` (`rehydrateWorkflowRuns`, lines ~657-678)

App-layer change — build-verified + manual (the rehydrate scan loop has no unit-test infra, per prior slices; the sidecar round-trip and the relink are unit-tested in Tasks 1-2).

- [ ] **Step 1: Prefer the sidecar in `rehydrateWorkflowRuns`**

In `Sources/Helm/AppState.swift`, in `rehydrateWorkflowRuns()`, replace the document resolution in the
`guard` so it prefers the sidecar, and update the stale doc comment. The `for dir in dirs` block becomes:

```swift
            for dir in dirs {
                guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                      let run = try? RunStore(runDir: dir).load(),
                      run.status == .running || run.status == .paused,
                      let document = RunStore(runDir: dir).loadDocument()
                                     ?? resolveWorkflowDocument(named: run.workflowName,
                                                                projectPath: project.path)
                else { continue }
                workflows.rehydrate(run: run, document: document)
            }
```

And update the method's doc comment (the last sentence currently reads "Runs whose workflow file can no
longer be resolved are skipped.") to:

```swift
    /// After a relaunch, re-register in-flight runs persisted under known projects so a Stop
    /// hook that arrives (or arrived) post-relaunch resumes completing them. `engines`/
    /// `sessionInfo` are in-memory only, so an in-flight run started before a rebuild would
    /// otherwise be stranded in `.running` forever. Each run rehydrates from its persisted
    /// `document.yaml` sidecar (its exact start-time definition), falling back to name-resolution
    /// only for older runs that have no sidecar; a run resolvable by neither is skipped.
```

- [ ] **Step 2: Build + full suite**

Run: `swift build && swift test`
Expected: `Build complete!`, 271 tests, 0 failures (no new tests — app-layer scan-loop wiring over the Task-1/2 unit-tested pieces).

- [ ] **Step 3: Manual verification note + commit**

Manually verify (or note pending, per the repo's manual-UI convention): an orchestrator whose approved
team is mid-run, when the app is relaunched, resumes the team (the team's nodes keep their state and a
post-relaunch completion advances the orchestrator) instead of stranding the orchestrator node
`.running`; and an ordinary run resumes from its start-time definition even if its source workflow file
was edited or removed after it started.

```bash
git add Sources/Helm/AppState.swift
git commit -m "feat(workflow): rehydrate runs from their document.yaml sidecar (relaunch-safe orchestrator teams)"
```

---

## Self-Review (completed by plan author)

**Spec coverage:**
- §1 `RunStore.saveDocument`/`loadDocument` (via `WorkflowYAML.encode` ⇄ `WorkflowParser.parse`, creates the dir) → Task 1.
- §2 write the sidecar in `startRun` for every run → Task 2 (`try? stores[runID]?.saveDocument(document)`).
- §3 `AppState` prefers `loadDocument()` over name-resolution → Task 3.
- "Effect on the orchestrator approved-team case" (the team resumes as an ordinary nested run) → Task 2's `testApprovedOrchestratorTeamRehydratesAndCompletes`.
- Edge cases (no sidecar → nil → fallback; write fails → `try?` non-fatal; document immutable → written once) → Task 1 `testLoadDocumentNilWhenAbsent`, the `try?` in Task 2 Step 3, and the single write site.
- Testing matrix (RunStore round-trip incl. orchestrator/workflow types + absent nil + dir-creation; startRun persists; approved-team relaunch; AppState build+manual) → Tasks 1-3.

**Placeholder scan:** none — every code step is complete; every run step has an exact command + expected count. Task 3's app-layer change is manual-verified per convention, over the Task-1/2 unit-tested sidecar + relink.

**Type consistency:** `RunStore.saveDocument(_:) throws` / `loadDocument() -> WorkflowDocument?` / `documentURL` are used identically in Tasks 1-3; the sidecar filename is `document.yaml` everywhere; `startRun`'s call passes the same `document` the engine was built from; `AppState`'s `RunStore(runDir: dir).loadDocument() ?? resolveWorkflowDocument(...)` matches Task 1's signature. `WorkflowDocument`/`NodeDef`/`Recipe`/`WorkflowRun`/`NodeRun` initializers match those used across the merged workflow tests.
