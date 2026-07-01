# Editor Windows Hosts Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Bring the editor to the two Windows surfaces — a native React editor tab (an iframe to an in-process Tauri custom-scheme protocol) and an "Editor" button on the Windows PWA project card.

**Architecture:** The native tab renders an `<iframe>` pointed at a custom URI scheme (`helmeditor://localhost` / `http://helmeditor.localhost` on Windows) registered via `register_asynchronous_uri_scheme_protocol`. The protocol handler serves, in-process, the shared editor HTML (`EDITOR` const), Monaco `/vs/*` (`monaco_fetch`), `/api/file/*` (`file_service`, resolving `projectId`→`(path, runtime)` from the store), and `/api/state` (`state_json`) — no TCP server, nothing on the network. The PWA button just navigates to the already-served `/editor`. This is the Windows mirror of the macOS `WKURLSchemeHandler` host.

**Tech Stack:** Rust (Tauri 2 `register_asynchronous_uri_scheme_protocol`, the existing `file_service`/`monaco_fetch`/`state_json`), React/TS (an iframe tab); verified by `cargo build` + `tsc`/`npm run build` + a manual in-app smoke test.

**Plan scope note:** This is **Plan 5 of 5** (final) for the in-app editor. The native host needs NO server (in-process protocol). CSP is `null`, so the iframe needs no CSP change. The custom protocol is reachable only from the app's own webview (local) — no token; `file_service`'s sandbox still contains every path within the resolved project root. The PWA button uses the HTTP `/editor` route (Plan 2), NOT the custom protocol (that's native-only).

---

## Task 1: Expose the reusable `remote_server` helpers (`pub(crate)`)

The protocol handler (Task 2) reuses functions currently private to `remote_server.rs`. Widen their visibility to `pub(crate)`.

**Files:**
- Modify: `src-tauri/src/remote_server.rs`

- [ ] **Step 1: Make these `pub(crate)`**

In `remote_server.rs`, change the declarations:
- `const EDITOR: &str = …;` → `pub(crate) const EDITOR: &str = …;`
- `fn monaco_rel_ok(rel: &str) -> bool` → `pub(crate) fn monaco_rel_ok(…)`
- `fn monaco_ct(rel: &str) -> &'static str` → `pub(crate) fn monaco_ct(…)`
- `fn monaco_fetch(rel: &str) -> Option<Vec<u8>>` → `pub(crate) fn monaco_fetch(…)`
- `fn sanitize_paths(s: &str, root: &str) -> String` → `pub(crate) fn sanitize_paths(…)`

(Leave `resolve_git_path` private — it's `Ctx`-bound; Task 2 resolves projects via `AppState` directly.)

- [ ] **Step 2: Build**

Run: `cd ~/Workspace/personal/helm-windows && cargo build`
Expected: Build succeeds (visibility widening only).

- [ ] **Step 3: Commit**

```bash
cd ~/Workspace/personal/helm-windows
git add src-tauri/src/remote_server.rs
git commit -m "refactor(editor): expose monaco + sanitize + EDITOR helpers as pub(crate)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 2: The in-process editor protocol handler

**Files:**
- Create: `src-tauri/src/editor_protocol.rs`
- Modify: `src-tauri/src/lib.rs` (declare the module + register the protocol)

- [ ] **Step 1: Create the handler**

`src-tauri/src/editor_protocol.rs`:

```rust
use tauri::http::{Request, Response};
use tauri::{AppHandle, Manager};
use uuid::Uuid;
use helm_core::model::ClaudeRuntime;
use crate::state::AppState;

fn resp(status: u16, ct: &str, body: Vec<u8>) -> Response<Vec<u8>> {
    Response::builder()
        .status(status)
        .header("content-type", ct)
        .header("cache-control", "no-store")
        .body(body)
        .unwrap()
}

/// Minimal percent-decoder for query values (editor.html encodes `path` with encodeURIComponent).
fn pct_decode(s: &str) -> String {
    let bytes = s.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        match bytes[i] {
            b'%' if i + 2 < bytes.len() => {
                if let Ok(b) = u8::from_str_radix(&s[i + 1..i + 3], 16) { out.push(b); i += 3; }
                else { out.push(bytes[i]); i += 1; }
            }
            b'+' => { out.push(b' '); i += 1; }
            c => { out.push(c); i += 1; }
        }
    }
    String::from_utf8_lossy(&out).to_string()
}

fn query_get(query: Option<&str>, key: &str) -> String {
    let Some(q) = query else { return String::new(); };
    for pair in q.split('&') {
        let mut it = pair.splitn(2, '=');
        if it.next() == Some(key) {
            return pct_decode(it.next().unwrap_or(""));
        }
    }
    String::new()
}

fn resolve(app: &AppHandle, id: &str) -> Option<(String, ClaudeRuntime)> {
    let uid = Uuid::parse_str(id).ok()?;
    let state = app.state::<AppState>();
    let store = state.store.lock();
    store.project(uid).map(|p| (p.path.clone(), p.runtime.clone()))
}

/// Serve the editor app, Monaco assets, and the file API in-process for the native webview.
pub fn handle_editor_request(app: &AppHandle, req: &Request<Vec<u8>>) -> Response<Vec<u8>> {
    let path = req.uri().path().to_string();
    let query = req.uri().query().map(|s| s.to_string());
    let q = |key: &str| query_get(query.as_deref(), key);

    if path == "/editor" || path == "/" {
        return resp(200, "text/html; charset=utf-8", crate::remote_server::EDITOR.as_bytes().to_vec());
    }
    if let Some(rel) = path.strip_prefix("/vs/") {
        let rel = rel.trim_start_matches('/');
        if crate::remote_server::monaco_rel_ok(rel) {
            if let Some(bytes) = crate::remote_server::monaco_fetch(rel) {
                return resp(200, crate::remote_server::monaco_ct(rel), bytes);
            }
        }
        return resp(404, "text/plain", b"not found".to_vec());
    }
    if path == "/api/state" {
        let state = app.state::<AppState>();
        let v = crate::remote_state::state_json(&state.store, &state.sessions);
        return resp(200, "application/json", v.to_string().into_bytes());
    }

    match path.as_str() {
        "/api/file/tree" => {
            let Some((root, rt)) = resolve(app, &q("projectId")) else { return resp(404, "application/json", b"[]".to_vec()); };
            let entries = crate::file_service::list_dir(&root, &q("path"), &rt);
            resp(200, "application/json", serde_json::to_vec(&entries).unwrap_or_default())
        }
        "/api/file/read" => {
            let Some((root, rt)) = resolve(app, &q("projectId")) else { return resp(404, "application/json", br#"{"ok":false,"stderr":"unknown project"}"#.to_vec()); };
            let mut r = crate::file_service::read_file(&root, &q("path"), &rt);
            r.stderr = crate::remote_server::sanitize_paths(&r.stderr, &root);
            resp(200, "application/json", serde_json::to_vec(&r).unwrap_or_default())
        }
        "/api/file/write" | "/api/file/create" | "/api/file/rename" | "/api/file/delete" => {
            let body: serde_json::Value = serde_json::from_slice(req.body()).unwrap_or(serde_json::Value::Null);
            let bs = |k: &str| body.get(k).and_then(|v| v.as_str()).unwrap_or("").to_string();
            let Some((root, rt)) = resolve(app, &bs("projectId")) else { return resp(404, "application/json", br#"{"ok":false,"stderr":"unknown project"}"#.to_vec()); };
            let mut r = match path.as_str() {
                "/api/file/write" => crate::file_service::write_file(&root, &bs("path"), &bs("content"), &rt),
                "/api/file/create" => crate::file_service::create(&root, &bs("path"), &bs("kind"), &rt),
                "/api/file/rename" => crate::file_service::rename(&root, &bs("from"), &bs("to"), &rt),
                _ => crate::file_service::delete(&root, &bs("path"), &rt),
            };
            r.stderr = crate::remote_server::sanitize_paths(&r.stderr, &root);
            resp(200, "application/json", serde_json::to_vec(&r).unwrap_or_default())
        }
        _ => resp(404, "text/plain", b"not found".to_vec()),
    }
}
```

> **Tauri-version note:** the exact `Response` body type and the `register_asynchronous_uri_scheme_protocol` closure params vary across Tauri 2 minor versions. This targets the common Tauri 2 shape (`Response<Vec<u8>>`, `ctx.app_handle()`). If `cargo build` complains, adapt: the body may need `Cow<'static, [u8]>` (wrap with `body.into()`), and the first closure param may be `&AppHandle` directly instead of a `UriSchemeContext` (then use it without `.app_handle()`). Verify against the pinned version (`cargo doc -p tauri`).

- [ ] **Step 2: Declare the module + register the protocol**

In `src-tauri/src/lib.rs`, add the module declaration near the other `mod` lines:

```rust
mod editor_protocol;
```

In the `tauri::Builder::default()…` chain, immediately BEFORE `.run(tauri::generate_context!())`, add:

```rust
        .register_asynchronous_uri_scheme_protocol("helmeditor", |ctx, request, responder| {
            let app = ctx.app_handle().clone();
            std::thread::spawn(move || {
                let response = crate::editor_protocol::handle_editor_request(&app, &request);
                responder.respond(response);
            });
        })
```

(Spawning a thread keeps the blocking `file_service`/`monaco_fetch` work off Tauri's runtime. If the closure's first param isn't a `UriSchemeContext`, adapt per the note above.)

- [ ] **Step 3: Build**

Run: `cd ~/Workspace/personal/helm-windows && cargo build`
Expected: Build succeeds. (If it fails on the protocol API shape, adapt the closure/response types per the Tauri-version note, then rebuild.)

- [ ] **Step 4: Commit**

```bash
cd ~/Workspace/personal/helm-windows
git add src-tauri/src/editor_protocol.rs src-tauri/src/lib.rs
git commit -m "feat(editor): in-process Tauri editor protocol (helmeditor://) for the native host

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 3: React "editor" tab

**Files:**
- Modify: `src/components/ProjectDetail.tsx`

- [ ] **Step 1: Add the tab + iframe**

In `src/components/ProjectDetail.tsx`:

1. Extend the `Tab` type:
```tsx
type Tab = "terminal" | "conversation" | "diffs" | "history" | "usage" | "editor";
```
2. Add `"editor"` to the `tabs` array:
```tsx
const tabs: Tab[] = ["terminal", "conversation", "diffs", "history", "usage", "editor"];
```
3. Add a helper near the top of the module (custom-scheme origin differs by platform — `http://helmeditor.localhost` on Windows/WebView2, `helmeditor://localhost` on macOS/WKWebView for dev):
```tsx
function editorOrigin(): string {
  return navigator.userAgent.includes("Windows") ? "http://helmeditor.localhost" : "helmeditor://localhost";
}
```
4. Add the render branch alongside the others:
```tsx
      {tab === "editor" && (
        <iframe
          title="editor"
          src={`${editorOrigin()}/editor?projectId=${encodeURIComponent(projectId)}`}
          style={{ flex: 1, width: "100%", height: "100%", border: "none" }}
        />
      )}
```
(If the tab content area isn't a full-height flex container, match the surrounding tabs' fill approach — e.g. the same wrapper `SourceControlPanel` sits in — so the iframe fills the pane.)

- [ ] **Step 2: Typecheck + build**

Run: `cd ~/Workspace/personal/helm-windows && npx tsc --noEmit && cargo build`
Expected: No TS errors; build succeeds.

- [ ] **Step 3: Commit**

```bash
cd ~/Workspace/personal/helm-windows
git add src/components/ProjectDetail.tsx
git commit -m "feat(editor): add native Editor tab (iframe to helmeditor:// protocol)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 4: Windows PWA "Editor" button

The PWA is browser-served (over the HTTP `RemoteServer`), so it uses the existing `/editor` route — NOT the custom protocol.

**Files:**
- Modify: `src-tauri/remote-assets/index.html`

- [ ] **Step 1: Add the button + handler**

In `src-tauri/remote-assets/index.html`, immediately after the line that appends the "Source Control" button (`acts.appendChild(mk('Source Control',…))`), add:

```javascript
        acts.appendChild(mk('Editor','soft',()=>openEditor(p.id)));
```

And add the function in the same script block (e.g. after `openGit`):

```javascript
    function openEditor(pid){ location.href='/editor?projectId='+encodeURIComponent(pid)+'#'+encodeURIComponent(token); }
```

(`token` is the existing PWA global; `/editor` is already served by `remote_server`. Full-page navigation; the browser Back button returns to the dashboard.)

- [ ] **Step 2: Build (index.html is embedded via include_str!)**

Run: `cd ~/Workspace/personal/helm-windows && cargo build`
Expected: Build succeeds.

- [ ] **Step 3: Commit**

```bash
cd ~/Workspace/personal/helm-windows
git add src-tauri/remote-assets/index.html
git commit -m "feat(editor): add Editor button to the Windows PWA project cards

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Manual smoke test (the user runs — needs the running Tauri app)

**Native tab:** open a project → the new **Editor** tab → the iframe loads the editor via `helmeditor://` (Monaco loads; first load downloads+caches `/vs/` through the protocol handler; no server running). Browse the tree, open files (syntax highlighting), edit + ⌘/Ctrl-S save, create/rename/delete, find/replace. Confirm it works with Remote access OFF (proves no server dependency / no exposure). A WSL-resident project works (file ops route through WSL). Note: switching away from the Editor tab and back reloads the iframe (save first).

**Windows PWA:** enable Remote, open the PWA in a browser, tap **Editor** on a project card → navigates to the full editor (HTTP `/editor` + `/api/file/*`, already shipped in Plans 2–3).

---

## Self-Review

**Spec coverage (Windows-hosts slice):** native React Editor tab backed by an in-process Tauri custom-scheme protocol (no server, no exposure — the Windows mirror of the macOS `WKURLSchemeHandler`), serving the full editor surface (`/editor`, `/vs/*`, `/api/file/*`, `/api/state`); plus the Windows PWA Editor button. This completes the editor across all four surfaces.

**Security:** the `helmeditor://` protocol is reachable only from the app's own webview (local); it carries no token by design. Every file op resolves `projectId`→`(path, runtime)` from the store and flows through the already-tested `file_service` sandbox (reject `..`/absolute/symlink-escape), and `stderr` is sanitized. `/vs/*` reuses the validated `monaco_rel_ok` + `monaco_fetch` cache (TOFU, same as the HTTP server). The PWA button reaches the token-gated HTTP routes; the token rides only in the `#hash`.

**Placeholder scan:** none — complete code. The two "verify against the pinned Tauri version" notes (the protocol closure/response shape) and the "match the surrounding fill" note are real API/layout adaptations, each with explicit guidance.

**Type consistency:** the handler calls the real `file_service::{list_dir,read_file,write_file,create,rename,delete}` + `state_json` + the now-`pub(crate)` `monaco_*`/`sanitize_paths`/`EDITOR`; `serde_json::to_vec` emits the same snake_case the React/editor app reads. The iframe requests exactly what the handler answers (`/editor`, `/vs/...`, `/api/file/*`, `/api/state`).

**Deliberate scope limits:** the native tab reloads the iframe on tab-switch (inherent to conditional rendering; saving is explicit — matches the macOS host's rebuild-on-`.id` behavior); the PWA button uses the HTTP `/editor` (browser-served), not the custom protocol; no AI. This is the final editor plan — after it, the editor exists on macOS native + macOS PWA + Windows native + Windows PWA.
