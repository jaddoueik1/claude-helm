---
title: Helm Workflow Engine — Design Spec
date: 2026-07-01
status: approved
scope: macOS app (Helm), with HelmCore as the pure engine
supersedes: none
---

# Helm Workflow Engine

## Summary

Helm gains a **workflow engine**: a top-level orchestration layer that runs a named
workflow (e.g. `new-feature`) by splitting it into small agents, each a real
Claude Code session. A workflow is a declarative graph of **nodes**; each node runs
one Claude session seeded by a **recipe** (a skill, a prompt, or both), hands its
output to the next node as **files on disk**, and reports done via the **Stop hook
Helm already installs**. Nodes can fan out into agent **teams** and nest other
workflows. Every node carries **params** — model, effort, permission mode, budget,
worktree isolation, and more — resolved through a cascading chain.

The engine is a thin coordination layer over infrastructure Helm already owns. Nodes
do not reinvent session-running; they drive the existing
`SessionManager → TerminalController → SessionIO → Stop-hook` stack. The new code is
mostly coordination, not plumbing.

## Goals

- Run a named workflow that decomposes work across many small Claude sessions.
- Make every node a real, watchable, take-over-able terminal session.
- Pass state between nodes as durable files, not scraped transcript text.
- Parameterize everything, with a predictable resolution order.
- Let a node decide its own agent team at runtime, but keep that decision inspectable
  and budget-bounded.
- Scope workflows to global, space, or project.
- Reuse Helm's existing session, hook, transcript, and view infrastructure.

## Non-goals (this spec)

- A visual drag-and-wire graph editor (Phase 3).
- Automatic conflict-free merging of parallel agent edits (integration is an explicit,
  reviewed step).
- Replacing or intercepting Claude's protocol. Helm continues to observe artifacts.
- A hosted/remote execution model. Runs are local.

## Core concepts

| Concept | Definition |
|---|---|
| **Workflow** | A reusable definition (`new-feature`): a skeleton of nodes, edges, and default params. Authored as YAML. |
| **Node** | One unit of work. Carries a `recipe`, params, an input/output artifact contract, and a `gate`. Becomes one or more Claude sessions at runtime. |
| **Recipe** | What the agent does — a skill (`brainstorming`), a prompt template, or both. Seeds the session. |
| **Run** | A live execution of a workflow. Owns a run directory, a DAG of NodeRuns, and overall status. |
| **NodeRun** | The execution of one node: resolved params, its session(s), status, produced artifacts. |
| **Artifact** | A file a node produces (a spec, a plan). The hand-off medium. Declared via `outputs`, consumed via `inputs`. |
| **Gate** | A checkpoint between "node done" and "proceed": `auto`, `manual`, or `conditional`. |
| **Orchestrator node** | A node whose recipe emits a sub-graph at runtime (an agent-decided team). Phase 2. |

## Architecture

Helm splits into `HelmCore` (pure, unit-tested) and `Helm` (the SwiftUI app). The
engine respects that split.

**`HelmCore/Workflow/` — pure, fully tested:**

- `WorkflowDocument` + `WorkflowParser` — YAML → model.
- `WorkflowResolver` — locates a workflow by name across scopes and resolves precedence.
- `ParamResolver` — the resolution chain (pure function).
- `WorkflowRun` / `NodeRun` models — run state.
- `WorkflowScheduler` — pure DAG logic: given completed nodes, return what is runnable.
- `ArtifactStore` — glob-by-recency output resolution and input binding.
- `RunStore` — serialize/deserialize `run.json`.

**`Helm/` (app) — `WorkflowManager` (`@MainActor @Observable`, sibling to `SessionManager`):**

- Walks the scheduler and launches each runnable node.
- Maps node params to launch flags and seeds the session prompt.
- Subscribes to the Stop hook, validates outputs, advances the run, persists it.
- Owns the run-view SwiftUI.

**Reuse wins** (why this is mostly new code on existing infrastructure):

- Node launch maps to `SessionManager.makeNewSessionLaunch()` with params expressed as
  flags Helm already passes: `--model`, `--permission-mode`, `--mcp-config`,
  `--session-id`, `--settings`, plus the initial prompt.
- Each node is a real `SessionIO` PTY, so it is already watchable, take-over-able, and
  visible in the existing Terminal / Conversation / Diffs / History tabs.
- Completion is the existing Stop hook (`HookBridge` → `/internal/attention`).
  `WorkflowManager` subscribes and advances; nothing polls the transcript.

## Data model

### Definition (YAML)

