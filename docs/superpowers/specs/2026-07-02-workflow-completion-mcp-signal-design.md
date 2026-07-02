---
title: Workflow Completion via MCP Tool — Design Spec
date: 2026-07-02
status: approved
scope: macOS app (Helm), with HelmCore as the pure engine
supersedes: the transcript-sentinel completion detection in 2026-07-01-helm-workflow-engine-design.md
---

# Workflow Completion via MCP Tool

## Summary

A workflow node currently reports "done" by printing an exact sentinel line
(`Task completed, uuid: <token>`) that Helm scrapes out of the session transcript when
the Stop hook fires. This spec replaces that signal with a **direct call from the model
to a one-tool MCP server** that Helm wires into each node's session. When the node's task
is complete the model calls `helm_complete`; a small stdio shim POSTs the node's token to
Helm's local server; Helm maps **token → node** and advances the run.

The change removes the two fragilities of the printed sentinel — the model must reproduce
a 36-char line byte-for-byte, and the host must read a transcript file that may not be
flushed when the hook fires — and decouples completion from the Stop hook and from the
session id entirely. Completion becomes a structured, first-class tool call keyed only by
a per-node token.

This builds on two fixes already on `fix/workflow-completion-transport`: the local server
now runs unconditionally (the completion call lands on it regardless of the remote-access
toggle), and in-flight runs are rehydrated on relaunch (so a late completion call still
resolves to its node). Neither is thrown away by this spec.

## Goals

- Replace the transcript-sentinel completion signal with a direct MCP tool call.
- Key completion on a per-node token, independent of session id, transcript timing, and
  the Stop hook.
