# In-App Code Editor — Design

> **Status:** Approved design (brainstorm complete). Sub-project 2 of the original "source control + editor" request; the source-control sub-project (Plans 1–5) is complete.
>
> **Platform note:** This spec governs the **Helm** apps (`~/Workspace/personal/Helm` macOS + `~/Workspace/personal/helm-windows` Tauri). The checked-in Backbase/Android `CLAUDE.md` does **not** apply here.

## Goal

Let the user open a project's codebase from Helm and edit files by hand, with a real file tree and a capable code editor — on **all four surfaces**: macOS native, Windows native, and both served PWAs.

## Decisions (locked during brainstorming)

- **Editor library:** Monaco (the VS Code engine).
- **v1 feature set:** browse a file tree, open files, edit with syntax highlighting, **save**, **create** files, **rename/delete** files, **multiple open tabs**, **find/replace**.
- **Architecture:** **one shared web editor** served over a localhost HTTP server, consumed by every surface (Approach 1). The editor UI is built once.

## Architecture

One shared web editor app plus one sandboxed file API per backend, consumed by all four surfaces. This mirrors how source control was built (a shared engine with thin per-surface hosts) — but here the **UI is shared too**, built once as a web app and loaded everywhere.

```
            ┌─────────────────────────── editor web app (built once) ───────────────────────────┐
            │  /editor : Monaco + file tree + tabs + find/replace + save + create/rename/delete   │
            └───────────────▲───────────────▲───────────────▲───────────────▲────────────────────┘
        WKWebView (macOS)    │   iframe (Win native)         │  browser (macOS PWA / Win PWA)
                             │                               │
                 ┌───────────┴───────────┐       ┌───────────┴───────────┐
                 │  RemoteServer (Swift)  │       │  remote_server (Rust)  │
                 │  /editor, /vs/*, file  │       │  /editor, /vs/*, file  │
                 │  API, localhost host   │       │  API, localhost host   │
                 └───────────▲───────────┘       └───────────▲───────────┘
                       FileService (Swift)             file_service (Rust)
                   path sandbox · binary/size guards · WSL routing (Rust)
```

## Components

### 1. The editor web app (`/editor`) — built once

A self-contained web app served by each backend:

- **Monaco** editor in the center; language/syntax inferred from file extension.
- **File tree** on the left: lazy (expand a folder = one `tree` call), files **and** folders, with **new-file / new-folder / rename / delete** actions.
- **Tabs** across the top: multiple files open at once, each with a dirty indicator.
- **Find/replace:** Monaco built-ins (⌘/Ctrl-F, ⌘/Ctrl-H).
- **Save:** ⌘/Ctrl-S and a Save button; per-tab dirty state.
- Talks to the backend **only** through the file API via token-gated `fetch`.
- Reads its `projectId` and token from the host URL (`/editor?projectId=…#token`), exactly as the PWA reads its token today.
- Shows the **live-session warning** ("a session is live in this project — changes may be mid-edit"), reusing the same per-project running-session signal the commit box uses.

### 2. The file API (token-gated, sandboxed) — implemented in both backends

Wire contract is **snake_case** (consistent with the git API). Paths are **relative to the project root**; an omitted/empty `path` means the root.

| Route | Method | Body / Query | Returns |
|---|---|---|---|
| `/api/file/tree` | GET | `projectId`, `path` | `{ path, entries: [{ name, path, is_dir }] }` |
| `/api/file/read` | GET | `projectId`, `path` | `{ content, language, mtime, truncated }` *or* an error flag |
| `/api/file/write` | POST | `{ projectId, path, content, mtime? }` | `{ ok, mtime, stderr? }` |
| `/api/file/create` | POST | `{ projectId, path, kind: "file"\|"dir" }` | `{ ok, stderr? }` |
| `/api/file/rename` | POST | `{ projectId, from, to }` | `{ ok, stderr? }` |
| `/api/file/delete` | POST | `{ projectId, path }` | `{ ok, stderr? }` |

Backed by a shared **`FileService`** (Swift) / **`file_service`** (Rust), mirroring `git_service`: every path is resolved against the project root and **contained**; binary + size guards on read; Windows reads/writes are **WSL-routed** for Linux-resident projects (reusing the `ClaudeRuntime` routing from `git()`).

### 3. Backend serving

Both `RemoteServer` (Swift) and `remote_server` (Rust) gain:
- the `/editor` route (serves the editor HTML),
- the Monaco `vs/` static assets, served the way bundled `xterm.js` is today,
- the `/api/file/*` routes,
- a **localhost-bound auto-start** for the editor — the server is started (bound to `127.0.0.1`) when the editor is opened, **decoupled** from the LAN/ngrok "Remote access" toggle. Binding localhost exposes nothing; remote reach remains the existing explicit opt-in.

### 4. Native + PWA hosts (thin)