```yaml
apiVersion: helm/v1
name: new-feature
description: Brainstorm → spec → plan → build a feature
version: 1

defaults:               # cascade into every node
  model: sonnet
  effort: high
  permissionMode: acceptEdits
  contextBudget: 50000  # max tokens of prior artifacts injected
  notify: desktop
  onFailure: halt

params:                 # collected from the user at launch
  - { name: feature, prompt: "What are we building?", required: true }

nodes:
  - id: spec
    recipe: { skill: brainstorming, prompt: "Write a design spec for: {{feature}}" }
    outputs: { spec: "docs/superpowers/specs/*-design.md" }
    gate: manual

  - id: plan
    needs: [spec]
    recipe: { skill: writing-plans, prompt: "Plan from the approved spec {{spec}}" }
    inputs:  { spec: { from: spec.spec } }
    outputs: { plan: "docs/superpowers/plans/*-plan.md" }
    gate: manual

  - id: build
    needs: [plan]
    type: orchestrator
    recipe: { prompt: "Execute {{plan}} by spawning a build team." }
    inputs: { plan: { from: plan.plan } }
    model: opus
    budget: { maxAgents: 6, tokens: 1500000 }
    worktree: per-agent
    parallelism: 3
```

### Runtime types (`HelmCore/Workflow/`)

- `WorkflowDocument` — `name, version, description, defaults: ParamSet, params: [RunInput], nodes: [NodeDef]`.
- `NodeDef` — `id, needs: [String], type: .session | .orchestrator | .workflow, recipe: Recipe, params: ParamSet, inputs: [ArtifactBinding], outputs: [ArtifactDecl], gate: Gate`.
- `Recipe` — `skill: String?`, `promptTemplate: String?` (at least one set).
- `ParamSet` — every field optional, `nil` means inherit: `model, effort, permissionMode, mcp, budget, parallelism, timeout, onFailure, env, worktree, contextBudget, notify, maxDepth`.
- `WorkflowRun` — `id, workflowRef, runDir: URL, inputs, status, nodeRuns: [NodeRun], startedAt`.
- `NodeRun` — `nodeId, status, resolvedParams: ParamSet, sessionIDs: [String], artifacts: [String: URL], startedAt?, endedAt?, error?`.

### Scope and storage

| Scope | Location | Use |
|---|---|---|
| Global | `~/Library/Application Support/Helm/workflows/` | personal standards, available everywhere |
| Space | `~/Library/Application Support/Helm/spaces/<space-id>/workflows/` | per-space conventions |
| Project | `<project>/.helm/workflows/` (in-repo) | version-controlled, shared with the team |

**Precedence on name collision: project › space › global.** Most-specific wins, matching
param resolution. The picker lists all available workflows grouped by scope with a badge.

Each scope may also declare default params (a `defaults.yaml`), which feed the resolution
chain below. A space-level `permissionMode: plan` becomes a one-line policy.

### Run state vs artifacts

Artifacts live where the skill naturally writes them, inside the project tree
(`docs/...`, source files). A separate `.helm/runs/<run-id>/run.json` holds the run's
state machine, resolved artifact pointers, and per-node logs. The project tree stays
clean; the run reconstructs from `run.json`.

## Param resolution

`ParamResolver.resolve` is a pure function. For each param key, it takes the first
non-`nil` value in this order:

```
orchestrator-assigned
  → launch override
    → node.params
      → workflow.defaults
        → project defaults
          → space defaults
            → global defaults
              → built-in default
```

**Budget is a clamp, not an override.** An orchestrator may assign a child's model
freely, but a child token or agent budget above the node's cap is clamped down, never up.

The UI shows each resolved value with a badge naming the layer it came from
(`·wf`, `·node`, `·launch`), so the chain is legible at a glance.

## Execution model

`WorkflowManager` drives the pure `WorkflowScheduler`:

1. **Launch.** The user picks a workflow and fills `params`. The manager creates a
   `WorkflowRun`, writes `run.json`, and asks the scheduler for runnable nodes (those
   with no unmet `needs`).
2. **Resolve and seed.** For each runnable node: `ParamResolver` computes final params;
   the manager fills prompt template vars (`{{spec}}` → resolved artifact path) and
   injects prior-artifact contents up to `contextBudget`; `makeNewSessionLaunch()` maps
   params to flags; `TerminalController.getOrCreate()` starts the PTY session. NodeRun →
   `running`.
3. **Observe.** The session runs live and watchable. Nothing polls the chat. The manager
   waits for the Stop hook.
