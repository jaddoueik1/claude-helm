# `onFailure` policies (halt / skip / retry) for workflow-node failures (Phase 2, slice A)

**Date:** 2026-07-05
**Status:** Approved (design)
**Parent design:** [`2026-07-01-helm-workflow-engine-design.md`](./2026-07-01-helm-workflow-engine-design.md) — Phase 2 roadmap; the `NodeRun` state machine already anticipates `onFailure: halt | skip | retry(n)`.
**Builds on:** [`2026-07-02-workflow-nested-run-node-design.md`](./2026-07-02-workflow-nested-run-node-design.md) — the `.workflow` node, whose failures this governs.

## Problem

When a workflow node fails, the engine unconditionally sets `run.status = .failed` (halt). The
`OnFailure` enum (`.halt | .skip | .retry(Int)`) and `NodeRunStatus.skipped` already exist and
`ParamSet.onFailure` is already parsed, but nothing consults the policy. So an author cannot say
"retry this flaky nested build twice" or "if this optional branch fails, skip it and keep going."

## Scope

Today, **only `.workflow` nodes can actually fail** in the engine: guard failures in
`workflowEffect` (maxDepth, cycle) and nested-run failures surfaced via
`.subRunFinished(success: false)` (the child run failed, or the manager's `startSubRun` hit
workflow-not-found / missing-required-param and called `failParent`). Session-node completion always
succeeds (outputs are best-effort), and gate rejection is a deliberate user action. So this slice
applies the policy to **`.workflow`-node failures only**. Gate rejection stays `halt`; session nodes
remain unable to fail (unchanged). The policy machinery is reusable: when a session-failure path is
added later (its own slice), it plugs into the same funnel.

## Non-goals

- A session-failure event (session dies without calling `helm_complete`) — separate slice.
- Changing gate-rejection semantics (stays halt).
- Retry backoff/delay — retries are immediate.

## Design

### 1. The failure funnel — `WorkflowEngine.handleFailure`

Both `.workflow` failure sites route through one new method:

```swift
private func handleFailure(_ def: NodeDef, resolved: ParamSet, reason: String) -> [EngineEffect]
```

It takes a `retryable: Bool = true` flag (deterministic guard failures pass `false`), reads the node's
attempt count (`run.nodeRun(id: def.id)?.attempts ?? 0`), and switches on `resolved.onFailure ?? .halt`:

- **`.retry(n)` with `retryable && attempts < n`** → `return launchEffect(for: def)` — a fresh attempt.
  `workflowEffect` bumps `attempts` (and sets `resolvedParams`) at its **top**, before the guards, so
  every launch attempt — including one that trips a guard — advances the counter. For a `.workflow`
  node a retry re-runs `workflowEffect`, minting a fresh nested run.
  **Deterministic guards are non-retryable:** maxDepth/cycle failures pass `retryable: false`, so a
  `retry` policy on such a guard falls through to halt rather than relaunching into the same
  guaranteed-to-fail guard (which would recurse indefinitely — retrying a structural error is
  pointless). Only the async nested-run failure (`.subRunFinished`) is retryable.
- **`.skip`** → mark the node `.skipped` (`error = reason`, set `startedAt` if nil, `endedAt = now`)
  and return `[]`. **It does NOT call `advance()`** — see the re-entrancy note below. Skip
  propagation + finalization happen in `advance()` (batch path) or via an explicit `advance()` in the
  event path.
- **`.halt` OR `.retry(n)` with `attempts >= n`** → mark the node `.failed` (`error = reason`,
  `endedAt = now`), set `run.status = .failed`, `return [.nodeFailed(nodeID: def.id, reason: reason)]`.
  This is byte-equivalent to today's halt path.

**Re-entrancy — why skip must not advance from `handleFailure`:** `workflowEffect` (and thus
`handleFailure` for a guard failure) runs *inside `advance()`'s batch loop*. If the skip branch called
`advance()`, that inner `advance()` would launch the outer loop's not-yet-processed pending siblings,
and the outer loop would then launch them again — a double-launch. So `handleFailure` only mutates
node state; continuation is the caller's job.

**Call sites:**
- `workflowEffect`'s current inline `fail(_:)` (for maxDepth/cycle) is replaced by
  `return handleFailure(def, resolved: resolved, reason: msg)`. A skip returns `[]` into the batch
  loop; `advance()`'s post-loop step (§3) propagates and finalizes it exactly once.
