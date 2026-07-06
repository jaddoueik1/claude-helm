# Subtree agent-budget enforcement + live usage meter — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Hard-enforce a root workflow's `defaults.budget.maxAgents` across its whole run subtree (halting the subtree on breach), and show a live agents + tokens meter in the run header.

**Architecture:** Enforcement lives entirely in `WorkflowManager` at the single `.launch` chokepoint — it counts sessions launched across a root run's subtree and, on breach, tears the subtree down (bypassing `onFailure`). Token display is app-layer: a pure `WorkflowBudgetUsage` helper sums the existing `TranscriptParser.usageSummary` across the subtree's session transcripts.

**Tech Stack:** Swift 6 package (Swift 5 language mode), XCTest, `HelmCore` library + `Helm` app targets.

**Spec:** `docs/superpowers/specs/2026-07-06-workflow-budget-enforcement-design.md`

---

## Background the implementer needs

- An **agent = one launched Claude session**. Each `.launch` effect carries a `sessionID`, appended to
  `NodeRun.sessionIDs`; retries append more, so retries count as agents.
- The manager's `interpret(_:runID:)` `.launch` case is the one place a session is materialized —
  the enforcement chokepoint.
- Nested `.workflow` runs are separate `WorkflowRun`s the same manager drives; a child is linked to its
  parent via `subRunParent` (live) and each parent `.workflow` node's `NodeRun.childRunID` (persisted).
- `document.defaults.budget?.maxAgents` is the cap (root workflow level). `Budget` is
  `{ maxAgents: Int?, tokens: Int? }` on `ParamSet.budget`.
- `TranscriptParser.usageSummary(fileURL:) -> UsageSummary` (has `.totalTokens`) already parses a
  session transcript; a session's transcript is `<Project.transcriptDirectory>/<sessionID>.jsonl`.
- `NodeDef` convenience-init param order: `id, needs, type, recipe, params, workflowRef, inputs, with, outputs, gate`.
- `NodeRun` init order: `nodeID, status, resolvedParams, sessionIDs, artifacts, attempts, startedAt, endedAt, error, completionToken, childRunID`.

## File map

- `Sources/HelmCore/Workflow/WorkflowRun.swift` — `WorkflowRun.error`.
- `Sources/HelmCore/Workflow/WorkflowManager.swift` — enforcement + budget helpers.
- `Sources/HelmCore/Workflow/WorkflowBudgetUsage.swift` (new) — pure subtree-token summing.
- `Sources/Helm/Views/Workflow/WorkflowRunView.swift` — header meter.
- Tests under `Tests/HelmCoreTests/Workflow/`.

---

## Task 1: `WorkflowRun.error` + subtree agent-budget enforcement

**Files:**
- Modify: `Sources/HelmCore/Workflow/WorkflowRun.swift` (`WorkflowRun`, lines 38-55)
- Modify: `Sources/HelmCore/Workflow/WorkflowManager.swift`
- Test: `Tests/HelmCoreTests/Workflow/WorkflowManagerTests.swift`

- [ ] **Step 1: Write the failing tests**

Add to `WorkflowManagerTests.swift` (the class has `root: URL!`, `FakeSessionLauncher`, and `drainCompletions`):