4. **Complete.** The Stop hook fires, the manager matches it to the NodeRun by
   `session-id`, then validates outputs: each `outputs` glob must resolve to a concrete
   file created or modified within the node's run window. All present → `succeeded` and
   record artifacts. Missing → `onFailure`.
5. **Gate.** `manual` → NodeRun becomes `awaitingGate` and the run pauses at that node
   until the user approves or rejects. `auto` proceeds. `conditional` evaluates a
   predicate over artifacts.
6. **Unblock.** On success and gate-pass, the scheduler recomputes runnable nodes.
   Repeat until all nodes are terminal or the run halts.

### NodeRun state machine

```
pending → blocked → running → (validating) → awaitingGate → succeeded
                       │                          │             │
                       └────────→ failed ←────────┘        (unblocks deps)
                                    │
                          onFailure: halt | skip | retry(n)
```

### Resumability

The run lives in `run.json` and artifacts are real files, so a crash, quit, or reopen
reconstructs the run. In-flight `running` nodes reconcile against live sessions
(`TerminalController` already survives navigation). A node whose session died mid-run
becomes `failed` with retry offered.

### Concurrency

The scheduler may return several runnable nodes at once. `parallelism` (and, in Phase 2,
`worktree: per-agent`) controls how many launch concurrently. Phase 1 stays
sequential unless a node declares parallel children.

## Dynamic orchestrator (Phase 2)

Three node types support "create agent teams and use workflows":

| `type` | Behavior |
|---|---|
| `.session` | One Claude session. The default. |
| `.orchestrator` | Emits a sub-graph at runtime (an agent-decided team). |
| `.workflow` | Invokes an entire named workflow as a nested run (composition/reuse). |

**An orchestrator node plans; it does not do the work:**

1. **Seed.** The session is told to read its inputs, decide a team, and emit a team graph
   to `./team.yaml` in the `NodeDef` schema, without implementing anything. Its output
   contract is a sub-graph file.
2. **Stop and validate.** The Stop hook fires; the manager parses `team.yaml` against the
   schema. Invalid → `onFailure`.
3. **Materialize.** The proposed children appear in the canvas as `proposed` NodeRuns
   under the orchestrator, with a budget projection (agents, tokens, estimated cost).
4. **Gate.** The user reviews the team, tweaks inline, and approves — or rejects, which
   re-prompts the orchestrator.
5. **Execute under guardrails.** Approved children run through the same scheduler, bounded
   by `budget.maxAgents` / `budget.tokens` across the subtree, with `parallelism` and
   per-agent worktree isolation.

**Recursion is bounded.** A child may itself be `.orchestrator` or `.workflow`. A
`maxDepth` param (default 2) and the token/agent budgets are the runaway backstops.
Budget is tracked across the whole subtree, not per-node.

**Merging parallel worktrees is an explicit step.** Each worktree surfaces as an
independent branch and reviewable diff. A final integration gate (or an `integrate` node)
attempts the merge; conflicts escalate to the user rather than auto-resolving.

## UI

**Navigation — both placements:**

- A top-level **Workflows** surface (peer of Dashboard) shows all runs across every space
  and project — mission control.
- A per-project **Workflows tab** (peer of Session / Source Control / History / Editor)
  scoped to that project.

Both render the same run-view component.

**Run view:**

- **Canvas (center)** — the graph, nodes colored by status.
- **Header (top)** — workflow name, run status (`2/4`), a live budget meter, pause/cancel.
- **Inspector (right)** — the selected node's resolved params with layer badges, its
  output binding, and the gate approval controls. Approving never leaves the graph.
- **Click a node** → its real session opens in the existing Terminal/Conversation tabs.

**Status language:** `✓ done` · `● running` · `✋ awaiting gate` · `⚙ proposed` ·
`⨯ failed`.

## Error handling and failure policy

- **Missing output contract** — a node whose `outputs` glob resolves to nothing fails,
  triggering `onFailure`.
