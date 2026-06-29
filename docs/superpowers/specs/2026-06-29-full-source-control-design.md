# Full Source Control — Design Spec

- **Date:** 2026-06-29
- **Surfaces:** macOS native (`Helm`), Windows native (`helm-windows`, Tauri), served PWA (both apps)
- **Status:** Approved design, ready for implementation plan
- **Parent effort:** "Source control + in-app editor for each project." This spec covers **sub-project 1 of 2: Full Source Control**. Sub-project 2 (in-app code editor, a shared web component hosted in a `WKWebView` on macOS) gets its own spec and is built after this one.

## Context

Helm manages projects and Claude Code sessions across two apps that share an architecture:

- **macOS `Helm`** — SwiftUI app on a `HelmCore` library. Today it has a **read-only** git layer: `GitService` (`isRepository`, `status`, `diff`), `GitModels` (`GitFileChange`, `GitStatus`), a native `DiffView`, and a `.diffs` tab in `ProjectDetailView`. It serves the PWA from an embedded HTTP/WebSocket server (`RemoteServer`, the Swifter library) whose page is a Swift string literal in `RemoteWebApp.swift`. Routes are token-gated through `authorized(request)`, with a `mutationRoute { app, body in … }` helper for POST→`AppState` mutations. `/api/state` returns `remoteStateJSON()`.
- **Windows `helm-windows`** — Tauri app, Rust backend + React frontend, full parity. Mirror layer: `git_service.rs` (`is_repository`, `status`, `diff`; routes git through WSL or native `git.exe` per `ClaudeRuntime`), shared models in `helm-core::git_diff`, Tauri commands `git_status`/`git_diff` (`commands.rs`), typed `api.ts` (`GitStatus`, `GitFileChange`, `api.gitStatus`, `api.gitDiff`), React `DiffView.tsx`/`ProjectDetail.tsx`. It serves the **same PWA** from its own `remote_server.rs`, but the page lives as a real file: `src-tauri/remote-assets/index.html`.

**Structural fact that shapes this work:** the PWA exists as **two copies** — `RemoteWebApp.swift` (macOS) and `remote-assets/index.html` (Windows) — each served by its own embedded server. "Also in the PWA" therefore means editing both, in lockstep.

## Goals

Extend the read-only git layer into **full source control**, available on all three surfaces, with the same logical operation set everywhere.

Operation set:

- **Status / diff** — already present; reused.
- **Stage** — stage / unstage a file; stage-all / unstage-all.
- **Commit** — subject + body, with an AI-drafted message option.
- **Sync** — fetch, pull, push; show ahead/behind (already parsed).
- **Branch** — list, current, create, switch/checkout, delete.
- **Stash** — save, list, pop/apply, drop.
- **History** — recent commits (sha, author, date, subject); open a commit's diff.
- **Destructive** — discard a file's changes, discard-all (guarded by confirmation). Discard on a *tracked* file restores it (`git restore`); discard on an *untracked* file deletes it. **Discard-all restores tracked changes only and never removes untracked files** — untracked files must be discarded individually, to avoid surprise data loss.
- **Init** — `git init` offered when a project folder is not a repo.

## Non-goals

- **No per-hunk staging** — staging is file-level.
- **No merge-conflict resolution UI** — conflict state is shown; the user resolves in the editor/terminal.
- No rebase, cherry-pick, tags, remote management, or submodule operations.
- No credential management (see Safety).
- **No unifying the duplicated PWA HTML** — the two copies are a pre-existing smell; this effort keeps them in sync rather than merging them.

## Architecture — one contract, two engines, three UIs

The operations are defined once as a **logical contract** and implemented twice (Swift + Rust). Each surface presents the contract through the UI technology it already uses.

| Layer | macOS (`Helm`) | Windows (`helm-windows`) |
|---|---|---|
| Git engine | extend `GitService.swift` | extend `git_service.rs` (keeps WSL/native routing) |
| Shared models | `GitModels.swift` (+ `GitCommit`, `GitBranch`, `GitStash`, `GitOpResult`) | `helm-core::git_diff` (+ same structs) |
| Native UI | SwiftUI Source Control panel (extends `ProjectDetailView` + `DiffView`) | React Source Control panel (extends `ProjectDetail.tsx` + `DiffView.tsx`) |
| Native call path | `AppState` methods | Tauri commands (`commands.rs`) + `api.ts` |
| PWA backend | `RemoteServer` `/api/git/*` routes (Swift) | `remote_server.rs` `/api/git/*` routes (Rust) |
| PWA UI | `RemoteWebApp.swift` (vanilla JS) | `remote-assets/index.html` (vanilla JS) — kept in sync |

Source control gets **three UI implementations** (SwiftUI, React, vanilla-JS PWA). This mirrors how the dashboard and terminal already work across these surfaces; it introduces no new duplication pattern. Native macOS git UI stays SwiftUI because `DiffView` is already native. The shared-web-component-in-`WKWebView` approach is reserved for the editor sub-project.

All new git engine work runs off the main thread, matching the existing `status`/`diff` pattern (Swift `DispatchQueue.global`; Rust commands already run off the UI thread).

## Data models (new)

Added to `GitModels.swift` (Swift) and `helm-core::git_diff` (Rust), with matching field names where the JSON crosses to the PWA:

- `GitCommit` — `sha`, `shortSha`, `author`, `date`, `subject`.
- `GitBranch` — `name`, `isCurrent`, `upstream?`, `ahead`, `behind`.
- `GitStash` — `index`, `message`, `branch?`.
- `GitOpResult` — `ok: Bool`, `stdout?`, `stderr?`. The uniform return type for every mutation.