```swift
    func testBudgetHaltsWhenMaxAgentsExceeded() {
        let doc = WorkflowDocument(name: "w", defaults: ParamSet(budget: Budget(maxAgents: 2)), nodes: [
            NodeDef(id: "a", recipe: Recipe(promptTemplate: "a")),
            NodeDef(id: "b", recipe: Recipe(promptTemplate: "b")),
            NodeDef(id: "c", recipe: Recipe(promptTemplate: "c")),
        ])
        let launcher = FakeSessionLauncher(projectRoot: root)
        let manager = WorkflowManager(launcher: launcher)
        let runID = manager.startRun(document: doc, projectRoot: root, inputs: [:])
        // 3 roots runnable; cap 2 → 2 launch, the 3rd trips the budget → root .failed.
        XCTAssertEqual(launcher.launches.count, 2)
        XCTAssertEqual(manager.run(id: runID)?.status, .failed)
        XCTAssertEqual(manager.run(id: runID)?.error, "budget exceeded: maxAgents 2")
    }

    func testUnlimitedWhenNoCap() {
        let doc = WorkflowDocument(name: "w", nodes: [
            NodeDef(id: "a", recipe: Recipe(promptTemplate: "a")),
            NodeDef(id: "b", recipe: Recipe(promptTemplate: "b")),
            NodeDef(id: "c", recipe: Recipe(promptTemplate: "c")),
        ])
        let launcher = FakeSessionLauncher(projectRoot: root)
        let manager = WorkflowManager(launcher: launcher)
        let runID = manager.startRun(document: doc, projectRoot: root, inputs: [:])
        XCTAssertEqual(launcher.launches.count, 3)          // no cap → all launch
        XCTAssertNil(manager.agentUsage(runID).cap)
    }

    func testWithinBudgetSucceedsAndReportsUsage() {
        let doc = WorkflowDocument(name: "w", defaults: ParamSet(budget: Budget(maxAgents: 5)), nodes: [
            NodeDef(id: "a", recipe: Recipe(promptTemplate: "a"), outputs: ["o": "a.md"]),
            NodeDef(id: "b", needs: ["a"], recipe: Recipe(promptTemplate: "b"), outputs: ["o": "b.md"]),
        ])
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = ["a": ["a.md"], "b": ["b.md"]]
        let manager = WorkflowManager(launcher: launcher)
        let runID = manager.startRun(document: doc, projectRoot: root, inputs: [:])
        drainCompletions(manager, launcher)
        XCTAssertEqual(manager.run(id: runID)?.status, .succeeded)
        XCTAssertEqual(manager.agentUsage(runID).used, 2)
        XCTAssertEqual(manager.agentUsage(runID).cap, 5)
    }

    func testNestedAgentsCountTowardRootCap() {
        let child = WorkflowDocument(name: "sub", nodes: [
            NodeDef(id: "c1", recipe: Recipe(promptTemplate: "c1")),
            NodeDef(id: "c2", recipe: Recipe(promptTemplate: "c2")),
            NodeDef(id: "c3", recipe: Recipe(promptTemplate: "c3")),
        ])
        let parent = WorkflowDocument(name: "outer", defaults: ParamSet(budget: Budget(maxAgents: 2)), nodes: [
            NodeDef(id: "build", type: .workflow, recipe: Recipe(), workflowRef: "sub", with: [:]),
        ])
        let launcher = FakeSessionLauncher(projectRoot: root)
        let manager = WorkflowManager(launcher: launcher, workflowResolver: { $0 == "sub" ? child : nil })
        let runID = manager.startRun(document: parent, projectRoot: root, inputs: [:])
        // build → child run; child launches c1 (1), c2 (2), c3 → over root cap → halt.
        XCTAssertEqual(launcher.launches.count, 2)
        XCTAssertEqual(manager.run(id: runID)?.status, .failed)            // root failed
        let childID = manager.run(id: runID)!.nodeRun(id: "build")!.childRunID!
        XCTAssertEqual(manager.run(id: childID)?.status, .cancelled)       // descendant cancelled
    }

    func testRehydrateRederivesAgentBudgetAndEnforces() {
        let doc = WorkflowDocument(name: "w", defaults: ParamSet(budget: Budget(maxAgents: 2)), nodes: [
            NodeDef(id: "a", recipe: Recipe(promptTemplate: "a")),
            NodeDef(id: "b", needs: ["a"], recipe: Recipe(promptTemplate: "b")),
            NodeDef(id: "c", needs: ["b"], recipe: Recipe(promptTemplate: "c")),
        ])
        let launcher = FakeSessionLauncher(projectRoot: root)
        let manager = WorkflowManager(launcher: launcher)
        let runID = UUID()
        let persisted = WorkflowRun(
            id: runID, workflowName: "w", workflowVersion: 1,
            runDir: root.appendingPathComponent(".helm/runs/\(runID.uuidString)").path,
            inputs: [:], status: .running,
            nodeRuns: [
                NodeRun(nodeID: "a", status: .succeeded, sessionIDs: ["sa"]),
                NodeRun(nodeID: "b", status: .running, sessionIDs: ["sb"], completionToken: "TB"),
                NodeRun(nodeID: "c", status: .pending),
            ])
        manager.rehydrate(run: persisted, document: doc)
        XCTAssertEqual(manager.agentUsage(runID).used, 2)   // re-derived from persisted sessionIDs
        manager.completeByToken("TB")                        // b done → c would be the 3rd agent
        XCTAssertEqual(manager.run(id: runID)?.status, .failed)
        XCTAssertEqual(manager.run(id: runID)?.error, "budget exceeded: maxAgents 2")
        XCTAssertFalse(launcher.launches.contains { $0.nodeID == "c" })
    }
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `swift test --filter WorkflowManagerTests.testBudgetHaltsWhenMaxAgentsExceeded`
Expected: FAIL — `value of type 'WorkflowManager' has no member 'agentUsage'` (compile error).

- [ ] **Step 3: Add `WorkflowRun.error`**

In `Sources/HelmCore/Workflow/WorkflowRun.swift`, replace the `WorkflowRun` struct's stored props + init
(lines 38-55) with (add `error`):

```swift
public struct WorkflowRun: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var workflowName: String
    public var workflowVersion: Int
    /// Absolute path of `.helm/runs/<id>/`.
    public var runDir: String
    public var inputs: [String: String]
    public var status: RunStatus
    public var nodeRuns: [NodeRun]
    public var startedAt: Date
    public var error: String?            // run-level failure reason (e.g. budget exceeded)

    public init(id: UUID, workflowName: String, workflowVersion: Int, runDir: String,
                inputs: [String: String], status: RunStatus = .running,
                nodeRuns: [NodeRun] = [], startedAt: Date = Date(), error: String? = nil) {
        self.id = id; self.workflowName = workflowName; self.workflowVersion = workflowVersion
        self.runDir = runDir; self.inputs = inputs; self.status = status
        self.nodeRuns = nodeRuns; self.startedAt = startedAt; self.error = error
    }