- **`onFailure` policies** — `halt` (stop the run), `skip` (mark skipped, continue
  dependents that don't need its output), `retry(n)` (relaunch up to n times).
- **Dead session** — a session that exits before Stop fires becomes `failed` with retry
  offered.
- **Budget exceeded** — a child that would exceed a subtree budget is clamped, queued, or
  halts per policy; the run never silently overspends.
- **Cycle / invalid graph** — caught at parse time by the scheduler's cycle detection;
  the run never starts.
- **maxDepth exceeded** — orchestrator nesting beyond `maxDepth` is rejected at
  materialization.

## Testing strategy

**Pure unit tests (`Tests/HelmCoreTests/Workflow/`), TDD'd first:**

- `WorkflowParser` — YAML→model, malformed configs, scope precedence.
- `ParamResolver` — table-driven over the full chain, including budget clamps.
- `WorkflowScheduler` — runnable-node computation, cycle detection, blocking/unblocking,
  parallelism.
- `ArtifactStore` — glob-by-recency within a run window, missing-output detection.
- State machine — every NodeRun/WorkflowRun transition including `onFailure` policies.
- Serialization/resume — `run.json` round-trips; a reconstructed run resumes correctly.
- Orchestrator (Phase 2) — `team.yaml` validation, budget-projection math, `maxDepth`.

**I/O seam.** `WorkflowManager` talks to sessions through a `SessionLauncher` protocol
and a `CompletionSignal` protocol. Tests swap a fake launcher that simulates
"started → wrote artifacts → Stop fired," exercising the entire run loop deterministically
without spawning `claude`.

**Golden end-to-end test.** A trivial workflow whose nodes run a stub binary (not
`claude`) that writes a fake artifact, run through the real `TerminalController` /
`SessionIO` PTY stack to prove the actual plumbing — mirroring how `GitService` is tested
against real `git`.

**SwiftUI run view.** Manual/exploratory in Phase 1; optional snapshot tests later. The
view is thin; all state lives in the tested core.

## Phasing

**Phase 1 — the spine.** Declarative workflow (YAML), each node an interactive `claude`
session on the existing stack, full param resolution, file-based hand-off, Stop-hook
completion with output validation, manual gates, the run view (mission-control +
per-project), and `new-feature` as the flagship built-in. No visual editor. No
orchestrator node — the `build` node fans out deterministically or is wired manually.

**Phase 2 — the dynamic orchestrator.** The `.orchestrator` and `.workflow` node types,
sub-graph materialization, budget projection and enforcement, worktree-isolated parallel
agents, the integration step.

**Phase 3 — the studio.** Visual graph editor (drag, wire, the param panel), the reusable
workflow library, and sharing.

## File map (Phase 1)

**New — `Sources/HelmCore/Workflow/`:**

- `WorkflowDocument.swift` — definition models (`WorkflowDocument`, `NodeDef`, `Recipe`, `ParamSet`, `Gate`, artifact decls).
- `WorkflowParser.swift` — YAML → `WorkflowDocument`.
- `WorkflowResolver.swift` — locate by name across scopes, apply precedence.
- `ParamResolver.swift` — the resolution chain.
- `WorkflowRun.swift` — `WorkflowRun`, `NodeRun`, status enums.
- `WorkflowScheduler.swift` — runnable-node DAG logic, cycle detection.
- `ArtifactStore.swift` — glob-by-recency resolution, input binding.
- `RunStore.swift` — `run.json` persistence.
- `SessionLauncher.swift` — the launch + completion protocol seam.

**New — `Sources/Helm/`:**

- `WorkflowManager.swift` — the run engine (drives scheduler, launches sessions, listens
  to Stop hook, persists runs).
- `Views/Workflow/WorkflowRunView.swift` — canvas + header + inspector.
- `Views/Workflow/WorkflowGraphCanvas.swift` — the node graph.
- `Views/Workflow/NodeInspectorView.swift` — params, output, gate controls.
- `Views/Workflow/WorkflowsSurfaceView.swift` — top-level mission control.
- Picker/launch sheet for choosing a workflow and filling `params`.

**Touched:**

- `SessionManager.swift` — map workflow params to launch flags (extend
  `makeNewSessionLaunch`).
- `HookBridge.swift` / `RemoteServer.swift` — route Stop/attention events to
  `WorkflowManager` keyed by `session-id`.
- `AppState.swift` — own the `WorkflowManager`; add the Workflows selection/tab.
- `Views/ProjectDetailView.swift` — add the Workflows tab.

**New asset:** a bundled `new-feature.yaml` shipped as a global default.

## Open questions / risks

- **Skill invocation from a seed prompt.** A recipe naming a skill relies on the session
  invoking it via the Skill tool. Phase 1 should verify a prompt reliably triggers the
  intended skill, or pass an explicit instruction.
- **Output-window precision.** Glob-by-recency assumes the node's run window cleanly
  bounds artifact creation. Concurrent unrelated writes could confuse it; scope globs
  tightly and prefer per-run subdirectories where a skill allows.
- **Worktree merge ergonomics (Phase 2).** Integration is the genuine hard part and may
  need its own design pass.
- **Budget accounting source.** Token counts come from transcript `usage`; confirm they
  are timely enough to enforce mid-run caps, or enforce at node boundaries.