- Require no UUID echo from the model (the token is baked into the session's MCP config).
- Keep the signal unattended-safe: the tool must never trigger a permission prompt.
- Delete the superseded machinery rather than leave it dormant.

## Non-goals (this spec)

- A per-node **timeout** backstop. With a direct signal this is only a guard against a
  crashed or forgetful session; deferred to a later spec.
- Keeping the transcript-sentinel path as a fallback (the "endpoint + keep sentinel"
  option was considered and declined).
- MCP-over-HTTP served directly by `RemoteServer` (more Swift protocol work than a small
  stdio shim buys). Considered and rejected; see Alternatives.
- Any change to the Stop hook's existing "your turn" desktop-notification role.

## Signal flow

```
model → helm_complete()                         (MCP tool, no arguments)
      → helm-complete-mcp.py                     (stdio shim; token+port+pairing baked in env)
      → POST 127.0.0.1:<port>/internal/complete  (x-helm-token: <pairing>, body {token})
      → AppState.handleWorkflowComplete(token:)
      → WorkflowManager.completeByToken(token)   (find running node whose token matches)
      → engine.handle(.sessionCompleted(sessionID:)) → advance
```

## Components

### 1. The MCP shim (`helm-complete-mcp.py`)

A single shared stdio MCP server script, written once at launch alongside `helm-hook.py`
(same "Helm writes a Python shim" pattern). It implements the minimum JSON-RPC surface a
Claude Code session needs to discover and call one tool:

- `initialize` → advertise protocol version + a `tools` capability.
- `tools/list` → return one tool, `helm_complete`, described as *"Call this when the
  current workflow task is fully complete."* with an empty input schema (no arguments).
- `tools/call` for `helm_complete` → read `HELM_TOKEN` / `HELM_PORT` / `HELM_PAIRING`
  from the environment, `POST` `{ "token": HELM_TOKEN }` to
  `http://127.0.0.1:<HELM_PORT>/internal/complete` with header `x-helm-token: <HELM_PAIRING>`,
  and return a short text result (`"recorded"`). All errors are swallowed and reported as a
  benign tool result so a transient failure never hard-fails the model's turn.

The tool takes **no arguments** — the model never transcribes the token. The token travels
in the server's `env`, set per session.

### 2. Per-session wiring (`TerminalSessionLauncher`)

Each launch already carries `NodeLaunch.completionToken`. The launcher additionally:

- Writes a per-session MCP config file (e.g. `<supportDir>/mcp/<sessionID>.json`):
  ```json
  {
    "mcpServers": {
      "helm": {
        "type": "stdio",
        "command": "python3",
        "args": ["<supportDir>/helm-complete-mcp.py"],
        "env": { "HELM_TOKEN": "<completionToken>", "HELM_PORT": "<port>", "HELM_PAIRING": "<pairingToken>" }
      }
    }
  }
  ```
- Passes `--mcp-config <that file>` to the `claude` invocation (in addition to the existing
  `--settings` and `--session-id`). `--mcp-config` **merges** the `helm` server on top of the
  user's own configured MCP servers, so workflow nodes keep whatever MCP servers they'd
  normally have. We deliberately do **not** pass `--strict-mcp-config` (which would isolate
  the session to only this server). The stdio config requires the explicit `"type": "stdio"`.

### 3. Permissions (unattended-safe)

An unknown MCP tool can trigger a permission prompt, which would block an unattended
workflow session — reintroducing the very hang this work removes. MCP tools are **not**
auto-approved, even under `acceptEdits` (confirmed against the Claude Code docs), so an
explicit allow rule is required. Helm allowlists the tool for workflow sessions:
`permissions.allow` includes `"mcp__helm__helm_complete"` (canonical `mcp__<server>__<tool>`
naming), written into the `--settings` file Helm already generates. This is part of the
design, not an afterthought.

### 4. Server route (`RemoteServer`)

New route `POST /internal/complete`, token-gated by the existing `authorized(request)`
(pairing token in `x-helm-token`). It parses `{ token }` from the body and calls
`app?.handleWorkflowComplete(token:)` on the main actor. Returns `{"ok":true}`. Mirrors the
existing `/internal/attention` route.

### 5. Host + manager

- `AppState.handleWorkflowComplete(token:)` → `workflows.completeByToken(token)`.
- `WorkflowManager.completeByToken(_ token:)`: find the entry in `sessionInfo` whose
  `token` matches (each running node has a unique token), then drive the existing
  `engine.handle(.sessionCompleted(sessionID:))` and interpret its effects — exactly the
  tail of today's `sessionStopped`, minus the probe. A completion for an unknown or stale
  token (already-completed node, cancelled run, duplicate call) is a harmless no-op. This
  reuses the `sessionInfo` map that rehydration already restores, so a call arriving after
  a relaunch resolves.

### 6. Engine / prompt change (`WorkflowEngine`)

`buildPrompt` no longer appends the sentinel line. It appends a short static instruction:
*"When the task is fully complete, call the `helm_complete` tool."* The per-node token
still exists (it keys the endpoint) but is no longer placed in the prompt.

## What is removed

You chose MCP-only, so the superseded machinery is deleted rather than left dormant:

- `WorkflowSentinel` (sentinel string + instruction).
- `CompletionProbe` protocol + `TranscriptCompletionProbe`, and the probe seam in
  `WorkflowManager`.
- The `sessionStopped(sessionID:)` completion path.
- `CompletionProbeTests`.
- The workflow-completion call in `AppState.handleHookEvent`. The Stop hook remains wired
  for its existing desktop "your turn" notification; only its completion role is removed.
  (If `handleHookEvent` then has no remaining behavior, remove it and its call site too.)

## Error handling

- **Shim can't reach Helm** (server momentarily down): the tool returns a benign result;
  the node stays `.running`. The user can re-prompt the session, or the model may call the
  tool again on a later turn. No crash, no false completion.
- **Unknown/stale token** at the endpoint: no-op (see §5).
- **Model never calls the tool** (crash/forgot): the node waits indefinitely — the same
  open limitation as today. Escape hatches remain manual gate approval and `cancelRun`; a
  per-node timeout is the deferred backstop.
- **Duplicate calls**: idempotent — the second resolves to an already-non-running node and
  is ignored by the engine's existing `status == .running` guard.

## Testing

- `WorkflowManager.completeByToken` is directly unit-testable — no seam needed. Existing
  `WorkflowManagerTests` switch from `sessionStopped(sessionID)` + `FakeCompletionProbe` to
  `completeByToken(launch.completionToken)` (the `FakeSessionLauncher` already records each
  launch's `completionToken`).
- New unit tests: a completion for an unknown/stale token is a no-op; a rehydrated
  in-flight run completes via a token call; a duplicate token call is ignored.
- The shim, the per-session MCP config, the `--mcp-config` wiring, the permission allowlist,
  and the `/internal/complete` route are integration glue — verified by `swift build`, and
  by a real run of the bundled `new-feature` workflow (a node completes and the next
  launches without any transcript scraping).

## Alternatives considered

- **Bash/curl to the endpoint** instead of an MCP tool: minimal wiring, but relies on the
  Bash tool + network, needs a command allowlist, and the model can malform the command.
  Rejected for lower robustness.
- **Endpoint + keep the sentinel scrape** as a belt-and-suspenders fallback: most resilient,
  most code; declined in favor of a single clean signal.
- **MCP-over-HTTP in `RemoteServer`** (no Python shim): avoids the shim but requires
  implementing the MCP HTTP/SSE protocol in swifter; more work than a ~60-line stdio shim.

## Scope / deferred

- Per-node timeout backstop — later spec.
- Compound durations, workflow-level defaults — not part of this work.
