# Agent-budget projection at the orchestrator gate — Phase 2, slice D2c — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** At an orchestrator's proposed-team gate, show how many agents the team would add against the subtree budget — a warning-only projection (Approve stays enabled).

**Architecture:** A pure, testable `WorkflowManager.teamAgentProjection(runID:nodeID:)` returns a `TeamProjection` (direct-session node count + a lower-bound `hasNested` flag + slice-C `agentUsage`). `WorkflowRunView` computes it and passes the value into `NodeInspectorView`, whose gate box renders a projection line (red when over budget).

**Tech Stack:** Swift 6 package (Swift 5 language mode), XCTest, `HelmCore` library + `Helm` app targets.

**Spec:** `docs/superpowers/specs/2026-07-09-workflow-gate-budget-projection-design.md`

---

## Background the implementer needs

- A proposed team is a `WorkflowDocument` in the manager's `documents[childRunID]` (materialized at propose time). The orchestrator node's `NodeRun.childRunID` points to it while at `.awaitingGate`.
- `NodeType` is `{ session, orchestrator, workflow }`. `.session`/`.orchestrator` each launch one session directly; `.workflow` launches a nested run (no direct session). So direct agents = count of `.session` + `.orchestrator` nodes; a team with `.workflow`/`.orchestrator` nodes launches MORE (nested), so the count is a lower bound.
- Slice C: `agentUsage(_ rootID) -> (used: Int, cap: Int?)` (public) gives the subtree's launched-count + `maxAgents` cap; `rootRunID(_ runID) -> UUID` (private, walk `subRunParent` up) resolves the root. Both are on `WorkflowManager`. The orchestrator's own planning session is already counted in `used`.
- `WorkflowManagerTests` has `root: URL!`, `FakeSessionLauncher`, and D1 helpers `writeTeam(_:_:node:yaml:)` + `orchDoc(_:)`. Team YAML nodes nest `prompt` under `recipe:`.
- `NodeInspectorView` (`Sources/Helm/Views/Workflow/NodeInspectorView.swift`) takes `run`/`document`/`nodeID` + closures (`onApprove`/`onReject`/`onRevise`/`onOpenSession`); its `gateBox` shows at `.awaitingGate`. `WorkflowRunView` constructs it (with `.id(sel)`), and holds `app.workflows` (the `WorkflowManager`).

Baseline: `swift build` clean, `swift test` = **282 tests, 0 failures**. Ignore stale editor diagnostics — trust `swift build`/`swift test`.

## File map

- `Sources/HelmCore/Workflow/WorkflowManager.swift` — `TeamProjection` + `teamAgentProjection`.
- `Sources/Helm/Views/Workflow/NodeInspectorView.swift` — projection line in `gateBox`.
- `Sources/Helm/Views/Workflow/WorkflowRunView.swift` — compute + pass the projection.
- Tests under `Tests/HelmCoreTests/Workflow/`.

---

## Task 1: `TeamProjection` + `teamAgentProjection` (manager)

**Files:**
- Modify: `Sources/HelmCore/Workflow/WorkflowManager.swift`
- Test: `Tests/HelmCoreTests/Workflow/WorkflowManagerTests.swift`

- [ ] **Step 1: Write the failing tests**

Add to `WorkflowManagerTests.swift`:

