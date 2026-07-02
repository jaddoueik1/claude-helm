# `.workflow` nested-run node type (Phase 2, slice B)

**Date:** 2026-07-02
**Status:** Approved (design)
**Parent design:** [`2026-07-01-helm-workflow-engine-design.md`](./2026-07-01-helm-workflow-engine-design.md) — Phase 2 "dynamic orchestrator" roadmap.

## Problem

The workflow engine ships Phase 1 (declarative DAG of `.session` nodes). `NodeType`
already declares `.session | .orchestrator | .workflow`, but the engine only handles
`.session` — `launchEffect` emits `.launch(NodeLaunch)` for every node regardless of
type. There is no way to **compose** workflows: a node cannot invoke an entire named
workflow as a nested run (e.g. a `build` node that runs the whole `new-feature` flow).
This slice adds the `.workflow` node type. The `.orchestrator` node, subtree budget
enforcement, and worktree isolation are **later Phase 2 slices** and out of scope here.

## Goals

- A node with `type: workflow` runs a named workflow as a **nested `WorkflowRun`**,
  managed by the same `WorkflowManager`, linked to the parent node.
- The nested workflow's run-params are supplied by an explicit, templated `with:` map.
- The nested run's produced files satisfy the parent node's declared `outputs`, so
  downstream nodes bind to them normally.
- The nested graph renders **inline** in the parent's run view (boxed sub-graph).
- Recursion is bounded (`maxDepth`) and cycles are rejected.

## Non-goals (this slice)

- `.orchestrator` (agent-decided team via `team.yaml`) — later slice D.
- Subtree budget projection/enforcement + live meter — later slice C.
- Worktree isolation / parallel-agent merge gate — later slice E.
- `onFailure: skip | retry` — later slice A. A nested-run failure here **halts** the
  parent run (current Phase 1 semantics).

## Approach

The nested run is a **first-class sibling `WorkflowRun`**, not a flattened sub-graph.
`WorkflowManager` already runs multiple engines keyed by `runID` and persists each to
its own `run.json`, so a child run reuses all run infrastructure — persistence,
rehydration, and the entire Phase 1C run-view — for free. Parent and child are linked
through one new pure-engine effect (`.startSubRun`) and one new event
(`.subRunFinished`). (The rejected alternative — splicing child nodes into the parent's
`nodeRuns` — loses child-run identity, forces id-namespacing, and complicates
rehydration/name-resolution.)

## Design

### 1. Data model (authoring) — `Sources/HelmCore/Workflow/WorkflowModels.swift`

Two new keys decoded onto `NodeDef`, both absent/empty for non-`.workflow` nodes:

- `workflow: <name>` → `NodeDef.workflowRef: String?` — the target workflow to invoke.
- `with: { <param>: "<templated value>" }` → `NodeDef.with: [String: String]` — values
  passed to the nested workflow's run-params. Each value is templated over the parent
  run's inputs + bound upstream artifact paths using the **same `{{var}}` substitution**
  `WorkflowEngine.buildPrompt` already performs.

Both are added to `CodingKeys`, decoded with `decodeIfPresent` (default `nil`/`[:]`),
and encoded only when non-empty (matching the existing `encode(to:)` style: `workflow`
emitted when present, `with` when non-empty). The programmatic `init` gains
`workflowRef: String? = nil, with: [String: String] = [:]`.

A `.workflow` node uses no `recipe` prompt (no session of its own) but may declare
`inputs` (to feed `with:`) and `outputs` (globs) like any node.

Authoring YAML example:

```yaml
nodes:
  - id: plan
    recipe: { prompt: "Plan {{topic}}" }
    outputs: { plan: plan.md }
  - id: build
    type: workflow
    workflow: new-feature
    needs: [plan]
    inputs:
      plan: { from: plan.plan }
    with:
      feature: "{{topic}}"
      spec: "{{plan}}"          # bound artifact path
    outputs: { impl: "src/**/*.swift" }
  - id: ship
    needs: [build]
    recipe: { prompt: "Ship {{impl}}" }
    inputs: { impl: { from: build.impl } }
```

### 2. Validation — `Sources/HelmCore/Workflow/WorkflowValidator.swift`

Add: a node with `type: workflow` MUST have a non-empty `workflowRef` (else an error).
`with:` keys are **not** validated against the target's params at authoring time (the
target document may not be resolvable in the authoring context); that check happens at
run-materialization (§4). Non-`.workflow` nodes with a `workflowRef` set is an error
(mixing node types).

### 3. Engine seam (pure) — `WorkflowEngine.swift` + `SessionLauncher.swift`

New types in `SessionLauncher.swift`:

```swift
public struct SubRunLaunch: Sendable, Equatable {
    public var parentNodeID: String
    public var childRunID: UUID
    public var workflowRef: String
    public var inputs: [String: String]     // resolved `with:` values
    public var depth: Int                    // this child's depth (parent depth + 1)
    public var chain: [String]              // workflow names root→this child (incl. target)
    public var workingDirectory: String     // = parent run's project root
}
```

`EngineEffect` gains `case startSubRun(SubRunLaunch)`; `EngineEvent` gains
`case subRunFinished(childRunID: UUID, success: Bool)`.

