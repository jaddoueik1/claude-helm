---
title: Workflow Engine — Phase 1C UI Design Spec
date: 2026-07-01
status: approved
scope: macOS app (Helm) — SwiftUI surfaces over the Phase 1B WorkflowManager
supersedes: none
depends-on: docs/superpowers/specs/2026-07-01-helm-workflow-engine-design.md (§UI)
---

# Workflow Engine — Phase 1C: UI

## Summary

Phase 1A built the pure engine and Phase 1B wired it to real sessions
(`WorkflowManager`, Stop-hook routing, `startWorkflow`). Phase 1C adds the
**SwiftUI surfaces**: a shared **run view** (header + layered node graph +
inspector), a per-project **Workflows tab**, a top-level **mission-control**
surface listing runs across every project, and a **launch sheet** for starting a
run — including choosing a target project for space/global workflows. The views
are thin over the already-tested `WorkflowManager` (`@Observable`); the only new
logic that carries real behaviour (graph layout, param provenance) is pure and
unit-tested.

## Goals

- See a run as a live graph: nodes coloured by status, updating as the engine advances.
- Approve/reject manual gates and cancel a run from the UI.
- Inspect a node's resolved params (with the layer each value came from), its
  input/output bindings, and jump to its real terminal session.
- Start a run by picking a workflow and filling its params; for a space or global
  workflow, pick which project to run it in.
- Reach workflows two ways: a per-project tab and a top-level mission-control surface.

## Non-goals (Phase 1C)

- Drag-to-rewire / visual graph **editing** — that is Phase 3 ("the studio").
- The `⚙ proposed` orchestrator sub-graph UI, budget projection, and a live
  token/agent budget meter — Phase 2 (no token accounting exists yet).
- A "pause mid-node" control — manual gates already provide the natural pause
  points; only **Cancel** is offered.
- Fixing the "no exit from `.running` besides the Stop hook" gap — tracked engine
  follow-up, not UI.

## Surfaces & navigation

Both surfaces render the **same** `WorkflowRunView`, in a two-pane
`HSplitView` mirroring the existing `SuperpowersView` (list left, detail right).

| Surface | Where | Runs list shows | Wiring |
|---|---|---|---|
| **Workflows tab** | per-project, peer of Session/Source Control/History/Superpowers/Editor/Browser | this project's runs | `AppState.DetailTab += .workflows`; `ProjectDetailView` switch renders `WorkflowsTabView(project:)` |
| **Mission control** | top-level, sidebar peer of Dashboard | all runs across every space/project | `AppState.Selection += .workflows`; `SidebarView` adds a "Workflows" row; `ContentView` switch renders `WorkflowsMissionControlView()` |

Each pane's header carries **+ New run**, which opens the launch sheet.

Empty state (no runs): a centered "No runs yet — **+ New run**" prompt.

## Run view

`WorkflowRunView(run: WorkflowRun)` — three regions:

**Header:** workflow name · a status chip (`running`/`paused`/`succeeded`/
`failed`/`cancelled`) · `N / M nodes` progress (M = `run.nodeRuns.count`, N =
count of `.succeeded`) · **Cancel** button (a running/paused run only). The live
budget meter shown in early mockups is deferred to Phase 2.

**Canvas (center) — `WorkflowGraphCanvas`:** the layered DAG. Nodes are cards
coloured by `NodeRunStatus`, laid out in dependency columns (see *Graph layout*),
connected by edges. Selecting a node drives the inspector. Read-only in 1C.

**Inspector (right) — `NodeInspectorView`:** for the selected node —
- status + recipe (skill/prompt summary),
- **resolved params with layer badges** (see *Param provenance*),
- input bindings (`name → <depNode>.<output>` and its resolved path) and output
  globs (with the resolved artifact path once produced, from `NodeRun.artifacts`),
- **Approve / Reject** buttons when the node is `.awaitingGate` →
  `workflows.approveGate/rejectGate(runID:nodeID:)`,
- an **Open session** action (also on node double-click) — see *Node → session*.

### Status language

`✓ done` (green) · `● running` (violet, subtle pulse) · `✋ gate` (amber) ·
`⨯ failed` (red) · `blocked`/`pending` (dim). `⚙ proposed` is reserved for Phase 2.

## Graph layout (pure, unit-tested)

The one piece of non-trivial view logic. A pure function computes node positions
from structure alone — no SwiftUI, fully testable:

```
layout(nodes: [NodeDef]) -> [nodeID: GridPosition]   // GridPosition = (column, row)
```

- **column** = longest-path depth from a root (a node with no `needs`): roots in
  column 0; each node's column = 1 + max(column of its `needs`). This gives the
  layered left-to-right DAG.
- **row** = a stable index assigned within a column (order of first appearance),
  so siblings stack vertically.
- Determinism: same input → same layout (no `Date`/random). The view maps grid
  cells to points with fixed column/row pitch and draws edges between connected
  cells.

Tests: linear chain → one node per column; a fan-out/fan-in diamond → correct
columns and multiple rows; a node with multiple `needs` sits one past its deepest
dependency.

## Param provenance (pure, unit-tested)

The inspector's layer badges (`·node` / `·wf` / `·default`) require knowing which
layer supplied each resolved value — data the folded `NodeRun.resolvedParams`
doesn't carry. A pure helper derives it from the definition:

```
provenance(key, node: NodeDef, defaults: ParamSet) -> Layer   // .node | .workflow | .builtIn
```

For each param key: if `node.params` has a non-nil value → `.node`; else if
`document.defaults` has it → `.workflow`; else → `.builtIn`. (Launch/space/global
override layers aren't materialized in 1B, so 1C shows these three; the badge set
can grow when those layers land.) Bound inputs render a `·<depNode>` badge from
`node.inputs`. Tests: table-driven over node-set / defaults-set / neither.