- The `.subRunFinished(success: false)` arm of `handle(_:)` (an *event*, not mid-batch) becomes:
  ```swift
  childRunToNode[childRunID] = nil
  let resolved = run.nodeRun(id: nodeID)?.resolvedParams ?? ParamSet()
  let effects = handleFailure(def, resolved: resolved, reason: "nested workflow failed")
  // Skip left the run running with a newly-skipped node — advance to propagate + finalize.
  // Halt set run.status = .failed (advance would no-op). Retry returns a fresh .startSubRun.
  return run.status == .running ? effects + advance() : effects
  ```
  (the `childRunToNode` entry is cleared first, as today; `resolvedParams` were stored at launch, so
  no re-resolution is needed).

### 2. Skip cascade — `WorkflowEngine.propagateSkips`

```swift
private func propagateSkips() {
    var changed = true
    while changed {
        changed = false
        let skipped = Set(run.nodeRuns.filter { $0.status == .skipped }.map(\.nodeID))
        for def in document.nodes where run.nodeRun(id: def.id)?.status == .pending {
            if def.needs.contains(where: { skipped.contains($0) }) {
                run.update(def.id) { $0.status = .skipped; $0.error = "upstream skipped"; $0.endedAt = Date() }
                changed = true
            }
        }
    }
}
```

A still-`pending` node whose any dependency is `.skipped` becomes `.skipped`, to a fixpoint (so
skips cascade transitively). Only `.skipped` deps trigger a cascade; a `.failed` dep means the run
already halted (advance bails at its terminal guard). Called at the top of `advance()`.

### 3. Terminal-status logic — `WorkflowEngine.advance`

`advance()` (which already guards `run.status == .running || .paused` at entry) is restructured:

1. `propagateSkips()` — cascade any skips from prior rounds before scheduling.
2. Compute `completed` (`.succeeded` set), `runnable` via `WorkflowScheduler.runnable`, and
   `pending = runnable ∩ .pending`.
3. If `pending` is non-empty: run the batch loop (§4). If `run.status == .failed` after it, return the
   effects. Otherwise `propagateSkips()` again (a node just skipped in this batch cascades to its
   dependents), then fall through to the terminal check (4) and append any `.finished`.
4. **Terminal check** — if **no node is active** (`.pending`/`.running`/`.blocked`/`.awaitingGate`):
   - any `.failed` → `run.status = .failed`, append `[.finished(success: false)]`;
   - else any `.skipped` → `run.status = .completedWithSkips`, append `[.finished(success: true)]`;
   - else → `run.status = .succeeded`, append `[.finished(success: true)]`.
   If a node is still active, append nothing (paused at a gate, or running nodes still in flight).

This replaces the current `completed.count == document.nodes.count` check; for the all-succeed case it
is equivalent (no failed, no skipped → `.succeeded`). Because a batch-loop skip returns `[]` (not a
re-entrant `advance()`), the post-loop `propagateSkips()` + terminal check are the single place batch
skips get cascaded and the run finalized — no double-launch.

### 4. Engine effect-shape refactor

`launchEffect(for:) -> EngineEffect` and `workflowEffect(for:resolved:) -> EngineEffect` become
`-> [EngineEffect]`:
- `.session` path → `[.launch(NodeLaunch(...))]`.
- `.workflow` success path → `[.startSubRun(SubRunLaunch(...))]`.
- guard failure → `handleFailure(..., retryable: false)` (returns `[]` for skip, `[.nodeFailed]` for
  halt; a retry policy on a deterministic guard degrades to halt — no relaunch). `workflowEffect`
  bumps `attempts`/`resolvedParams` at its top so a guard-halted node's state matches a launched one.

`advance()`'s batch loop becomes:

```swift
var effects: [EngineEffect] = []
for def in pending {
    effects.append(contentsOf: launchEffect(for: def))
    if run.status == .failed { break }
}
return effects
```

`RunStatus` gains a new case:

```swift
public enum RunStatus: String, Codable, Sendable {
    case running, paused, succeeded, failed, cancelled, completedWithSkips
}
```

`.completedWithSkips` persists in `run.json` (synthesized Codable). Old run.json never contains it;
new runs only.

### 5. Manager — treat `completedWithSkips` as terminal success

