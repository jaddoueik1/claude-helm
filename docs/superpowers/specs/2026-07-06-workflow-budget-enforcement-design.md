# Subtree agent-budget enforcement + live usage meter (Phase 2, slice C)

**Date:** 2026-07-06
**Status:** Approved (design)
**Parent design:** [`2026-07-01-helm-workflow-engine-design.md`](./2026-07-01-helm-workflow-engine-design.md) — "Budget is a clamp… bounded by `budget.maxAgents`/`budget.tokens` across the subtree… a live budget meter."
**Builds on:** [`2026-07-02-workflow-nested-run-node-design.md`](./2026-07-02-workflow-nested-run-node-design.md) (the nested-run subtree this budget spans) and [`2026-07-05-workflow-onfailure-policies-design.md`](./2026-07-05-workflow-onfailure-policies-design.md) (budget breach deliberately bypasses `onFailure`).

## Problem

`Budget { maxAgents: Int?, tokens: Int? }` (on `ParamSet.budget`) is parsed, serialized, and resolved
as an opaque unit, but **never read** by the engine, manager, scheduler, or UI — it is inert. There is
no cap on how many Claude sessions a run (or a nested-workflow subtree) spins up, and no visibility
into a run's live resource use. Helm already parses exact per-session token usage
(`TranscriptParser.usageSummary(fileURL:)` → `UsageSummary`, keyed by the session id that names the
transcript), but nothing consumes it.

## Scope

- **Enforce `maxAgents`** hard, across a run's whole **subtree** (the root run + every nested
  `.workflow` run beneath it). An agent = one launched Claude session.
- **Halt on breach:** a launch that would exceed the cap fails the root run (bypassing `onFailure`).
- **Display tokens** live in a header meter (from transcript usage) — observability only.

## Non-goals (this slice)

- **Token enforcement.** Tokens are displayed, not capped (the spec's own open question flags
  transcript-timing for mid-run token caps; token caps land with the orchestrator, slice D, where
  fan-out makes them critical).
- **Estimated cost.** No model→price table exists; building/maintaining one is deferred.
- **Per-node sub-budgets.** A single cap from the root workflow governs the whole subtree; a
  `.workflow` node clamping its own nested subtree tighter (`Budget.clamped(to:)`) is a follow-up.
- **Pre-run projection** of a proposed team (an orchestrator/slice-D feature — no proposed team exists
  without D).
- A **Pause** control (a separate Phase 2 item; breach halts, it does not pause).

## Design

### 1. Budget source & agent semantics

- The cap is the **root workflow's `document.defaults.budget.maxAgents`**. One cap per root run; it
  bounds the entire subtree. `nil` ⇒ no enforcement. A `budget` set on an individual *node* (rather
  than `defaults`) is **ignored this slice** — per-node sub-budgets are a deferred follow-up (see
  Non-goals); only the root workflow's `defaults.budget` governs.
- An **agent = one launched session**. Retries append a new session id
  (`NodeRun.sessionIDs: [String]`), so each retry counts as another agent. The subtree agent count =
  total sessions launched across the root run and all descendant runs.

### 2. Enforcement + breach — entirely in `WorkflowManager` (no engine change)

New manager state, keyed by **root** run id:
```swift
private var agentCap: [UUID: Int] = [:]          // maxAgents cap (roots only)
private var agentsLaunched: [UUID: Int] = [:]    // sessions launched in the subtree
```

- **Cap set at root launch.** `startRun(...)` sets `agentCap[runID]`/`agentsLaunched[runID]` only for a
  **root** run (`depth == 0`): `agentCap[runID] = document.defaults.budget?.maxAgents`,
  `agentsLaunched[runID] = 0`. Sub-runs (`depth > 0`) get no cap of their own — their agents count
  toward the root's cap.
- **Root resolution.** `rootRunID(_ runID)` walks `subRunParent` up to the run with no parent.
- **The chokepoint.** In `interpret(_:runID:)`'s `.launch` case, before materializing the session:
  ```
  let root = rootRunID(runID)
  if let cap = agentCap[root], (agentsLaunched[root] ?? 0) >= cap {
      haltSubtreeForBudget(root: root, breachRunID: runID, nodeID: nodeLaunch.nodeID,
                           reason: "budget exceeded: maxAgents \(cap)")
      return   // stop processing this batch; the subtree is torn down
  }
  agentsLaunched[root, default: 0] += 1
  sessionInfo[nodeLaunch.sessionID] = SessionInfo(...)   // unchanged
  launcher.launch(nodeLaunch)
  ```
  The refused session is never registered in `sessionInfo` and never launched; `agentsLaunched` is not
  incremented for it.
