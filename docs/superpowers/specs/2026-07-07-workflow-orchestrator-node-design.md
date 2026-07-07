# Orchestrator node — gated team proposal + execution (Phase 2, slice D1)

**Date:** 2026-07-07
**Status:** Approved (design)
**Parent design:** [`2026-07-01-helm-workflow-engine-design.md`](./2026-07-01-helm-workflow-engine-design.md) — "An orchestrator node plans; it does not do the work: seed → stop & validate → materialize proposed children → gate → execute under guardrails."
**Builds on:** [`2026-07-02-workflow-nested-run-node-design.md`](./2026-07-02-workflow-nested-run-node-design.md) (the nested-run subtree an approved team runs as), [`2026-07-05-workflow-onfailure-policies-design.md`](./2026-07-05-workflow-onfailure-policies-design.md) (parse/cycle failure routes through `onFailure`), and [`2026-07-06-workflow-budget-enforcement-design.md`](./2026-07-06-workflow-budget-enforcement-design.md) (an approved team's sessions count toward the root's `maxAgents` cap).

## Problem

`NodeType.orchestrator` exists but is **rejected by the validator** (`WorkflowValidator`), so it can't be authored. The headline Phase-2 capability — a node that *plans a team of sessions at runtime, has a human approve it, then runs it under guardrails* — does not exist. Everything an orchestrator needs is already built and merged: the session-launch path, the nested-run execution path (`.workflow`), the manual gate, the subtree agent budget, and depth/cycle guards. This slice wires them together behind a new node lifecycle.

## Scope (D1)

An `.orchestrator` node:
1. **Runs a session** (the standard session-launch path) seeded to design a team and write it as YAML to a manager-known path.
2. On completion, the **manager parses** that file into a `WorkflowDocument` (a "team").
3. The parsed team is **materialized as a proposed child run** (every node `.proposed`) and rendered inline under the orchestrator.
4. A **human gate**: approve → the team runs as a nested sub-run under the existing budget/depth guardrails; reject → the orchestrator node fails.
5. Parse / cycle / depth failures route through `onFailure` (halt/skip/retry).

## Non-goals (this slice — deferred to D2)

- **Reject → re-prompt.** D1 reject = hard-fail the node (reusing the existing gate-reject). Re-running the orchestrator session with rejection feedback is D2.
- **Inline team editing** at the gate (tweak the proposed graph before approval).
- **Budget/cost projection** at the gate (projected agents/tokens/estimated cost of the proposed team). The existing live agents/tokens meter still shows *actual* usage once the team runs.
- **Per-node sub-budgets** (unchanged from slice C — only the root `defaults.budget` governs).

## Design

### 1. Node type & validator

- `NodeType.orchestrator` is **allowed**. `WorkflowValidator` drops the "node type 'orchestrator' is not supported" rejection and instead requires an orchestrator node to carry a recipe (a `skill` or a `prompt`), exactly like a `.session` node. (`.workflow`-only fields — `workflowRef`/`with` — are not required and are ignored for orchestrators.)
- An orchestrator node does **not** declare `outputs` for its team file; the manager assigns and reads a fixed path (below), not an artifact glob.

### 2. Node lifecycle (state machine)

```
running (session) ──helm_complete──▶ [manager parses team file]
   ├─ parse / cycle / depth fails ──▶ handleFailure  (onFailure: halt | skip | retry)
   └─ ok ──▶ awaitingGate  (child run materialized; all child nodes .proposed)
                ├─ Approve ──▶ running  (child sub-run starts) ──child terminal──▶ succeeded | failed
                └─ Reject  ──▶ failed   (preview child discarded)
```

An orchestrator node is `.running` for two distinct spans: while its session runs, and (after approval) while its child team runs. Between them it is `.awaitingGate`.

### 3. Engine ↔ manager vocabulary

The engine is pure (no file I/O); parsing the team file is the manager's job. Coordination adds **two effects** and **two events**.

