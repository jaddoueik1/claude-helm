# Workflow step system prompt + task-id completion contract

**Date:** 2026-07-02
**Status:** Approved (design)
**Predecessor:** [`2026-07-02-workflow-completion-mcp-signal-design.md`](./2026-07-02-workflow-completion-mcp-signal-design.md)

## Problem

Every workflow node runs as a `claude` session whose only completion signal is a
call to the `helm_complete` MCP tool. Today that contract is weak in two ways:

1. **The instruction is a soft suffix on the user prompt.** `WorkflowEngine.buildPrompt`
   appends one sentence — *"When this task is fully complete, call the `helm_complete`
   tool to signal completion."* A model can bury or skip it, stranding the run (the
   node stays `.running` forever, since the tool call is its only exit).
2. **Completion is invisible and unverifiable to the model.** The tool takes no
   arguments; correlation is a per-node completion token baked into the session's MCP
   config as the `HELM_TOKEN` env var, which the model never sees. The model cannot
   state *which* task it is completing, and nothing checks that the right task finished.

## Goals

- Deliver a **system prompt** to each workflow-launched session that forcefully
  mandates the completion call, so reaching the node's end state is reliable.
- Give the model an explicit **task id at step start** and require it to **echo that
  id** back through `helm_complete`, making completion explicit and verifiable.

## Non-goals

- No author-supplied system-prompt field in the workflow YAML (may follow later).
- No change to routing: completion still keys on the existing per-node token.
- No new id type: the task id **is** the existing completion token.
- No change to `RemoteServer`, the MCP env, or the hook settings allow-list.

## Design

Three coordinated changes across the engine, the app launch path, and the MCP shim.

### A. Per-node system prompt (appended)

The system prompt carries the task id and the mandatory completion contract. The
**task id is the completion token** — the key already minted per node launch and used
for routing — so no new identifier is introduced.

- Add `systemPrompt: String` to `NodeLaunch` (`Sources/HelmCore/Workflow/SessionLauncher.swift`).
- New `WorkflowEngine.buildSystemPrompt(for:completionToken:)` returning a fixed contract:

  > You are running as an automated step in a Helm workflow. Your task id for this
  > step is `<token>`. This step does not end until you call the `helm_complete` tool
  > with `task_id="<token>"`. You MUST call it exactly once, as your final action,
  > after the task is fully complete — do not stop, yield, or hand back without
  > calling it.

- `WorkflowEngine.launchEffect(for:)` builds both the user prompt and the system
  prompt and passes the system prompt into `NodeLaunch`.
- `WorkflowEngine.buildPrompt(for:completionToken:)` **replaces** the current soft
  suffix with a one-line recency reminder that points at the system prompt's task id
  (belt-and-suspenders), while the authoritative mandate now lives in the system
  prompt. Draft: *"Remember: end this step by calling `helm_complete` with your
  `task_id` (given in your system prompt)."* The reminder carries no id, to avoid
  duplicating/drifting the token.

### B. Thread the system prompt to the `claude` CLI

- `SessionManager.makeNewSessionLaunch(...)` gains `systemPrompt: String? = nil`. When
  non-empty it appends `["--append-system-prompt", value]` to the argv. The parameter
  is defaulted, so the New-Session sheet and every other caller are untouched — only
  workflow launches set it. `--append-system-prompt` preserves Claude Code's default
  system prompt and adds the Helm contract on top.
- `TerminalSessionLauncher.launch(_:)` passes `nodeLaunch.systemPrompt` into
  `makeNewSessionLaunch`.

The system prompt is passed as a single argv element (the process is spawned with an
arguments array, not a shell string), so no shell escaping is required; the token is a
UUID regardless.

### C. `helm_complete` takes `task_id`, validated in the shim

In `HookBridge.completionScriptContents()`
(`Sources/Helm/HookBridge.swift`), the generated Python stdio MCP server changes:

- **Schema:** `helm_complete` now requires `task_id` (string):

  ```python
  "inputSchema": {
      "type": "object",
      "properties": {"task_id": {"type": "string",
          "description": "The task id given in your instructions."}},
      "required": ["task_id"],
      "additionalProperties": False,
  }
  ```

  Description updated to: *"End the current Helm workflow step. Pass `task_id`
  exactly as given in your instructions."*

- **Validation (in the shim):** on `tools/call` for `helm_complete`, read `task_id`
  from `params.arguments` and compare to the baked-in `HELM_TOKEN`:
  - **Match** → POST `/internal/complete` (body unchanged: `{"token": HELM_TOKEN}`) →
    return `"recorded"`.
  - **Missing or mismatch** → return an `isError` result naming the correct id
    (*"task_id mismatch — call helm_complete with task_id='<HELM_TOKEN>'"*) and **do
    not** POST. The model retries with the right id.

  Validating in the shim (which holds `HELM_TOKEN` in its env) lets the tool return a
  synchronous, actionable error the model can recover from — the `/internal/complete`
  route is fire-and-forget and cannot. Echoing the token back is safe: it is a routing
  key, not the auth secret (`HELM_PAIRING`, sent as the `x-helm-token` header, is).

`RemoteServer` `/internal/complete`, the per-session MCP env (`HELM_TOKEN` still
baked by `writeCompletionMCPConfig`), and the `mcp__helm__helm_complete` allow-entry
in `helm-hooks-settings.json` are **unchanged** — the tool name does not change and
routing still keys on the token.

## Compatibility & rehydration

- **No migration.** The completion token is still persisted in `run.json`
  (`NodeRun.completionToken`) and still baked into the on-disk per-session MCP config,
  so re-launches rebuild the system prompt from it and the shim still validates
  against the same env token.
- **In-flight pre-change runs** simply lack a system prompt on their already-running
  sessions. Those sessions still complete via the old no-arg expectation only if the
  old shim script is still on disk; because `HookBridge.install` rewrites
  `helm-complete-mcp.py` on every app launch, a restarted app serves the new
  (task-id-requiring) shim to *all* sessions, including ones launched before the
  upgrade. Such a pre-change session was told to call the tool with no argument; after
  the upgrade the tool requires `task_id`. This is an accepted edge (a single
  in-progress node at the moment of upgrade may need a nudge); new runs are unaffected.

## Testing

1. **Engine** — `NodeLaunch.systemPrompt` contains the completion token and the
   "MUST call `helm_complete`" language; `buildSystemPrompt` is deterministic given a
   token. `buildPrompt` no longer contains the old suffix and contains the recency
   reminder.
2. **SessionManager** — `makeNewSessionLaunch` appends `--append-system-prompt <value>`
   when `systemPrompt` is set and omits it when `nil`; unrelated argv unchanged.
3. **Shim** — a Swift assertion that the generated script text requires `task_id` in
   the schema and compares it to `HELM_TOKEN`. Optional best-effort: an executable
   python round-trip test (spawn `python3` with the script; `initialize` → `tools/list`
   asserts the `task_id` schema → `tools/call` with the matching id returns `recorded`,
   with a wrong id returns an `isError` result and does not POST), gated on `python3`
   being available in the test environment.
4. **Fixture updates** — existing `NodeLaunch` construction sites in tests gain the new
   `systemPrompt` field.

## Touch points (files)

- `Sources/HelmCore/Workflow/SessionLauncher.swift` — `NodeLaunch.systemPrompt`.
- `Sources/HelmCore/Workflow/WorkflowEngine.swift` — `buildSystemPrompt`, `launchEffect`,
  `buildPrompt`.
- `Sources/HelmCore/Services/SessionManager.swift` — `makeNewSessionLaunch(systemPrompt:)`.
- `Sources/Helm/TerminalSessionLauncher.swift` — pass `systemPrompt` through.
- `Sources/Helm/HookBridge.swift` — `completionScriptContents()` schema + validation.
- Tests under `Tests/` for the four items above.