`WorkflowRun.NodeRun` gains `childRunID: UUID?` (persisted). `WorkflowEngine` gains a
`depth: Int` and `chain: [String]` (defaults `0` / `[document.name]`), threaded through
both `init`s and `init(resuming:)`, and a `childRunToNode: [UUID: String]` map.

`launchEffect(for:)` branches on `def.type`:
- `.session` (and, defensively, `.orchestrator` until slice D) → `.launch(NodeLaunch)`
  exactly as today.
- `.workflow` →
  1. Guard recursion: if `depth + 1 > maxDepth` (resolved param, default **2**) → fail
     the node with `.nodeFailed(nodeID, "maxDepth <n> exceeded")`, mark `NodeRun.failed`,
     do not start a sub-run. If `def.workflowRef` is already in `chain` → fail with
     `"workflow '<ref>' would recurse (cycle)"`.
  2. Mint `childRunID`; resolve `with:` values via the shared `{{var}}` substitution over
     `run.inputs` + bound upstream artifact paths (extract the current inline logic in
     `buildPrompt` into a reusable `resolveVars(for:)` helper so both call sites share it).
  3. `childRunToNode[childRunID] = def.id`; set `NodeRun.status=.running`,
     `NodeRun.childRunID=childRunID`, `startedAt=Date()`, `attempts+=1`.
  4. Emit `.startSubRun(SubRunLaunch{ parentNodeID: def.id, childRunID, workflowRef,
     inputs: resolvedWith, depth: depth+1, chain: chain + [workflowRef], workingDirectory:
     projectRoot.path })`.

`handle(.subRunFinished(childRunID, success))`: map `childRunID → nodeID` via
`childRunToNode` (ignore if unknown/stale, mirroring `.sessionCompleted`); require the
node is `.running`; clear the map entry; then:
- `success` → run `onCompleted(nodeID:)` (binds declared `outputs` via
  `ArtifactStore.resolveAvailableOutputs`, then gate/advance) — identical to a session
  completion.
- `!success` → `NodeRun.status=.failed`, `error="nested run failed"`, `run.status=.failed`,
  return `.nodeFailed(nodeID, "nested workflow failed")`.

`init(resuming:)` restores `childRunToNode` from each running `.workflow` node's
`childRunID`, so a child finishing post-relaunch still advances the parent.

### 4. Manager lifecycle — `WorkflowManager.swift`

Inject a resolver closure (mirrors `launcher`):

```swift
public init(launcher: SessionLauncher,
            workflowResolver: @escaping (String) -> WorkflowDocument? = { _ in nil },
            sessionIDFactory: @escaping () -> String = { UUID().uuidString.lowercased() })
```

AppState supplies its existing `resolveWorkflowDocument(named:projectPath:)` bound to the
run's project. New manager state: `subRunParent: [UUID: (parentRunID: UUID, parentNodeID: String)]`.