To feed both the inspector bindings and provenance, `WorkflowManager` must expose
the run's definition (see below).

## Launch flow & target project

`WorkflowLaunchSheet` — three steps:

1. **Choose a workflow.** Listed with a scope badge (`project`/`space`/`global`),
   deduped by precedence (project › space › global). Source of the list depends on
   where the sheet was opened:
   - **From a project tab** (project P in space S): scopes = global + space(S) +
     project(P), via `WorkflowResolver(globalDir, spaceDir(S), projectDir(P)).list()`.
   - **From mission control** (no ambient project): scopes = global + every space
     (project-scoped workflows are launched from their project's tab).
   Each item keeps its `WorkflowLocation` (scope + url).

2. **Run in project** — shown only when the selected workflow is **space** or
   **global** (a **project** workflow runs in its own project; the step is hidden):
   - space workflow → pick among **that space's** projects,
   - global workflow → pick among **all** projects,
   - opened from a project tab → default to that project if eligible; changeable.
   Required before Start.

3. **Parameters** — one field per `WorkflowDocument.params` (`RunInput`), with the
   `prompt` as label/placeholder and `required` validated. Start is disabled until
   required params (and, when shown, the target project) are set.

**Start** parses the *selected location's* file and runs it in the *chosen*
project — it does **not** re-resolve the workflow by name against the target (so a
same-named project workflow can't silently shadow the user's choice):

```
AppState.startWorkflow(_ location: WorkflowLocation, in project: Project, inputs: [String:String])
  → let doc = try WorkflowParser.parse(yaml: String(contentsOf: location.url))
  → workflows.startRun(document: doc, projectRoot: URL(fileURLWithPath: project.path), inputs: inputs)
```

(The 1B `startWorkflow(named:project:inputs:)` is superseded by this location-based
entry point.)

## Manager support (small HelmCore additions)

The UI needs three thin additions to `WorkflowManager`, each simple and testable:

- **`document(for runID: UUID) -> WorkflowDocument?`** — the run's parsed
  definition, retained per run at `startRun`. Powers the inspector's bindings and
  provenance.
- **`cancelRun(runID: UUID)`** — mark the run `.cancelled`, stop advancing it
  (ignore later Stop events); does not kill the live session (the user can close
  it from the Session tab). Persists via `RunStore`.
- **`runs(inProject:)` / `run(id:)`** filters for the two list panes (in-memory
  over the observable `runs`).

## Data flow & live updates

All panes read `app.workflows.runs` (`@Observable`); as the engine advances and
`WorkflowManager.sync` mutates `runs`, SwiftUI re-renders automatically — no
polling, no manual refresh. The run view binds to a single `WorkflowRun` by id and
reflects gate/complete/fail transitions live.

## Node → session

A node's live session is `nodeRun.sessionIDs.last`. **Open session** (button or
double-click) calls the existing `AppState.openSession(projectID:sessionID:)` and
switches to the **Session** tab — reusing the full Terminal/Conversation/Diffs
tabs. No new session UI. If the node hasn't launched a session yet, the action is
disabled.

## Testing strategy

- **Graph layout** — pure function, TDD'd (linear, diamond, multi-dep).
- **Param provenance** — pure helper, table-driven tests.
- **`cancelRun` / `document(for:)`** — unit tests on `WorkflowManager` (cancel
  stops advancement + persists `.cancelled`; document round-trips per run).
- **Views** — thin; manual/exploratory verification (per the parent spec). All
  state lives in the tested core, so there is little view logic to snapshot.

## File map (Phase 1C)

**New — `Sources/HelmCore/Workflow/`:**
- `WorkflowGraphLayout.swift` — pure `layout(nodes:) -> [String: GridPosition]`.
- `ParamProvenance.swift` — pure `provenance(key:node:defaults:) -> Layer`.

**Modified — `Sources/HelmCore/Workflow/WorkflowManager.swift`:**
- retain `[UUID: WorkflowDocument]`; add `document(for:)`, `cancelRun(runID:)`,
  `runs(inProject:)`.

**New — `Sources/Helm/Views/Workflow/`:**
- `WorkflowRunView.swift` — header + canvas + inspector composition.
- `WorkflowGraphCanvas.swift` — node cards + edges from the layout.
- `NodeInspectorView.swift` — params/badges/bindings/gate/open-session.
- `WorkflowsTabView.swift` — per-project two-pane (runs list | run view).
- `WorkflowsMissionControlView.swift` — top-level two-pane (all runs | run view).
- `WorkflowLaunchSheet.swift` — workflow picker + target-project picker + params.
- `WorkflowStatus.swift` (small) — status → colour/glyph/label mapping + badges.

**Modified — `Sources/Helm/`:**
- `AppState.swift` — `DetailTab += .workflows`; `Selection += .workflows`;
  `startWorkflow(_:in:inputs:)` (location-based); helpers for the list sources.
- `Views/ProjectDetailView.swift` — render `WorkflowsTabView` for `.workflows`.
- `Views/SidebarView.swift` — a "Workflows" nav row (peer of Dashboard).
- `Views/ContentView.swift` — render `WorkflowsMissionControlView` for `.workflows`.

## Open questions / risks

- **Edge drawing for wide DAGs.** Phase 1 workflows are near-linear; the layered
  layout + straight/orthogonal connectors suffice. Dense fan-in may want routed
  edges later — cosmetic, deferrable.
- **Provenance completeness.** 1C shows node/workflow/built-in layers; space/global
  scope-default and per-launch override layers aren't materialized yet, so those
  badges arrive when those layers do.