**The team-file path.** The engine computes, per orchestrator node,
`teamPath = <run.runDir>/team-<nodeID>.yaml` (the engine holds `run.runDir` and `run.id`; `runDir` is unique per run, `nodeID` unique per node → no collisions across nodes or concurrent runs). It injects this absolute path into the orchestrator's prompt (see §4) so the session writes exactly where the manager reads, and emits the same path in `.proposeTeam`.

**New `EngineEffect` cases:**
- `.proposeTeam(nodeID: String, path: String, depth: Int, chain: [String])` — emitted by `onCompleted` when an orchestrator session finishes. The node stays `.running`. Before emitting, the engine checks depth: if `depth + 1 > (resolved.maxDepth ?? 2)` it instead `handleFailure`s the node ("maxDepth N exceeded", non-retryable) and does not propose. `depth`/`chain` are the engine's own (`self.depth`, `self.chain`), threaded so the manager can bound the child.
- `.startProposedRun(nodeID: String, childRunID: UUID, depth: Int, chain: [String])` — emitted by `.gateApproved` when the gated node is an orchestrator (instead of the normal succeed+advance). The node stays `.running`.

**New `EngineEvent` cases (manager → engine):**
- `.teamProposed(nodeID: String, childRunID: UUID)` — after a successful parse+materialize: engine sets `run.update(nodeID){ $0.childRunID = childRunID; $0.status = .awaitingGate }`, `run.status = .paused`, returns `[.awaitGate(nodeID:)]` (same as a manual gate).
- `.teamInvalid(nodeID: String, reason: String)` — on parse error or cycle: engine runs `handleFailure(def, resolved:, reason:, retryable: true)` so `onFailure` applies (a parse error is worth retrying — the re-run may emit valid YAML; a cycle is not, but keeping it retryable is harmless because a re-run emitting the same cyclic name re-fails and the retry cap terminates it).

**`.gateApproved` branch.** In the engine's `.gateApproved` handler, if the node is an orchestrator with a `childRunID`, return `[.startProposedRun(nodeID:, childRunID: node.childRunID!, depth: self.depth, chain: self.chain)]` and set `run.status = .running` (node stays `.running`, child pending). Otherwise the existing manual-gate behavior (node `.succeeded`, `advance()`) is unchanged.

**`.gateRejected`** is unchanged in the engine (node `.failed`, run `.failed`, `.nodeFailed`). The manager adds preview-child cleanup (§5).

### 4. Orchestrator prompt seeding

Reuses `buildPrompt`/`buildSystemPrompt` verbatim, with one addition for `.orchestrator` nodes: the engine appends an instruction to `buildPrompt` naming the exact team path, e.g.:

> "Design a team of workflow steps to accomplish this. Write the team as a workflow YAML document (`name`, `nodes: [...]` in the standard schema) to the absolute path `<teamPath>`. Do not implement the work yourself. Then call `helm_complete`."

The node's authored `recipe.prompt` (the task to plan for) precedes this. `{{var}}` substitution and the mandatory `helm_complete` contract are unchanged.

### 5. Manager: parse, materialize, gate, cleanup

**On `.proposeTeam(nodeID, path, depth, chain)`:**
1. Read `path`; `WorkflowParser.parse(yaml:)` → `childDoc`, or capture the error.
2. If parse throws, or `chain.contains(childDoc.name)` (cycle): `interpret(engine.handle(.teamInvalid(nodeID:, reason:)), runID:)`.
3. Otherwise materialize the **preview**:
   - `childRunID = UUID()`.
   - `documents[childRunID] = childDoc`.
   - `runs[childRunID] = WorkflowRun(id: childRunID, workflowName: childDoc.name, …, runDir: <projectRoot>/.helm/runs/<childRunID>, inputs: [:], status: .paused, nodeRuns: childDoc.nodes.map { NodeRun(nodeID: $0.id, status: .proposed) })`.
   - `subRunParent[childRunID] = SubRunLink(parentRunID: runID, parentNodeID: nodeID)`.
   - Record the proposal keyed by `childRunID`: `(depth, chain)` (needed at approval to bound the child). `childDoc` is already in `documents[childRunID]`.
   - The preview run is **in-memory only** (not persisted via `RunStore` — it is reconstructable from the team file on rehydrate, §7).
   - `interpret(engine.handle(.teamProposed(nodeID:, childRunID:)), runID:)`.