```

(`error` is `Optional`, so synthesized `Codable` treats a missing key in old `run.json` as `nil`.)

- [ ] **Step 4: Add budget state + helpers + enforcement to `WorkflowManager`**

In `Sources/HelmCore/Workflow/WorkflowManager.swift`, add state after `subRunParent` (line 27):

```swift
    private var agentCap: [UUID: Int] = [:]         // root run id → maxAgents cap
    private var agentsLaunched: [UUID: Int] = [:]   // root run id → sessions launched in the subtree
```

In `startRun(...)`, after `stores[runID] = RunStore(...)` and before `interpret(...)` (line 49-50), set
the cap for a root run only:

```swift
        if depth == 0 {
            agentCap[runID] = document.defaults.budget?.maxAgents
            agentsLaunched[runID] = 0
        }
```

Add these helpers (place after `run(id:)`, near line 109):

```swift
    /// The root of `runID`'s subtree (walk `subRunParent` up). Live links are intact for an
    /// actively-executing run, which is the only time enforcement runs.
    private func rootRunID(_ runID: UUID) -> UUID {
        var r = runID
        while let p = subRunParent[r]?.parentRunID { r = p }
        return r
    }

    /// A root run plus every descendant. Walks BOTH the live `subRunParent` links (accurate during an
    /// active launch, before the parent's `childRunID` has been synced into `runs[]`) AND each run's
    /// persisted `NodeRun.childRunID` (survives completion — includes already-finished nested runs for
    /// the usage meter). The union is correct both mid-execution and after.
    public func subtreeRunIDs(_ rootID: UUID) -> [UUID] {
        var result = [rootID]
        var frontier = [rootID]
        while let rid = frontier.popLast() {
            var kids = subRunParent.filter { $0.value.parentRunID == rid }.map(\.key)   // live links
            if let r = run(id: rid) { kids += r.nodeRuns.compactMap(\.childRunID) }       // persisted
            for child in Set(kids) where run(id: child) != nil && !result.contains(child) {
                result.append(child); frontier.append(child)
            }
        }
        return result
    }

    /// Live agent usage for a root run's subtree: sessions launched vs the cap (`nil` = no cap).
    public func agentUsage(_ rootID: UUID) -> (used: Int, cap: Int?) {
        (agentsLaunched[rootID] ?? 0, agentCap[rootID])
    }

    /// Budget breach: tear down the whole subtree. The breaching node + the root run are marked with
    /// `reason`; other in-flight descendants are cancelled. Bypasses `onFailure` (unconditional stop).
    private func haltSubtreeForBudget(root: UUID, breachRunID: UUID, nodeID: String, reason: String) {
        sync(breachRunID)   // capture the just-launched node's current state into runs[]
        let subtree = subtreeRunIDs(root)
        for rid in subtree { engines[rid] = nil }
        if let i = runs.firstIndex(where: { $0.id == breachRunID }),
           let j = runs[i].nodeRuns.firstIndex(where: { $0.nodeID == nodeID }) {
            runs[i].nodeRuns[j].status = .failed
            runs[i].nodeRuns[j].error = reason
            runs[i].nodeRuns[j].endedAt = Date()
        }
        for rid in subtree {
            guard let i = runs.firstIndex(where: { $0.id == rid }) else { continue }
            let terminal: [RunStatus] = [.succeeded, .failed, .cancelled, .completedWithSkips]
            if rid == root { runs[i].status = .failed; runs[i].error = reason }
            else if !terminal.contains(runs[i].status) { runs[i].status = .cancelled }
            subRunParent[rid] = nil
            try? stores[rid]?.save(runs[i])
            onRunChanged?(runs[i])
        }
    }

    /// After rehydration, re-derive each root's cap + launched-count from persisted state.
    private func recomputeAgentBudgets() {
        for run in runs where !isSubRun(run.id) {
            agentCap[run.id] = documents[run.id]?.defaults.budget?.maxAgents
            agentsLaunched[run.id] = subtreeRunIDs(run.id)
                .compactMap { self.run(id: $0) }
                .flatMap(\.nodeRuns).reduce(0) { $0 + $1.sessionIDs.count }
        }
    }
