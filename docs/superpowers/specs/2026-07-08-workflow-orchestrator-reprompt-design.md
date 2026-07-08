# Orchestrator reject → re-prompt (revise loop) — Phase 2, slice D2a

**Date:** 2026-07-08
**Status:** Approved (design)
**Parent:** a D2 follow-up to [`2026-07-07-workflow-orchestrator-node-design.md`](./2026-07-07-workflow-orchestrator-node-design.md) (D1, the gated orchestrator). D1 deferred "reject → re-prompt" to D2; this slice delivers it.

## Problem

At an orchestrator's proposed-team gate, D1 offers only Approve (run the team) and Reject (fail the
node). There is no way to **iterate**: if the proposed team is close but wrong, the user must reject
(dead-ending the orchestrator) and re-run the whole workflow to try again. The orchestrator's value —
human-in-the-loop team design — is blunted without a revise loop.

## Scope (D2a)

Add a third gate action, **Revise**, and route Reject through `onFailure`:

- **Approve** → run the team (D1, unchanged).
- **Revise(feedback)** → re-run the orchestrator's session with the user's feedback (and a pointer to
  its previous proposal) so it proposes a **revised** team; back to the gate. A human-gated loop.
- **Reject** → the orchestrator step failed; apply `onFailure` (`halt` fails the run — the D1 default
  behavior; `skip` skips the orchestrator so the rest of the workflow continues; `retry` re-proposes).

## Non-goals (this slice)

- **Inline team editing** at the gate (D2d — edit the proposed graph directly rather than via feedback).
- **Budget/cost projection** at the gate (D2c).
- **An automatic revise cap.** The loop is human-gated (each revise requires a human action), so it's
  naturally bounded — no machine cap needed. The user ends it by Approving or Rejecting.
- **Changing plain manual-gate reject** (`.session`/`.workflow` nodes) — those keep the existing
  hard-fail `.gateRejected`. Only the orchestrator's reject routes through `onFailure`.
- **Feedback accumulation.** `NodeRun.rejectionFeedback` holds the **latest** feedback (a later Revise
  overwrites); the orchestrator also sees its prior team on disk, so full history isn't needed.

## Design

### 1. State machine (orchestrator, at `.awaitingGate`)

```
awaitingGate ──Approve────────▶ running (child team runs)                         [D1]
             ──Revise(fb)─────▶ running (session re-runs w/ fb) ──▶ .proposeTeam ──▶ awaitingGate  ⟲
             ──Reject─────────▶ handleFailure(onFailure):  halt → node+run .failed
                                                            skip → node .skipped, run advances
                                                            retry → re-launch (re-propose)
```

### 2. New model field — `NodeRun.rejectionFeedback: String?`

Carries the latest Revise feedback (defaulted `nil`; synthesized `Codable`; an `Optional`, so old
`run.json`/`document.yaml` still decode). Set by `.reviseTeam`; read by `buildPrompt`; persisted (so a
relaunch mid-revise retains provenance — though the re-launched session already captured it in its
prompt). **Cleared on `.gateApproved`** — once the human approves a proposal, the "was rejected"
narrative no longer applies, so a later runtime failure + `onFailure: retry` re-launch must not re-inject
stale feedback claiming the (approved) team was rejected.

### 3. Engine (pure) — two new events

**`.reviseTeam(nodeID: String, feedback: String)`** (manager → engine):
```
guard node(nodeID)?.type == .orchestrator,
      run.nodeRun(id: nodeID)?.status == .awaitingGate,
      let def = node(nodeID) else { return [] }
run.update(nodeID) { $0.rejectionFeedback = feedback }
run.status = .running
return launchEffect(for: def)
```
`launchEffect` (unchanged) takes the session path for an orchestrator: it resets `childRunID = nil`
(re-plan), bumps `attempts`, appends a fresh `sessionID`, sets the node `.running`, and builds the
prompt. Because `buildPrompt` is called inside `launchEffect` *after* `rejectionFeedback` is set, the
feedback is threaded into the new session's prompt. The session then completes → `.proposeTeam` → a new
preview → `.awaitingGate` (the existing D1 propose path).