**On `.startProposedRun(nodeID, childRunID, depth, chain)`:** call
`startRun(document: documents[childRunID]!, projectRoot: <orchestrator run's projectRoot>, inputs: [:], runID: childRunID, depth: depth + 1, chain: chain + [documents[childRunID]!.name])`.
`startRun` replaces the preview run at `childRunID` with a fresh live run (nodes `.pending`) and builds its engine; `subRunParent[childRunID]` is already set. The child's nodes then schedule and launch, incrementing the root's `agentsLaunched` (slice C). Child completion → `notifyParentIfTerminal` → `.subRunFinished(childRunID, success)` → the orchestrator node finalizes (existing path).

**On reject** (`rejectGate` for an orchestrator node): after the engine's `.gateRejected`, drop the preview child — remove `runs[childRunID]`, `documents[childRunID]`, `subRunParent[childRunID]`, and the proposal record. (The orchestrator run is `.failed` regardless; this just avoids a dangling preview.)

### 6. Rendering — reuse the inline sub-graph

- Add `NodeRunStatus.proposed`. Update the exhaustive switches in `WorkflowStatus.color` (amber — `Theme.warn`, matching the gate/await palette) and `WorkflowStatus.label` (e.g. "proposed", with a `⚙`-style glyph in the node card if the card shows one).
- Relax `WorkflowGraphCanvas.nestedGraph`'s guard from `node.type == .workflow` to `node.type == .workflow || node.type == .orchestrator`. With `documents[childRunID]`/`runs[childRunID]` populated at propose time, the existing `childRun`/`childNodes` closures render the proposed team inline as `.proposed` cards before approval, and as `.running`/`.succeeded` cards after — one code path.

### 7. Rehydration

An orchestrator node persisted as `.awaitingGate` has a `childRunID` but its preview child (in-memory only) is gone after a relaunch. The team file is still on disk at the recomputed `teamPath` (`<run.runDir>/team-<nodeID>.yaml`). So at the end of `rehydrate`, for each orchestrator node in `.awaitingGate` with a `childRunID`, the manager re-parses its `teamPath` and re-materializes the preview (`documents`/`runs`/`subRunParent`/proposal) under the **same** `childRunID`. Approval then works post-relaunch. If the team file is missing/invalid at rehydrate (unexpected), leave the node `.awaitingGate` with no preview (approval no-ops); no crash.

### 8. Guardrails (inherited, no new code)

- **Agent budget:** the approved team runs via `startRun` linked through `subRunParent`, so each team member's `.launch` increments the *root* run's `agentsLaunched` and is capped by `agentCap[root]` (slice C). An orchestrator whose team fans out past the cap trips `haltSubtreeForBudget`.
- **Depth/cycle:** the orchestrator's own depth check (§3) plus `chain + [teamName]` threaded into the child's `startRun` bound an orchestrator that proposes a team containing another orchestrator (or a `.workflow`/`.orchestrator` that recurses).

## Edge cases

