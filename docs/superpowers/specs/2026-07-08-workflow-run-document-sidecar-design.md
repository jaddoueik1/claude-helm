# Persisted run document — relaunch-safety (Phase 2, slice D2b)

**Date:** 2026-07-08
**Status:** Approved (design)
**Parent:** the D2 follow-ups to [`2026-07-07-workflow-orchestrator-node-design.md`](./2026-07-07-workflow-orchestrator-node-design.md) — closes that spec's documented "Known limitation" (an approved, in-flight orchestrator team is not relaunch-safe).

## Problem

On launch, `AppState.rehydrateWorkflowRuns()` reconstructs each persisted run's `WorkflowDocument` by
name: `resolveWorkflowDocument(named: run.workflowName, …)` looks the name up in the `workflows/` scope
dirs (project / space / global) via `WorkflowResolver`. This is fragile:

1. **Orchestrator approved teams strand `.running`.** An approved team's `run.workflowName` is the
   **LLM-authored** team name, written nowhere resolvable (only at `<parentRunDir>/team-<nodeID>.yaml`,
   which only the *gated* `rematerializeProposals` reads). Its `run.json` *is* persisted, so rehydrate
   loads it — but `resolveWorkflowDocument` returns `nil`, the `guard` `continue`s, and the run (plus its
   parent orchestrator node) is silently abandoned mid-flight. (This is the D1 known limitation.)
2. **Ordinary runs are fragile too.** If the source workflow file was **edited, renamed, or deleted**
   since the run started, the run either fails to rehydrate (rename/delete) or resumes against a
   **different** definition than the one its persisted `nodeRuns` were built from (edit) — a
   document/`nodeRuns` mismatch that can misbehave (e.g. a node added/removed since start).

The root cause: a run's document is captured only in memory (`WorkflowManager.documents[runID]`), never
persisted, so rehydration must guess it from a mutable, possibly-absent named source.

## Fix

Persist each run's **exact** `WorkflowDocument` as a sidecar `<runDir>/document.yaml` when the run
starts, and rehydrate from that sidecar in preference to name-resolution.

### 1. `RunStore` — sidecar read/write

`RunStore` (which already owns `<runDir>/run.json`) gains two methods, reusing the existing
`WorkflowYAML.encode` (→ YAML) and `WorkflowParser.parse` (← YAML):

```swift
/// Persist the run's definition next to run.json, so rehydration never depends on a mutable,
/// possibly-absent named workflow source. Creates the run dir if needed.
func saveDocument(_ doc: WorkflowDocument) throws        // writes <runDir>/document.yaml
/// The run's persisted definition, or nil if there is no sidecar (a run predating this change).
func loadDocument() -> WorkflowDocument?                  // reads + parses <runDir>/document.yaml
```

`saveDocument` ensures the run dir exists (like `save` does) before writing.

### 2. `WorkflowManager.startRun` — write the sidecar

Immediately after `stores[runID] = RunStore(runDir:)` and before `interpret(engine.start(), …)`:

```swift
try? stores[runID]?.saveDocument(document)
```

This covers **every** run — roots, `.workflow` children (`startSubRun` → `startRun`), and approved
orchestrator teams (`startProposedRun` → `startRun`). One write per run start; non-fatal on failure
(`try?`) — a run that fails to write a sidecar just falls back to name-resolution on rehydrate.

**Previews are unaffected.** `materializePreview` does not go through `startRun` and creates no
`RunStore`, so an unapproved `.proposed` preview writes no sidecar — the gated-orchestrator relaunch
case stays handled by the existing `rematerializeProposals` (which re-parses `team-<nodeID>.yaml`). The
two paths are mutually exclusive: a node is either `.awaitingGate` (preview, no sidecar → rematerialize)
or `.running` (approved, sidecar exists → rehydrate).

### 3. `AppState.rehydrateWorkflowRuns` — prefer the sidecar

Replace the document resolution in the `guard`:

```swift
      let document = RunStore(runDir: dir).loadDocument()
                     ?? resolveWorkflowDocument(named: run.workflowName, projectPath: project.path)
```

**Prefer the sidecar** (the run's start-time definition) over name-resolution. This is deterministic and
consistent with the persisted `nodeRuns`; editing/renaming/deleting a workflow file never changes an
in-flight run under it. Name-resolution remains only as a **fallback** for runs that predate this change
(no sidecar) — full backward compatibility.

### Effect on the orchestrator approved-team case

With the child team's document now on disk, `rehydrateWorkflowRuns` loads the child run and its sidecar
and calls `workflows.rehydrate(childRun, teamDoc)`. The existing machinery then resumes it: the parent
orchestrator run rehydrates too (its own sidecar / root name), `relinkSubRuns` links the still-`.running`
orchestrator node's `childRunID` to the loaded child (order-independent, per slice B), the child's
sessions restore into `sessionInfo`, and the parent engine's `init(resuming:)` restores
`childRunToNode`. A team session completing post-relaunch advances the child → `notifyParentIfTerminal`
→ the orchestrator node finalizes. No orchestrator-specific rehydrate code is needed — the approved team
becomes an ordinary nested run.

## Edge cases

- **Old run, no sidecar** → `loadDocument()` returns `nil` → name-resolution fallback (current behavior).
- **Sidecar write fails** (`try?`) → non-fatal; rehydrate falls back to name-resolution.
- **Document is immutable per run** → the sidecar is written once at start and never updated (matching
  the fact that the engine holds one `document` for the run's life).
- **A run whose named source was edited since start** now rehydrates from the sidecar (start-time doc),
  fixing the previously-silent document/`nodeRuns` mismatch.

## Testing

**`RunStore` (XCTest, HelmCore):**
- `saveDocument` then `loadDocument` round-trips a document (assert `name`, node `id`s, and node `type`s
  — including an `.orchestrator`/`.workflow` node — survive; the sidecar file exists at
  `<runDir>/document.yaml`).
- `loadDocument()` returns `nil` when no sidecar exists.

**`WorkflowManager` (XCTest, fake launcher):**
- After `startRun`, `RunStore(runDir: <run.runDir>).loadDocument()` returns the started document (the
  sidecar was written).
- **Approved-team relaunch (the core fix):** persist a parent orchestrator run (`.running`, orchestrator
  node `.running` with a `childRunID`) and a child team run (`.running`), each with its sidecar document;
  `rehydrate` both (passing the sidecar documents, as `AppState` would); complete the team's worker →
  the child run `.succeeded` and the orchestrator node + parent run advance to `.succeeded`. (Contrast:
  without the child being rehydrated, the parent would strand `.running`.)

**`AppState.rehydrateWorkflowRuns`:** the sidecar-preference wiring is build-verified + manual (app-layer
scan loop, no unit-test infra — per prior slices' convention). The `RunStore` sidecar and the manager
relink are unit-tested above.

## Touch points (files)

- `Sources/HelmCore/Workflow/RunStore.swift` — `saveDocument(_:)` / `loadDocument()`.
- `Sources/HelmCore/Workflow/WorkflowManager.swift` — write the sidecar in `startRun`.
- `Sources/Helm/AppState.swift` — prefer `loadDocument()` over `resolveWorkflowDocument` in
  `rehydrateWorkflowRuns`.
- Tests under `Tests/HelmCoreTests/Workflow/`.

## Non-goals

- Updating the sidecar mid-run (documents are immutable per run).
- Migrating existing sidecar-less runs (they fall back to name-resolution; no migration needed).
- The other D2 follow-ups (reject→re-prompt, budget projection, inline editing) — separate slices.