```

In `interpret(_:runID:)`, replace the `.launch` case with the budget-guarded version:

```swift
            case .launch(let nodeLaunch):
                let root = rootRunID(runID)
                if let cap = agentCap[root], (agentsLaunched[root] ?? 0) >= cap {
                    haltSubtreeForBudget(root: root, breachRunID: runID,
                                         nodeID: nodeLaunch.nodeID,
                                         reason: "budget exceeded: maxAgents \(cap)")
                    return   // subtree torn down; stop processing this batch
                }
                agentsLaunched[root, default: 0] += 1
                sessionInfo[nodeLaunch.sessionID] = SessionInfo(
                    runID: runID, token: nodeLaunch.completionToken,
                    projectRoot: URL(fileURLWithPath: nodeLaunch.workingDirectory))
                launcher.launch(nodeLaunch)
```

Finally, in `rehydrate(run:document:)`, call `recomputeAgentBudgets()` immediately after
`relinkSubRuns()` (line 73), before `onRunChanged?(run)`:

```swift
        relinkSubRuns()
        recomputeAgentBudgets()
        onRunChanged?(run)
```

- [ ] **Step 5: Run the tests to verify they pass**

Run: `swift test --filter WorkflowManagerTests`
Expected: PASS — the five new tests + all prior manager tests (runs without a budget are unaffected;
`agentCap[root] == nil` ⇒ no enforcement).

- [ ] **Step 6: Full suite**

Run: `swift build && swift test`
Expected: `Build complete!` and all pass (235 + 5 new = 240).

- [ ] **Step 7: Commit**

```bash
git add Sources/HelmCore/Workflow/WorkflowRun.swift Sources/HelmCore/Workflow/WorkflowManager.swift Tests/HelmCoreTests/Workflow/WorkflowManagerTests.swift
git commit -m "feat(workflow): enforce subtree agent budget (maxAgents), halt subtree on breach"
```

---

## Task 2: `WorkflowBudgetUsage` — pure subtree token summing

**Files:**
- Create: `Sources/HelmCore/Workflow/WorkflowBudgetUsage.swift`
- Test: `Tests/HelmCoreTests/Workflow/WorkflowBudgetUsageTests.swift`

- [ ] **Step 1: Write the failing test**

Create `Tests/HelmCoreTests/Workflow/WorkflowBudgetUsageTests.swift`:

```swift
import XCTest
@testable import HelmCore

final class WorkflowBudgetUsageTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("helm-budget-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func writeTranscript(_ sessionID: String, input: Int, output: Int) throws {
        let line = #"{"type":"assistant","message":{"model":"claude-x","usage":{"input_tokens":\#(input),"output_tokens":\#(output)}}}"#
        try (line + "\n").write(to: dir.appendingPathComponent("\(sessionID).jsonl"),
                                atomically: true, encoding: .utf8)
    }

    func testSubtreeTokensSumsAcrossSessions() throws {
        try writeTranscript("s1", input: 100, output: 50)   // 150
        try writeTranscript("s2", input: 200, output: 30)   // 230
        let total = WorkflowBudgetUsage.subtreeTokens(sessionIDs: ["s1", "s2", "missing"]) {
            self.dir.appendingPathComponent("\($0).jsonl")
        }
        XCTAssertEqual(total, 380)   // 150 + 230 + 0 (missing transcript contributes 0)
    }

    func testSubtreeTokensEmpty() {
        XCTAssertEqual(WorkflowBudgetUsage.subtreeTokens(sessionIDs: []) { _ in self.dir }, 0)
    }
}
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `swift test --filter WorkflowBudgetUsageTests.testSubtreeTokensSumsAcrossSessions`
Expected: FAIL — `cannot find 'WorkflowBudgetUsage' in scope`.

- [ ] **Step 3: Create the helper**

Create `Sources/HelmCore/Workflow/WorkflowBudgetUsage.swift`:

```swift
import Foundation

/// Sums token usage across a set of workflow sessions by parsing each session's transcript via the
/// existing `TranscriptParser.usageSummary`. Pure: the caller supplies a `sessionID -> transcript URL`
/// resolver (app-layer, since transcript paths depend on the project).
public enum WorkflowBudgetUsage {
    /// Total tokens across `sessionIDs`. A missing/empty transcript contributes 0.
    public static func subtreeTokens(sessionIDs: [String], transcriptURL: (String) -> URL) -> Int {
        sessionIDs.reduce(0) { sum, sid in
            sum + TranscriptParser.usageSummary(fileURL: transcriptURL(sid)).totalTokens
        }
    }
}
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `swift test --filter WorkflowBudgetUsageTests`
Expected: PASS (both).

- [ ] **Step 5: Commit**

```bash
git add Sources/HelmCore/Workflow/WorkflowBudgetUsage.swift Tests/HelmCoreTests/Workflow/WorkflowBudgetUsageTests.swift
git commit -m "feat(workflow): WorkflowBudgetUsage — pure subtree token summing over transcripts"
```

---

## Task 3: Live usage meter in the run header

**Files:**
- Modify: `Sources/Helm/Views/Workflow/WorkflowRunView.swift`

SwiftUI, build-verified + manual (no snapshot infra), per Phase 1C convention.

- [ ] **Step 1: Add the meter to the header**

In `Sources/Helm/Views/Workflow/WorkflowRunView.swift`, add a `@State` token count and a helper to
resolve the run's `Project`, then render the meter in the header.

Add near the other `@State` (after `@State private var selected: String?`):

```swift
    @State private var subtreeTokens = 0
```

Add a project resolver next to the existing `projectID(_:)` helper:

```swift
    private func project(_ run: WorkflowRun) -> Project? {
        app.workspace.spaces.flatMap(\.projects)
            .first { run.runDir.hasPrefix($0.path + "/.helm/runs/") }
    }

    /// Sum tokens across every session in the run's subtree (transcripts named by session id).
    private func computeSubtreeTokens(_ run: WorkflowRun) -> Int {
        guard let project = project(run) else { return 0 }
        let dir = project.transcriptDirectory
        let sessionIDs = app.workflows.subtreeRunIDs(run.id)
            .compactMap { app.workflows.run(id: $0) }
            .flatMap(\.nodeRuns).flatMap(\.sessionIDs)
        return WorkflowBudgetUsage.subtreeTokens(sessionIDs: sessionIDs) {
            dir.appendingPathComponent("\($0).jsonl")
        }
    }

    private func fmt(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 1_000 { return String(format: "%.0fK", Double(n) / 1_000) }
        return "\(n)"
    }

    private func agentColor(_ used: Int, _ cap: Int) -> Color {
        let r = cap > 0 ? Double(used) / Double(cap) : 0
        return r >= 0.9 ? Theme.danger : (r >= 0.7 ? Theme.warn : Theme.accent)
    }