- **Missing team file / empty file / malformed YAML / schema-invalid** → parse throws → `.teamInvalid` → `onFailure`.
- **Team names the same workflow in `chain`** (cycle) → `.teamInvalid`.
- **`depth + 1 > maxDepth`** at completion → node fails before proposing (never materializes a team it couldn't run).
- **Empty team (zero nodes)** parses to a document with no nodes; on approval the child run finalizes immediately (nothing to do) → orchestrator node `.succeeded`. Acceptable.
- **Reject after relaunch** with a re-materialized preview → same cleanup path.
- **In-flight team sessions on a budget breach** → the whole subtree tears down (slice C), orchestrator node ends under a `.failed`/`.cancelled` run.
- **Approve when the preview is absent** (rehydrate couldn't find the file) → `.startProposedRun` has no `documents[childRunID]`; the manager cleanly **fails** the node via `.subRunFinished(childRunID, success: false)`, which routes through `onFailure` (default: node `.failed`) rather than stranding it forever `.awaitingGate`.

## Known limitation (deferred — follow-up before the feature is "relaunch-safe")

- **An approved, in-flight orchestrator team does not survive an app relaunch.** A `.workflow` child run rehydrates because `AppState.rehydrateWorkflowRuns` resolves its document by name via `WorkflowResolver`. An orchestrator team's `name` is LLM-authored and resolvable nowhere except the on-disk `team-<nodeID>.yaml`, which only the *gated* rematerialization (§7) reads. Once approved and running, the team's document can't be name-resolved on relaunch, so the child run is silently skipped and its parent orchestrator node stays `.running`. D1 delivers relaunch-safety for the **gated** state only (§7). The fix (persist the team document alongside the child's `run.json` and have `AppState`/`WorkflowManager` prefer it over name-resolution) is a scoped follow-up, not part of D1.

## Testing

**Engine (XCTest, pure):**
- Orchestrator session completion emits `.proposeTeam(nodeID:, path:, depth:, chain:)` with `path == <runDir>/team-<nodeID>.yaml`; node stays `.running`.
- `.teamProposed` → node `.awaitingGate`, run `.paused`, emits `.awaitGate`; the node's `childRunID` is set.
- `.teamInvalid` → routes through `handleFailure` (with `onFailure: .skip`, node `.skipped`; default, node `.failed`).
- `.gateApproved` on an orchestrator node → `.startProposedRun(nodeID:, childRunID:, depth:, chain:)`, run `.running`; on a plain manual-gate node → existing succeed+advance (unchanged).
- Completion with `depth + 1 > maxDepth` → node fails, no `.proposeTeam`.

**Manager (XCTest, fake launcher, real `WorkflowParser`):**
- A valid team file → `.proposed` child materialized (nodes `.proposed`), orchestrator `.awaitingGate`; approve → child run starts, its session launches and counts toward the root `agentUsage`; child completes → orchestrator `.succeeded`.
- Reject → preview child removed (`run(id: childRunID) == nil`), orchestrator node `.failed`.
- Missing/invalid team file → orchestrator node `.failed` (default `onFailure`); with `onFailure: .skip` → `.skipped`.
- A team whose members would exceed the root `maxAgents` → `haltSubtreeForBudget` fires (root `.failed`).
- Rehydrating a run with an orchestrator `.awaitingGate` (team file on disk) re-materializes the preview so approve still starts the child.

**UI:** `.proposed` cards + inline rendering are build-verified + manual (no snapshot infra), per Phase 1C convention.

## Touch points (files)

- `Sources/HelmCore/Workflow/WorkflowValidator.swift` — allow `.orchestrator`, require a recipe.
- `Sources/HelmCore/Workflow/WorkflowRun.swift` — `NodeRunStatus.proposed`.
- `Sources/HelmCore/Workflow/SessionLauncher.swift` — `EngineEffect.proposeTeam`/`.startProposedRun`; `EngineEvent.teamProposed`/`.teamInvalid`.
- `Sources/HelmCore/Workflow/WorkflowEngine.swift` — orchestrator branch in `onCompleted` (depth check + `.proposeTeam` + team-path in the prompt), `.teamProposed`/`.teamInvalid` handlers, orchestrator branch in `.gateApproved`.
- `Sources/HelmCore/Workflow/WorkflowManager.swift` — `.proposeTeam`/`.startProposedRun` handling, proposal state, reject cleanup, rehydrate re-materialization.
- `Sources/Helm/Views/Workflow/WorkflowStatus.swift` — `.proposed` color/label.
- `Sources/Helm/Views/Workflow/WorkflowGraphCanvas.swift` — `nestedGraph` accepts `.orchestrator`.
- Tests under `Tests/HelmCoreTests/Workflow/`.