**`.rejectTeam(nodeID: String)`** (manager → engine):
```
guard let def = node(nodeID), run.nodeRun(id: nodeID)?.status == .awaitingGate else { return [] }
run.status = .running   // resume from the paused gate (like .gateApproved) so a skip/retry advances
let resolved = run.nodeRun(id: nodeID)?.resolvedParams ?? ParamSet()
let effects = handleFailure(def, resolved: resolved, reason: "team rejected")
return run.status == .running ? effects + advance() : effects
```
Mirrors `.teamInvalid`'s shape, but guards `.awaitingGate` (reject fires from the gate, not while
`.running`) — which is exactly why `.teamInvalid` can't be reused (its guard requires `.running`).
`handleFailure` applies `onFailure`: default `halt` → node + run `.failed` (identical to D1's reject);
`skip` → node `.skipped`, then `advance()` propagates/finalizes; `retry` → a fresh `launchEffect`
(re-propose).

### 4. `buildPrompt` — thread the feedback

For an orchestrator node whose `NodeRun.rejectionFeedback` is set (non-empty), append after the standard
team-writing instruction:

> "Your PREVIOUS proposal (at `<teamPath>`) was rejected with this feedback: `<feedback>`. Read that
> file, revise the team accordingly, and write the updated YAML to the same path."

The prior `team-<nodeID>.yaml` is **not** deleted between proposals, so this is a genuine revise. On the
first proposal `rejectionFeedback` is `nil`, so the block is absent.

### 5. Manager — `reviseGate` + `rejectGate` routing

**New `reviseGate(runID: UUID, nodeID: String, feedback: String)`:**
```
guard let engine = engines[runID] else { return }
let childID = run(id: runID)?.nodeRun(id: nodeID)?.childRunID
if let childID { discardProposal(childID) }        // drop the rejected preview first
interpret(engine.handle(.reviseTeam(nodeID: nodeID, feedback: feedback)), runID: runID)
```
The old preview is discarded, then the session re-launches (which resets the node's `childRunID`, so it
no longer references the dropped preview).

**`rejectGate`** gains an orchestrator branch that routes through `onFailure` (the plain-gate path is
unchanged):
```
public func rejectGate(runID: UUID, nodeID: String) {
    guard let engine = engines[runID] else { return }
    let isOrchestrator = documents[runID]?.nodes.first { $0.id == nodeID }?.type == .orchestrator
    let childID = run(id: runID)?.nodeRun(id: nodeID)?.childRunID
    if isOrchestrator {
        if let childID { discardProposal(childID) }
        interpret(engine.handle(.rejectTeam(nodeID: nodeID)), runID: runID)
    } else {
        interpret(engine.handle(.gateRejected(nodeID: nodeID)), runID: runID)
    }
}
```

### 6. UI — gate box gains Revise (orchestrator only)

`NodeInspectorView`'s `gateBox` (shown at `.awaitingGate`) gains, **only when the gated node is an
orchestrator** (`document.nodes.first { $0.id == nodeID }?.type == .orchestrator`):
- a multiline feedback `TextField` (reusing the `TextField(..., axis: .vertical)` pattern from
  `WorkflowBuilderSheet`), bound to an inspector `@State` string;
- a **Revise** button, disabled while the feedback is empty, calling a new `onRevise: (String) -> Void`
  closure with the feedback.

Approve / Reject are unchanged for all nodes. `WorkflowRunView` wires `onRevise` to
`app.workflows.reviseGate(runID:nodeID:feedback:)`.

## Edge cases

- **Revise with empty feedback** — the Revise button is disabled, so this can't happen from the UI;
  `reviseGate` still works if called with `""` (the prompt just omits the feedback block).
- **Reject with default `onFailure`** — `handleFailure` halts → node + run `.failed`, preview discarded:
  identical to D1's reject (backward compatible). The D1 test `testOrchestratorRejectDiscardsProposal`
  still holds.
- **Reject with `onFailure: skip`** — the orchestrator node is `.skipped` and the run continues
  (`advance()` propagates); downstream nodes needing the orchestrator's outputs skip too.
- **Reject with `onFailure: retry`** — re-launches the orchestrator session (a re-propose). `.rejectTeam`
  does not clear `rejectionFeedback`, so if a prior Revise had set feedback it is still carried into this
  re-propose — acceptable (the proposal *was* just rejected, and the carried text is the user's genuine
  most-recent instruction). Uncommon config; harmless.
- **Revise then relaunch (app restart)** mid-re-run — the re-launched session already carried the
  feedback in its prompt; `rejectionFeedback` persists as provenance. The running session rehydrates and
  completes normally (D2b sidecar makes the run relaunch-safe).
- **Revise loop, unbounded** — human-gated; each iteration needs a human Revise. To abandon, the user
  Rejects (onFailure) or cancels the run.

## Testing

**Engine (XCTest, pure):**
- `.reviseTeam(nodeID, "add tests")` from `.awaitingGate` → returns `.launch`; node `.running`, run
  `.running`; the launched prompt contains the feedback and the team path; `rejectionFeedback` is set.
- A `.reviseTeam` re-launch's session completion → `.proposeTeam` again (the loop re-proposes).
- `.rejectTeam` from `.awaitingGate` → default `onFailure` fails the node + run; with `onFailure: .skip`
  → node `.skipped`.
- `.reviseTeam`/`.rejectTeam` are no-ops when the node isn't `.awaitingGate` (guarded).

**Manager (XCTest, fake launcher, real parser):**
- Full loop: propose → `reviseGate(feedback)` (old preview discarded — `run(id: oldChildID) == nil`, a
  new orchestrator session launched) → write a revised team → complete → new `.proposed` preview → approve
  → the revised team runs.
- `rejectGate` on an orchestrator with `onFailure: .skip` → orchestrator `.skipped`, run not `.failed`
  (contrast the default: `.failed`), preview discarded.

**UI:** the gate box's Revise button + feedback field are build-verified + manual (no snapshot infra),
per Phase 1C convention.

## Touch points (files)

- `Sources/HelmCore/Workflow/WorkflowRun.swift` — `NodeRun.rejectionFeedback`.
- `Sources/HelmCore/Workflow/SessionLauncher.swift` — `EngineEvent.reviseTeam`/`.rejectTeam`.
- `Sources/HelmCore/Workflow/WorkflowEngine.swift` — `.reviseTeam`/`.rejectTeam` handlers; feedback in
  `buildPrompt`.
- `Sources/HelmCore/Workflow/WorkflowManager.swift` — `reviseGate`; `rejectGate` orchestrator branch.
- `Sources/Helm/Views/Workflow/NodeInspectorView.swift` — Revise button + feedback field (orchestrator).
- `Sources/Helm/Views/Workflow/WorkflowRunView.swift` — wire `onRevise` → `reviseGate`.
- Tests under `Tests/HelmCoreTests/Workflow/`.