```

Then in `header(_:)`, insert the meter between the `n / m nodes` `Text` and `Spacer()`, and refresh the
token count on a timer. Replace the whole `header(_:)` with:

```swift
    private func header(_ run: WorkflowRun) -> some View {
        let done = run.nodeRuns.filter { $0.status == .succeeded }.count
        let usage = app.workflows.agentUsage(run.id)
        let tokenCap = document?.defaults.budget?.tokens
        return HStack(spacing: 12) {
            Text(run.workflowName).font(.headline).foregroundStyle(Theme.textPrimary)
            Text(WorkflowStatus.runLabel(run.status)).font(.caption).pill(WorkflowStatus.runColor(run.status))
            Text("\(done) / \(run.nodeRuns.count) nodes").font(.caption)
                .foregroundStyle(Theme.textSecondary).monospacedDigit()

            if let cap = usage.cap {
                Text("● \(usage.used) / \(cap) agents").font(.caption).monospacedDigit()
                    .foregroundStyle(agentColor(usage.used, cap))
            }
            if subtreeTokens > 0 || tokenCap != nil {
                Text(tokenCap.map { "\(fmt(subtreeTokens)) / \(fmt($0)) tok" } ?? "\(fmt(subtreeTokens)) tok")
                    .font(.caption).monospacedDigit().foregroundStyle(Theme.textSecondary)
            }
            if let err = run.error {
                Text(err).font(.caption).foregroundStyle(Theme.danger).lineLimit(1)
            }

            Spacer()
            if run.status == .running || run.status == .paused {
                Button("Cancel") { app.workflows.cancelRun(runID: runID) }
                    .buttonStyle(.helmSoft(Theme.danger))
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(Theme.surface)
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            subtreeTokens = computeSubtreeTokens(run)
        }
        .onAppear { subtreeTokens = computeSubtreeTokens(run) }
    }
```

- [ ] **Step 2: Build + full suite**

Run: `swift build && swift test`
Expected: `Build complete!` and all tests pass (240 — no new tests; the meter is app-layer).

- [ ] **Step 3: Manual verification note + commit**

Manually verify (or note as pending, per the repo's manual-UI convention): a workflow whose
`defaults.budget.maxAgents` is set shows `● used / cap agents` (amber ≥70%, red ≥90%) in the header; a
running workflow shows live `tok` counts that climb; a budget-halted run shows its `.failed` status and
the `budget exceeded: maxAgents N` error text.

```bash
git add Sources/Helm/Views/Workflow/WorkflowRunView.swift
git commit -m "feat(workflow): live agents + tokens budget meter in the run header"
```

---

## Self-Review (completed by plan author)

**Spec coverage:**
- §1 budget source (root `defaults.budget.maxAgents`) + agent semantics (sessions, retries count) →
  Task 1 (`startRun` cap, `agentsLaunched` per `.launch`).
- §2 enforcement chokepoint + `haltSubtreeForBudget` (bypass `onFailure`; root `.failed`, descendants
  cancelled, breaching node `.failed`) → Task 1.
- §3 `WorkflowRun.error` → Task 1.
- §4 token display (subtree sum via `TranscriptParser.usageSummary`) → Task 2 (pure helper) + Task 3
  (header wiring, timer).
- Edges: `maxAgents == nil` (Task 1 `testUnlimitedWhenNoCap`); rehydration re-derivation (Task 1
  `testRehydrateRederivesAgentBudgetAndEnforces` + `recomputeAgentBudgets`); nested counts toward root
  (Task 1 `testNestedAgentsCountTowardRootCap`).
- Testing matrix (halt, within-budget, nested, rehydrate, nil; token-sum helper) → Tasks 1 + 2.

**Placeholder scan:** none — every code step is complete; every run step has an exact command +
expected output. Task 3's SwiftUI is manual-verified per the documented convention, with the pure
`WorkflowBudgetUsage` (Task 2) and `agentUsage`/enforcement (Task 1) unit-tested.

**Type consistency:** `agentUsage(_:) -> (used: Int, cap: Int?)`, `subtreeRunIDs(_:) -> [UUID]`,
`haltSubtreeForBudget(root:breachRunID:nodeID:reason:)`, `recomputeAgentBudgets()`, `rootRunID(_:)`,
`agentCap`/`agentsLaunched`, `WorkflowRun.error`, and `WorkflowBudgetUsage.subtreeTokens(sessionIDs:transcriptURL:)`
are used identically across Tasks 1-3. `document.defaults.budget?.maxAgents`/`.tokens` and
`TranscriptParser.usageSummary(fileURL:).totalTokens` are the existing APIs.