`interpret` handles `.startSubRun(launch)`:
1. `guard let childDoc = workflowResolver(launch.workflowRef)` — nil → feed the PARENT
   engine `.subRunFinished(launch.childRunID, success: false)` (node fails: "workflow
   '<ref>' not found"); do not start a run.
2. Validate required params: every `RunInput` in `childDoc.params` with `required == true`
   must have a key in `launch.inputs`. Missing → feed parent `.subRunFinished(false)`
   (node fails: "nested workflow '<ref>' requires param '<name>'").
3. Start the child: build a `WorkflowEngine` for `childDoc` at the parent's project root
   with `inputs: launch.inputs`, `runID: launch.childRunID`, seeded `depth: launch.depth`
   and `chain: launch.chain`; register it (`engines`/`documents`/`stores`), record
   `subRunParent[launch.childRunID] = (parentRunID, launch.parentNodeID)`, and interpret
   its `start()` effects. (A `startRun` overload that accepts `depth`/`chain` and returns
   after registering; the existing public `startRun` calls it with `0`/`[name]`.)

Child→parent notification: after `sync(runID:)` persists a run, if that run just became
**terminal** (`.succeeded | .failed | .cancelled`) and `subRunParent[runID]` exists, remove
the entry and feed the parent engine `.subRunFinished(childRunID: runID,
success: run.status == .succeeded)`. This is the single hook that turns a finished child
run into a parent-node completion.

`cancelRun(runID:)` **cascade-cancels**: after cancelling a run, cancel any child run whose
`subRunParent.parentRunID == runID` (recursively), so no orphaned child runs keep running.

`rehydrate` reconnects links: for a running `.workflow` node with a `childRunID`, if the
child run is itself non-terminal, restore `subRunParent[childRunID]`. `AppState.rehydrateWorkflowRuns`
already scans every project's `.helm/runs/*`; both parent and child runs rehydrate, and
the manager re-links them by `childRunID` regardless of scan order (link when both are present).

### 5. Outputs & data flow

The child run shares the parent's `projectRoot`, so its files land in the same tree. The
`.workflow` node's `outputs` globs resolve by recency over the node's run window (sub-run
launch → finish) via the existing `ArtifactStore.resolveAvailableOutputs(_:since:)` — the
same path session nodes use. No new output-mapping mechanism. Downstream nodes bind
`from: <workflowNodeId>.<output>` normally.

### 6. Inline sub-graph UI — `Sources/Helm/Views/Workflow/`

`WorkflowGraphCanvas` renders a `.workflow` node as a normal node **plus**, when its
`NodeRun.childRunID` resolves to a known child run, an inline **boxed sub-graph** beneath
it:
- Lay out the child document's nodes with the existing `WorkflowGraphLayout.layout(nodes:)`;
  offset the grid into a bounding container positioned under the parent node (a pure
  `nestedFrame(childLayout:parentPosition:)`-style helper computes the offset — unit-tested).
- Color child nodes by the child run's `NodeRun` statuses; reuse the existing status
  glyphs (`✓ ● ✋ ⨯`) — nothing new.
- A collapse/expand chevron on the `.workflow` node toggles the box; **default expanded**.
- Clicking a child node opens its real session (same handler as top-level nodes — the
  child `NodeRun` carries `sessionIDs`).
- The canvas obtains the child run/document via `manager.run(id: childRunID)` and
  `manager.document(for: childRunID)`.

Header progress (`n/m`) counts the **parent** graph only (the `.workflow` node is one
node); the box shows the child's own progress. The inspector for a `.workflow` node shows
its `workflowRef`, resolved `with:` values, and output bindings.

**Child runs are not double-listed.** A nested run is a real `WorkflowRun` in `runs`, so
the top-level Workflows lists (mission control + per-project tab) would otherwise show it
as a standalone entry duplicating the inline box. The manager exposes `isSubRun(_ runID:)`
(true when `subRunParent[runID]` exists, or, after relaunch, when some parent `NodeRun`
references it via `childRunID`); the list views show **root runs only** (`!isSubRun`), so a
nested run appears solely inline under its parent.

### 7. Error handling summary

| Condition | Result |
|---|---|
| `workflowRef` unresolvable in scope | parent node `.failed` ("workflow '<ref>' not found") |
| child missing a required param | parent node `.failed` (names the param); no sub-run started |
| `depth + 1 > maxDepth` | parent node `.failed` ("maxDepth <n> exceeded"); no sub-run |
| `workflowRef` already in `chain` (cycle) | parent node `.failed` ("… would recurse") |
| child run fails (a child node halts) | parent node `.failed`; parent run halts |
| parent run cancelled | in-flight child runs cascade-cancelled |

## Testing

**Engine (pure, XCTest):**
- A `.workflow` node emits `.startSubRun` (not `.launch`) with the resolved `with:` inputs.
- `.subRunFinished(true)` binds the node's `outputs` and advances (downstream launches).
- `.subRunFinished(false)` fails the node and halts the run.
- `depth + 1 > maxDepth` fails the node with no `.startSubRun` emitted.
- A cycle (`chain` already contains `workflowRef`) fails the node.
- `init(resuming:)` restores `childRunToNode` for a running `.workflow` node.

**Manager (XCTest, fake launcher):**
- Golden nested run: parent's `.workflow` node → a 2-node child workflow (resolver returns
  a fake doc) → child runs to completion via the fake launcher → parent node succeeds →
  downstream node launches. Assert parent `run.status == .succeeded`.
- Resolver returns nil → parent node `.failed`, no child run registered.
- Child missing required param → parent node `.failed`, no child run registered.
- Rehydration: persist a parent (running `.workflow` node) + a non-terminal child, simulate
  relaunch, complete the child, assert the parent advances.
- `cancelRun` on the parent cancels the in-flight child run.

**UI:** the pure inline-offset helper is unit-tested; the SwiftUI canvas stays
manual-verified (consistent with Phase 1C — no snapshot infra).

## Touch points (files)

- `Sources/HelmCore/Workflow/WorkflowModels.swift` — `NodeDef.workflowRef`, `NodeDef.with`.
- `Sources/HelmCore/Workflow/WorkflowValidator.swift` — `.workflow` requires `workflowRef`.
- `Sources/HelmCore/Workflow/SessionLauncher.swift` — `SubRunLaunch`, `EngineEffect.startSubRun`,
  `EngineEvent.subRunFinished`.
- `Sources/HelmCore/Workflow/WorkflowRun.swift` — `NodeRun.childRunID`.
- `Sources/HelmCore/Workflow/WorkflowEngine.swift` — type-branch in `launchEffect`,
  `resolveVars` extraction, `depth`/`chain`, `.subRunFinished` handling, resuming restore.
- `Sources/HelmCore/Workflow/WorkflowManager.swift` — `workflowResolver`, `subRunParent`,
  `.startSubRun` handling, terminal→parent notification, cascade-cancel, rehydrate link.
- `Sources/Helm/AppState.swift` — pass `resolveWorkflowDocument` into `WorkflowManager`.
- `Sources/Helm/Views/Workflow/WorkflowGraphCanvas.swift` (+ a pure layout helper in
  HelmCore) — inline sub-graph rendering.
- Tests under `Tests/HelmCoreTests/Workflow/`.
