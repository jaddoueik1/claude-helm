# Agent-budget projection at the orchestrator gate — Phase 2, slice D2c

**Date:** 2026-07-09
**Status:** Approved (design)
**Parent:** a D2 follow-up to [`2026-07-07-workflow-orchestrator-node-design.md`](./2026-07-07-workflow-orchestrator-node-design.md) (D1) and [`2026-07-06-workflow-budget-enforcement-design.md`](./2026-07-06-workflow-budget-enforcement-design.md) (slice C, the subtree agent budget this projects against).

## Problem

At an orchestrator's proposed-team gate the user approves or revises a team **blind to its budget
impact**. Slice C hard-halts a subtree that exceeds `defaults.budget.maxAgents` *at runtime* — so an
over-budget team is approved, starts running, then gets torn down mid-execution (wasted partial work).
The user has no pre-approval signal of how many agents the proposed team would add or whether it fits the
remaining budget.

## Scope (D2c)

At the gate, show a projection of the proposed team's **agent** cost against the subtree budget:
- how many agents the team would launch (a lower bound — see §1),
- the subtree's current usage/cap (from slice C's `agentUsage`),
- a **warning** (color only) when the projection would exceed the cap — **Approve stays enabled**.

## Non-goals (this slice)

- **Token projection.** Token usage is only *measurable* after the fact (`WorkflowBudgetUsage.subtreeTokens`
  reads real transcripts); a not-yet-run team's tokens can't be predicted. Not shown.
- **Dollar cost.** No model→price table exists anywhere in the repo (slice C deferred it); building one is
  out of scope. Not shown.
- **Blocking approval.** The projection warns; it does not disable Approve. Slice C's runtime halt is the
  actual enforcement — this is an informative complement, not a second gate (and the count is a lower
  bound, so blocking on an estimate would be wrong).
- **Depth/cycle projection.** Only the agent budget is projected.

## Design

### 1. Projected agent count — a lower bound

A proposed team is a `WorkflowDocument` (in `documents[childRunID]`). Each node type's *immediate* agent
cost when the team runs:
- `.session` → launches 1 session (1 agent).
- `.orchestrator` → launches 1 session (its planning session), then a nested team later (unknown count).
- `.workflow` → launches 0 sessions directly; starts a nested run whose nodes launch sessions (≥1).

So **`adds` = count of `.session` + `.orchestrator` nodes** — the agents launched *directly* when the
team runs. Nodes that spawn subtrees (`.workflow`, `.orchestrator`) add *more* that can't be known
without resolving/running them, so `adds` is a **lower bound**. A `hasNested` flag is set when the team
contains any `.workflow` or `.orchestrator` node, so the UI can render the number as "≥" rather than
exact. For the common case — a flat team of `.session` nodes — `adds` is exact and `hasNested` is false.

### 2. Manager helper (HelmCore, testable)

```swift
public struct TeamProjection: Sendable, Equatable {
    public let adds: Int          // .session + .orchestrator nodes (agents launched directly)
    public let hasNested: Bool    // team has .workflow/.orchestrator nodes → `adds` is a lower bound
    public let used: Int          // subtree agents launched so far (agentUsage.used)
    public let cap: Int?          // maxAgents cap, or nil (no cap)
    public var overBudget: Bool { cap.map { used + adds > $0 } ?? false }
}

/// The agent-budget projection for an orchestrator node's *proposed* team, or `nil` when the node is not
/// an orchestrator awaiting its gate with a parsed proposal.
public func teamAgentProjection(runID: UUID, nodeID: String) -> TeamProjection?
```

Behavior:
- Guard: the node is at `.awaitingGate` with a `childRunID` whose `documents[childRunID]` (the parsed
  team) exists; else `nil`.
- `adds = team.nodes.filter { $0.type == .session || $0.type == .orchestrator }.count`.
- `hasNested = team.nodes.contains { $0.type == .workflow || $0.type == .orchestrator }`.
- `(used, cap) = agentUsage(rootRunID(runID))` — slice C's usage for the root of this run's subtree (the
  orchestrator's own planning session is already counted in `used`).
- Returns `TeamProjection(adds:hasNested:used:cap:)`.

The helper is pure of I/O (reads in-memory `documents`/`agentsLaunched`/`agentCap`) and unit-testable.

### 3. UI — projection line in the gate box

`WorkflowRunView` (which holds `app.workflows`) computes `app.workflows.teamAgentProjection(runID:,
nodeID: sel)` and passes the `TeamProjection?` into `NodeInspectorView` as a value — keeping the inspector
a pure renderer (consistent with how it already receives `run`/`document`/closures, not the app).

`NodeInspectorView`'s `gateBox`, when the projection is non-`nil`, renders a line above the buttons:
- `"Team adds \(proj.hasNested ? "≥" : "")\(proj.adds) agents"` +
  (`proj.cap != nil` ? `" · subtree \(proj.used)/\(cap)"` : `""`),
- colored `Theme.danger` when `proj.overBudget`, else `Theme.textSecondary`.

Approve / Revise / Reject are unchanged and all stay enabled. A plain manual gate (projection `nil`)
renders no projection line.

## Edge cases

- **No cap (`maxAgents == nil`)** → `cap == nil`, `overBudget == false`; the line shows just "Team adds N
  agents" (no `/cap`, no warning).
- **Empty team (0 nodes)** → `adds == 0`, `hasNested == false`; shows "Team adds 0 agents" (benign).
- **Node not at the gate / no proposal** → `teamAgentProjection` returns `nil`; no line.
- **Nested orchestrator/workflow team** → `adds` is a lower bound; `hasNested` true → rendered with "≥".
  If even the lower bound exceeds the cap, `overBudget` is true (a true positive — it *will* breach).
- **Projection recomputed per render** — cheap (in-memory node-type count + `agentUsage` dictionary
  reads); no caching needed.

## Testing

**Manager (XCTest, fake launcher, real parser):**
- Flat 3-`.session` team under `maxAgents: 5` at the gate → `adds == 3`, `hasNested == false`, `used == 1`
  (the orchestrator's planning session), `cap == 5`, `overBudget == false`.
- Same team under `maxAgents: 2` → `overBudget == true` (`1 + 3 > 2`).
- Mixed team (`.session` + `.workflow` + `.orchestrator`) → `adds == 2` (session + orchestrator only),
  `hasNested == true`.
- No cap (`orchDoc()` with no budget) → `cap == nil`, `overBudget == false`.
- Node still running its session (no proposal yet) → `teamAgentProjection` returns `nil`.

**UI:** the gate-box projection line is build-verified + manual (no snapshot infra), per Phase 1C
convention.

## Touch points (files)

- `Sources/HelmCore/Workflow/WorkflowManager.swift` — `TeamProjection` + `teamAgentProjection(runID:nodeID:)`.
- `Sources/Helm/Views/Workflow/NodeInspectorView.swift` — projection line in `gateBox` (new `teamProjection` value param).
- `Sources/Helm/Views/Workflow/WorkflowRunView.swift` — compute + pass the projection.
- Tests under `Tests/HelmCoreTests/Workflow/`.