`WorkflowManager.notifyParentIfTerminal` must recognize the new terminal status:

```swift
guard let run = run(id: runID),
      run.status == .succeeded || run.status == .failed
        || run.status == .cancelled || run.status == .completedWithSkips,
      let parent = subRunParent[runID] else { return }
...
interpret(parentEngine.handle(.subRunFinished(childRunID: runID,
    success: run.status == .succeeded || run.status == .completedWithSkips)), runID: parent.parentRunID)
```

So a nested run that skipped a branch still completes the parent's `.workflow` node and binds its
outputs. `cancelRun` (guards `.running`/`.paused`), `relinkSubRuns` (guards `.running`/`.paused`),
and `AppState.rehydrateWorkflowRuns` (keeps `.running`/`.paused`) already exclude terminal statuses,
so `.completedWithSkips` is correctly non-cancellable and not rehydrated — no change needed there,
but each of those call sites is re-verified during implementation.

### 6. UI

`WorkflowStatus` (the SwiftUI status→color/label helper) gains:
- a run-level color + label for `.completedWithSkips` (e.g. amber, "done · skips");
- a node-level color + glyph for `.skipped` (e.g. muted, "⊘ skipped") if not already present.

Run lists (`WorkflowsMissionControlView`, `WorkflowsTabView`) and the run header render the new run
status. Manual-verified (no snapshot infra), per Phase 1C convention.

## Known limitations (documented, accepted)

- **Retry supersedes the child link.** Each retry of a `.workflow` node launches a fresh nested run
  and repoints `NodeRun.childRunID` to the newest attempt; a prior *failed* attempt remains a
  terminal `WorkflowRun` that is no longer referenced by any node's `childRunID`, so `isSubRun`'s
  fallback no longer hides it and it may appear as a standalone row in top-level lists. Acceptable
  for the retry edge (n > 1 on a `.workflow` node whose nested run actually fails). Tracking an
  attempt-history list is deferred.
- **Guard failures are deterministic and non-retryable:** a maxDepth/cycle guard failure passes
  `retryable: false`, so a `retry` policy on it degrades straight to halt (retrying a structural error
  would just re-fail — and, since the guard fails before a real launch, previously recursed
  indefinitely). `skip` on a guard failure is still meaningful ("if this nested workflow can't be
  found/run, skip this branch").

## Testing

**Engine (pure, XCTest):**
- `retry(2)` whose sub-run fails twice → node `.failed` + run `.failed` after exactly 2 attempts
  (assert `attempts == 2`, no third `.startSubRun`).
- `retry(2)` whose sub-run fails once then succeeds → node `.succeeded`, run advances.
- `skip` whose sub-run fails → node `.skipped`; a dependent that needs it is cascade-`.skipped`; an
  independent branch still runs; run finalizes `.completedWithSkips`.
- `skip` cascade is transitive (A skipped → B needs A → C needs B: B and C both `.skipped`).
- `halt` (default and explicit) → unchanged: node `.failed`, run `.failed` (existing tests still pass).
- A run with only successes still ends `.succeeded` (terminal-logic refactor is behavior-preserving).

**Manager (XCTest, fake launcher):**
- A nested run that ends `.completedWithSkips` notifies the parent as success → parent's `.workflow`
  node `.succeeded`, downstream launches.
- (Regression) existing cancel/rehydrate/hide tests still pass with the new terminal status in the
  guards.

**UI:** manual-verified; the pure `WorkflowStatus` color/label mapping for `.completedWithSkips` and
`.skipped` can carry a tiny unit assertion if the helper is in HelmCore (verify during implementation;
otherwise manual).

## Touch points (files)

- `Sources/HelmCore/Workflow/WorkflowRun.swift` — `RunStatus.completedWithSkips`.
- `Sources/HelmCore/Workflow/WorkflowEngine.swift` — `handleFailure`, `propagateSkips`, `advance`
  terminal logic, `launchEffect`/`workflowEffect` return `[EngineEffect]`, `.subRunFinished(false)`
  funnel.
- `Sources/HelmCore/Workflow/WorkflowManager.swift` — `notifyParentIfTerminal` terminal set +
  success mapping.
- `Sources/Helm/Views/Workflow/…` — `WorkflowStatus` color/label for `.completedWithSkips` /
  `.skipped`; run lists/header render it.
- Tests under `Tests/HelmCoreTests/Workflow/`.