Existing `GitFileChange`/`GitStatus` are unchanged.

## API surface

Native: new `AppState` methods (macOS) and Tauri commands + `api.ts` entries (Windows), one per operation, each returning `GitOpResult` (or the relevant list for reads).

PWA: a `/api/git/*` route family on **both** embedded servers, every route token-gated through the existing `authorized`/`mutationRoute` path:

- `GET  /api/git/status?projectId=…`
- `GET  /api/git/diff?projectId=…&file=…&staged=…`
- `GET  /api/git/log?projectId=…&limit=…`
- `GET  /api/git/branches?projectId=…`
- `GET  /api/git/stashes?projectId=…`
- `POST /api/git/stage` · `unstage` · `stage-all` · `unstage-all`
- `POST /api/git/commit` — `{ projectId, message }`
- `POST /api/git/fetch` · `pull` · `push`
- `POST /api/git/branch/create` · `switch` · `delete`
- `POST /api/git/stash/save` · `pop` · `drop`
- `POST /api/git/discard` · `discard-all`
- `POST /api/git/init`
- `POST /api/git/ai-commit-message` — `{ projectId }` → `{ message }`

Per the approved scope, **full parity**: every operation, including push and destructive actions, is reachable from the PWA, protected by the existing remote auth token.

## AI commit message

A backend op `git/ai-commit-message`:

1. Read the staged diff (`git diff --cached`). If empty, fall back to the unstaged diff; if that is also empty, return a clear "nothing to describe" result.
2. Truncate the diff to a bounded size (prompt safety) — pure, tested function.
3. Pipe it to the Claude CLI (`claude -p` with a prompt asking for a concise conventional-commit subject plus optional body, message text only).
   - **macOS:** resolve the `claude` path via the existing `ShellEnvironment`/session infrastructure; run through `ProcessRunner` off-main.
   - **Windows:** use the project's `ClaudeRuntime` (native or WSL) path, the same resolution used to launch sessions.
   - **PWA:** calls the host route; the host runs the above and returns the draft.
4. The UI fills the commit field with the draft. **The user always reviews and edits before committing.** A spinner shows while drafting; on failure the field is left editable and the error is surfaced.

## Safety & concurrency

- **Token gating** — all write routes go through `authorized`/`mutationRoute`. No new auth surface.
- **Destructive confirmation** — discard, discard-all, branch delete, stash drop, and switch-with-uncommitted-changes require an explicit confirmation in every UI.
- **Active-session warning** — Helm knows which projects have a running Claude session. Committing or discarding in such a project shows a non-blocking warning ("a session is live in this project"), because Claude may be mid-edit.
- **Credentials** — push/pull/fetch reuse the host's existing git credential setup (keychain / credential helper / SSH agent). Helm stores no secrets; auth failures surface as a clear error.
- **WSL (Windows)** — new ops reuse the existing `git()` wrapper, so WSL-vs-native path routing is unchanged.

## Error handling

Every mutation returns `GitOpResult`. A non-zero git exit yields `ok: false` with `stderr`, surfaced inline (toast/inline error). Push/pull network and auth failures get friendly text mapping. After every successful mutation, status is refreshed through the existing `refreshGit` (macOS) / `git_status` (Windows) path so all panels reflect the new state.

## UI (all three surfaces)

The `.diffs` tab becomes a **Source Control** panel with four regions:

1. **Branch bar** — current branch + ahead/behind; `fetch` / `pull` / `push` buttons; branch menu (switch / create / delete).
2. **Changes** — *Staged* and *Unstaged* groups; each file shows a status badge; tap → diff (native `DiffView` / `DiffView.tsx`; colorized unified-diff text in the PWA); per-file stage/unstage toggle and discard; stage-all/unstage-all headers.
3. **Commit box** — multiline message field, AI-draft button, Commit button (disabled with nothing staged).
4. **History & Stashes** — collapsible: recent commits (sha · author · date · subject; tap → that commit's diff) and the stash list (save / pop / drop).

PWA specifics: the panel is added to the project screen in **both** `RemoteWebApp.swift` and `remote-assets/index.html`, in vanilla JS over the `/api/git/*` routes, mobile-first (collapsible sections, large tap targets).

## Testing (TDD)

- **Swift (`Tests`):** `GitService` against a temp repo created in setup — init, stage/unstage, commit, branch create/switch/list/delete, stash save/list/pop, discard; plus pure parser tests for log/branch/stash porcelain output.
- **Rust:** `git_service` against a `tempfile` repo for the same operations and parsers (native path; the wrapper's WSL routing is unchanged and not unit-tested on CI).
- **AI commit:** prompt-building and diff-truncation are pure, tested functions; the CLI call is integration via an injectable runner.
- **PWA:** manual smoke; no e2e harness exists and none is added (noted, not silently skipped).

## Build / sequencing notes (for the plan)

Implementation order that lets each step ship value and de-risk the next:

1. Shared models + git engine ops (Swift `GitService`, Rust `git_service`) with unit tests — the foundation both UIs and both servers depend on.
2. macOS native panel (`AppState` + SwiftUI), validating the contract end to end on the primary app.
3. macOS PWA routes + `RemoteWebApp.swift` panel.
4. Windows native (Tauri commands + `api.ts` + React panel).
5. Windows PWA routes + `remote-assets/index.html` panel (kept in sync with the macOS PWA copy).
6. AI commit message op, wired into all surfaces.

The detailed step-by-step plan is produced by the writing-plans skill from this spec.