- **`haltSubtreeForBudget(root:breachRunID:nodeID:reason:)`** (bypasses `onFailure` — an unconditional
  hard stop, so it can never retry into more agents):
  1. Drop `engines[rid]` for every run in the subtree (root + descendants via BFS over
     `subRunParent`), so nothing advances further.
  2. `sync(breachRunID)` to capture current node state, then mark the breaching node `.failed`
     (`error = reason`, `endedAt`) in `runs[breachRunID]`.
  3. Set each subtree run's status: **root → `.failed`** (`run.error = reason`), the **breaching run →
     `.failed`**, **all other descendants → `.cancelled`**; clear their `subRunParent` links; persist
     (`RunStore.save`) and fire `onRunChanged` for each.
  Already-running sessions (agents already launched) keep running — same as cancel semantics; their
  late completions are no-ops (engine dropped, run terminal).

Budget breach does **not** route through the engine's `handleFailure`/`onFailure` — it is a manager
teardown of the whole subtree.

### 3. New model field — `WorkflowRun.error: String?`

`WorkflowRun` gains `public var error: String?` (defaulted `nil`) to carry a run-level failure reason
(the budget message). Synthesized `Codable`; an `Optional`, so old `run.json` still decodes. The run
header renders it when set.

### 4. Live usage meter — app-layer, display-only

`WorkflowRunView.header` gains a compact gauge for the viewed **root** run's subtree:
- **agents:** `agentsLaunched / cap` when `maxAgents` is set (color thresholds à la `LimitGauge`:
  ≥90% red, ≥70% amber, else accent); hidden when `maxAgents` is `nil`. Source: the manager exposes
  `agentUsage(rootID) -> (used: Int, cap: Int?)`.
- **tokens:** total tokens used, and `/ cap` when `budget.tokens` is set (shown but **never
  enforced**). Computed by summing, over every session in the subtree,
  `TranscriptParser.usageSummary(fileURL: <Project.transcriptDirectory>/<sessionID>.jsonl).totalTokens`.
  Refreshed on a timer while the run view is open (like `ConversationView` polls its transcript).

Manager helpers (HelmCore): `subtreeRunIDs(_ rootID) -> [UUID]` (root + descendants) and
`agentUsage(_ rootID)`. Token summing is app-layer (needs `Project.transcriptDirectory`): a small
`WorkflowBudgetUsage` helper takes the subtree's `[sessionID]` + a transcript-URL resolver and returns
summed `totalTokens` — unit-testable against fake transcript files, reusing the existing
`TranscriptParser.usageSummary`.

The gauge sits between the header's `n / m nodes` text and the trailing `Cancel` button.

## Edge cases

- **`maxAgents == nil`** → no enforcement; the agent gauge is hidden (the token gauge still shows if
  transcripts exist).
- **Rehydration:** after an app relaunch the counters are re-derived, not persisted: for each root run,
  `agentsLaunched[root] = Σ sessionIDs.count` across the subtree, and `agentCap[root] =
  document.defaults.budget?.maxAgents`. Done in a `recomputeAgentBudgets()` called at the end of
  `rehydrate` (order-independent, like `relinkSubRuns`), so a post-relaunch launch still enforces.
- **In-flight sessions on breach** keep running (their PTYs are live); their completions no-op against
  the torn-down subtree.
- **Cosmetic:** other in-flight nodes in the torn-down subtree may show their last non-terminal status
  under a `.cancelled`/`.failed` run — consistent with existing cancel semantics.

## Testing

**Manager (XCTest, fake launcher):**
- A workflow whose nodes would launch past `maxAgents` (e.g. `defaults.budget.maxAgents = 2`, three
  runnable session nodes) halts: root `.failed` with `run.error == "budget exceeded: maxAgents 2"`,
  and exactly 2 sessions launched (the 3rd refused).
- Nested-run agents count toward the ROOT cap: a root with a `.workflow` node whose child launches
  sessions trips the root cap and cascade-cancels the child run (`.cancelled`) while the root is
  `.failed`.
- A run within budget completes normally (`.succeeded`); `agentUsage` reports the right used/cap.
- Rehydration re-derives `agentsLaunched` from persisted `sessionIDs` and still enforces on the next
  launch.
- `maxAgents == nil` → unlimited (no halt).

**Token-sum helper (XCTest):** given fake transcript files for a set of session ids, `WorkflowBudgetUsage`
returns the summed `totalTokens`; missing/empty transcripts contribute 0.

**UI:** the meter is build-verified + manual (no snapshot infra), per Phase 1C convention.

## Touch points (files)

- `Sources/HelmCore/Workflow/WorkflowRun.swift` — `WorkflowRun.error`.
- `Sources/HelmCore/Workflow/WorkflowManager.swift` — `agentCap`/`agentsLaunched`, `rootRunID`,
  `subtreeRunIDs`, `agentUsage`, the `.launch` guard, `haltSubtreeForBudget`, `recomputeAgentBudgets`,
  cap-set in `startRun`, rehydrate hook.
- `Sources/HelmCore/…/WorkflowBudgetUsage.swift` (new) — pure subtree-token summing over a transcript
  resolver.
- `Sources/Helm/Views/Workflow/WorkflowRunView.swift` — header gauge + timer refresh; the app-layer
  transcript-URL resolver (via `Project.transcriptDirectory`).
- Tests under `Tests/HelmCoreTests/Workflow/`.