```swift
    func testTeamAgentProjectionFlatTeam() throws {
        let manager = WorkflowManager(launcher: FakeSessionLauncher(projectRoot: root))
        let runID = manager.startRun(document: orchDoc(ParamSet(budget: Budget(maxAgents: 5))), projectRoot: root, inputs: [:])
        try writeTeam(manager, runID, node: "orch", yaml: "name: team\nnodes:\n  - id: a\n    recipe: { prompt: a }\n  - id: b\n    recipe: { prompt: b }\n  - id: c\n    recipe: { prompt: c }\n")
        manager.completeByToken(manager.run(id: runID)!.nodeRun(id: "orch")!.completionToken!)
        let proj = manager.teamAgentProjection(runID: runID, nodeID: "orch")!
        XCTAssertEqual(proj.adds, 3)
        XCTAssertFalse(proj.hasNested)
        XCTAssertEqual(proj.used, 1)   // the orchestrator's planning session
        XCTAssertEqual(proj.cap, 5)
        XCTAssertFalse(proj.overBudget)
    }

    func testTeamAgentProjectionOverBudget() throws {
        let manager = WorkflowManager(launcher: FakeSessionLauncher(projectRoot: root))
        let runID = manager.startRun(document: orchDoc(ParamSet(budget: Budget(maxAgents: 2))), projectRoot: root, inputs: [:])
        try writeTeam(manager, runID, node: "orch", yaml: "name: team\nnodes:\n  - id: a\n    recipe: { prompt: a }\n  - id: b\n    recipe: { prompt: b }\n  - id: c\n    recipe: { prompt: c }\n")
        manager.completeByToken(manager.run(id: runID)!.nodeRun(id: "orch")!.completionToken!)
        let proj = manager.teamAgentProjection(runID: runID, nodeID: "orch")!
        XCTAssertEqual(proj.adds, 3)
        XCTAssertEqual(proj.used, 1)
        XCTAssertEqual(proj.cap, 2)
        XCTAssertTrue(proj.overBudget)   // 1 + 3 > 2
    }

    func testTeamAgentProjectionCountsDirectAndFlagsNested() throws {
        let manager = WorkflowManager(launcher: FakeSessionLauncher(projectRoot: root))
        let runID = manager.startRun(document: orchDoc(), projectRoot: root, inputs: [:])
        try writeTeam(manager, runID, node: "orch", yaml: "name: team\nnodes:\n  - id: s\n    recipe: { prompt: s }\n  - id: w\n    type: workflow\n    workflow: sub\n  - id: o\n    type: orchestrator\n    recipe: { prompt: plan }\n")
        manager.completeByToken(manager.run(id: runID)!.nodeRun(id: "orch")!.completionToken!)
        let proj = manager.teamAgentProjection(runID: runID, nodeID: "orch")!
        XCTAssertEqual(proj.adds, 2)      // session + orchestrator (a .workflow node launches no session directly)
        XCTAssertTrue(proj.hasNested)     // .workflow + .orchestrator spawn subtrees → adds is a lower bound
        XCTAssertNil(proj.cap)            // orchDoc() has no budget
        XCTAssertFalse(proj.overBudget)
    }

    func testTeamAgentProjectionNilWhenNotAtGate() {
        let manager = WorkflowManager(launcher: FakeSessionLauncher(projectRoot: root))
        let runID = manager.startRun(document: orchDoc(), projectRoot: root, inputs: [:])
        // orchestrator still running its session; no proposal yet
        XCTAssertNil(manager.teamAgentProjection(runID: runID, nodeID: "orch"))
    }
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `swift test --filter WorkflowManagerTests.testTeamAgentProjectionFlatTeam`
Expected: FAIL to compile — `TeamProjection`/`teamAgentProjection` don't exist.

- [ ] **Step 3: Add `TeamProjection` + the helper**

In `Sources/HelmCore/Workflow/WorkflowManager.swift`, add the `TeamProjection` struct at the TOP LEVEL of the file (outside the `WorkflowManager` class — e.g. right after the `import` lines):

```swift
/// A pre-approval estimate of a proposed team's agent cost vs. the subtree budget (slice C).
/// `adds` counts nodes that launch a session directly (`.session` + `.orchestrator`); `hasNested` is
/// true when the team also contains subtree-spawning nodes (`.workflow`/`.orchestrator`), so `adds` is
/// then a lower bound.
public struct TeamProjection: Sendable, Equatable {
    public let adds: Int
    public let hasNested: Bool
    public let used: Int
    public let cap: Int?
    public var overBudget: Bool { cap.map { used + adds > $0 } ?? false }
}
```

Add the method INSIDE the `WorkflowManager` class, right after `agentUsage(_:)`:

```swift
    /// Pre-approval agent-budget projection for an orchestrator node's *proposed* team, or `nil` when
    /// the node is not an orchestrator awaiting its gate with a parsed proposal.
    public func teamAgentProjection(runID: UUID, nodeID: String) -> TeamProjection? {
        guard documents[runID]?.nodes.first(where: { $0.id == nodeID })?.type == .orchestrator,
              let nr = run(id: runID)?.nodeRun(id: nodeID), nr.status == .awaitingGate,
              let childID = nr.childRunID, let team = documents[childID] else { return nil }
        let adds = team.nodes.filter { $0.type == .session || $0.type == .orchestrator }.count
        let hasNested = team.nodes.contains { $0.type == .workflow || $0.type == .orchestrator }
        let usage = agentUsage(rootRunID(runID))
        return TeamProjection(adds: adds, hasNested: hasNested, used: usage.used, cap: usage.cap)
    }
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `swift test --filter WorkflowManagerTests`
Expected: PASS — the 4 new tests + all prior manager tests.

- [ ] **Step 5: Full suite + commit**

Run: `swift build && swift test`
Expected: `Build complete!`, 286 tests, 0 failures (282 + 4).

```bash
git add Sources/HelmCore/Workflow/WorkflowManager.swift Tests/HelmCoreTests/Workflow/WorkflowManagerTests.swift
git commit -m "feat(workflow): teamAgentProjection — pre-approval agent-budget estimate for a proposed team"
```

---

## Task 2: Projection line in the gate box