- **macOS native:** a new `DetailTab.editor` → a SwiftUI view embedding `WKWebView` (the `GraphWebView` `NSViewRepresentable` pattern) loading `http://127.0.0.1:<port>/editor?projectId=…#token`.
- **Windows native:** a new `"editor"` tab in `ProjectDetail.tsx` → the `/editor` app embedded via `<iframe>` in the Tauri webview, same URL pattern.
- **macOS PWA + Windows PWA:** an "Editor" button per project card (beside "Source Control") that opens `/editor?projectId=…#token`.

## Data flow

1. User opens **Editor** on a project → the host loads `/editor?projectId=X#token`.
2. The app fetches `tree` (root) and renders it. Clicking a folder lazily fetches `tree?path=…`. Clicking a file fetches `read` and opens it as a Monaco tab (language from extension).
3. Editing marks the tab dirty. ⌘/Ctrl-S calls `write`.
4. New-file/new-folder/rename/delete act on the tree node and refresh the affected directory.
5. The live-session warning surfaces from the existing per-project running-session state.

## Security (first-class)

The file API is arbitrary file read/write on the host, so when Remote is on it is a serious network boundary.

- **Path sandbox (critical):** every request path is resolved relative to the project root, canonicalized, and verified to remain **inside** that root. Reject `..` traversal, absolute paths, and symlinks that escape the root. A request can never touch a file outside its project. Enforced in the shared `FileService`/`file_service` and tested directly.
- **Token-gated:** reuse the existing `header_ok`/token check on every `/api/file/*` route — constant-time, before any work — exactly like the git routes.
- **No shell:** Rust uses `std::fs`; Swift uses `FileManager`; WSL access goes through argv-exec (`wsl -d <distro> -- …`, never a shell string), reusing the `git()` runtime routing.
- **Binary + size guards:** `read` refuses non-UTF-8 (binary) files and caps size (~1–2 MB), returning a clear "too large / binary" signal instead of loading garbage or exhausting memory.
- **Localhost binding** for the editor exposes nothing on its own; LAN/ngrok remains the existing explicit opt-in.

## Error handling

- **Binary / too-large** file → the editor shows a notice instead of opening the tab.
- **Sandbox violation / bad path** → `400`, never served.
- **Write/create/rename/delete failure** (permissions, WSL) → surfaced as a banner/toast in the editor.
- **Save conflict:** `read` returns the file's `mtime`; `write` echoes it back; if the on-disk `mtime` changed since open (e.g. a live session rewrote the file), the editor warns before overwriting (last-write-wins on confirm). Together with the live-session warning, this covers the main collision case.

## Testing

- **Shared `FileService` (Swift) + `file_service` (Rust):** TDD for tree/read/write/create/rename/delete, plus dedicated tests for **path containment** (`..`, absolute, and symlink escape all rejected), the binary/size guards, and WSL routing. This is where correctness and security live, so it carries the heaviest coverage.
- **Backend routes:** build-verified, with sandbox enforcement asserted at the route boundary where feasible.
- **Editor web app:** manual smoke per surface (no JS test harness), as with the PWA git screen.

## Known implementation risks (to resolve during planning)

These don't change the architecture, but the plans must handle them explicitly:

- **macOS WKWebView + `http://127.0.0.1`:** App Transport Security blocks cleartext HTTP by default. Plan 4 adds an ATS loopback exception (`NSAllowsLocalNetworking`) so the WKWebView can load the localhost editor.
- **Tauri webview iframing `http://127.0.0.1`:** the app's Content-Security-Policy may block the iframe. Plan 5 adjusts the CSP (`frame-src`/`connect-src` for the localhost origin) or uses the appropriate Tauri mechanism.
- **Monaco delivery:** Monaco's `vs/` is a directory (AMD loader + editor + language/JSON workers), heavier than `xterm.js`. Plan 2 serves it for **offline** use from each backend (default: bundle/serve, not CDN), and the editor sets `MonacoEnvironment.getWorkerUrl` to the served `vs/` path so workers load same-origin.

## Plan decomposition

The work is large (Monaco, the full feature set, two backends, four hosts), so it splits into **five sequential, independently shippable plans**, executed subagent-driven (fresh implementer per task + spec review then code-quality review), like the source-control sub-project:

1. **File API engine** — shared `FileService`/`file_service`: tree/read/write/create/rename/delete + path sandbox + WSL routing + binary/size guards (TDD).
2. **Backend serving** — both servers: `/editor` route, Monaco `vs/` assets, `/api/file/*` routes, localhost auto-start.
3. **Editor web app** — `editor.html`: Monaco + tree + tabs + find/replace + save + create/rename/delete + live-session/conflict warnings.
4. **macOS hosts** — `DetailTab.editor` (WKWebView) + the macOS PWA "Editor" entry point.
5. **Windows hosts** — the React `"editor"` tab (iframe) + the Windows PWA "Editor" entry point.

## Explicit non-goals (v1)

- No language servers / IntelliSense / linting beyond Monaco's built-in syntax + bracket features.
- No integrated terminal *inside* the editor (the app already has terminals).
- No git actions inside the editor (Source Control is a separate surface; edits land on disk and show up there).
- No multi-user/collaborative editing.
- No remote-exposure changes — the editor's localhost server is separate from, and does not alter, the existing Remote-access opt-in.