**Files:**
- Modify: `Sources/Helm/Views/Workflow/NodeInspectorView.swift`
- Modify: `Sources/Helm/Views/Workflow/WorkflowRunView.swift`

SwiftUI — build-verified + manual (no snapshot infra), per Phase 1C convention. The projection is unit-tested in Task 1; this task renders it.

- [ ] **Step 1: Accept + render the projection in the inspector**

In `Sources/Helm/Views/Workflow/NodeInspectorView.swift`:

(a) Add a value prop after `onOpenSession` (defaulted `nil` so existing call sites keep compiling):

```swift
    var onOpenSession: (String) -> Void   // sessionID
    var teamProjection: TeamProjection? = nil
```

(b) Add a formatting helper (place it next to `isOrchestrator`):

```swift
    private func projectionText(_ p: TeamProjection) -> String {
        let count = "\(p.hasNested ? "≥" : "")\(p.adds)"
        if let cap = p.cap { return "Team adds \(count) agents · subtree \(p.used)/\(cap)" }
        return "Team adds \(count) agents"
    }
```

(c) In `gateBox`, render the projection line between the `Label` and the feedback `TextField` — insert
right after the `Label(...)` `.font(.caption).foregroundStyle(Theme.warn)` line:

```swift
            if let proj = teamProjection {
                Text(projectionText(proj))
                    .font(.caption2).monospacedDigit()
                    .foregroundStyle(proj.overBudget ? Theme.danger : Theme.textSecondary)
            }
```

- [ ] **Step 2: Compute + pass the projection in `WorkflowRunView`**

In `Sources/Helm/Views/Workflow/WorkflowRunView.swift`, add `teamProjection` to the `NodeInspectorView(...)`
call (after `onOpenSession:`):

```swift
                        NodeInspectorView(
                            run: run, document: document, nodeID: sel,
                            onApprove: { app.workflows.approveGate(runID: runID, nodeID: sel) },
                            onReject: { app.workflows.rejectGate(runID: runID, nodeID: sel) },
                            onRevise: { app.workflows.reviseGate(runID: runID, nodeID: sel, feedback: $0) },
                            onOpenSession: { app.openSession(projectID: projectID(run), sessionID: $0) },
                            teamProjection: app.workflows.teamAgentProjection(runID: runID, nodeID: sel))
                            .id(sel)
                            .frame(width: 280)
```

- [ ] **Step 3: Build + full suite**

Run: `swift build && swift test`
Expected: `Build complete!`, 286 tests, 0 failures (no new tests — the projection is unit-tested in Task 1; the line is app-layer rendering).

- [ ] **Step 4: Manual verification note + commit**

Manually verify (or note pending, per convention): at an orchestrator's proposed-team gate, a line above
the buttons reads e.g. "Team adds 3 agents · subtree 1/5" (or "≥3" when the team has nested
workflow/orchestrator nodes); it turns red when the team would push the subtree over `maxAgents`; Approve
stays enabled regardless. A plain `.session`/`.workflow` manual gate shows no projection line.

```bash
git add Sources/Helm/Views/Workflow/NodeInspectorView.swift Sources/Helm/Views/Workflow/WorkflowRunView.swift
git commit -m "feat(workflow): show the proposed team's agent-budget projection at the gate"
```

---

## Self-Review (completed by plan author)

**Spec coverage:**
- §1 projected agent count (lower bound; `hasNested`) → Task 1 (`adds`/`hasNested` in `teamAgentProjection`).
- §2 `TeamProjection` struct + `teamAgentProjection(runID:nodeID:)` (guard orchestrator+`.awaitingGate`+proposal; `agentUsage(rootRunID)`) → Task 1.
- §3 UI projection line in the gate box (red when `overBudget`, Approve stays enabled) → Task 2.
- Edge cases: no cap (`cap == nil`, no warning — `testTeamAgentProjectionCountsDirectAndFlagsNested` has `cap == nil`); nested lower bound (`testTeamAgentProjectionCountsDirectAndFlagsNested`); not-at-gate → `nil` (`testTeamAgentProjectionNilWhenNotAtGate`); over-budget (`testTeamAgentProjectionOverBudget`).

**Placeholder scan:** none — every code step is complete; every run step has an exact command + expected count. Task 2's SwiftUI is manual-verified per convention, over the Task-1 unit-tested helper.

**Type consistency:** `TeamProjection { adds, hasNested, used, cap, overBudget }` and `teamAgentProjection(runID:nodeID:) -> TeamProjection?` are used identically in Tasks 1-2. `NodeInspectorView.teamProjection: TeamProjection?` matches the manager's return type. `agentUsage(_:) -> (used:Int, cap:Int?)` and `rootRunID(_:)` are the existing slice-C APIs. The `writeTeam`/`orchDoc` helpers already exist from D1.
