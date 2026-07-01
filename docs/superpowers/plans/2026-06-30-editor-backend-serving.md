# Editor Backend Serving Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Expose the file engine over both HTTP servers — token-gated, sandboxed `/api/file/*` routes plus an `/editor` route — so the served PWAs can drive the editor.

**Architecture:** Mirror the existing git PWA routes. Windows: axum handlers in `remote_server.rs` that resolve `(path, runtime)` from the store, run the blocking `file_service` op on `spawn_blocking`, and return snake_case JSON. macOS: swifter routes in `RemoteServer.swift` using the `fileReadRoute`/`fileOpRoute` closure helpers (mirroring `gitReadRoute`/`gitOpRoute`) calling `FileService`. Both **sanitize** `stderr` (strip the absolute project path) before returning. `/editor` serves a minimal placeholder page (Plan 3 replaces it with the Monaco app). The engine already enforces the path sandbox, so the routes add no path validation of their own — they just surface the engine's `ok:false` on escape.

**Tech Stack:** Rust (axum, Tokio `spawn_blocking`, serde_json), Swift (swifter, `FileJSON`); routes are build-verified (`cargo build` / `swift build`) + a browser smoke test against the placeholder `/editor`. The engine is already unit-tested (Plan 1).

**Plan scope note:** This is **Plan 2 of 5** for the in-app editor. **Monaco is loaded from the CDN** (decided) — this plan adds NO Monaco/`vs/` assets and NO localhost auto-start. The `/editor` + `/api/file/*` routes run on the existing servers (used by the PWAs when Remote is enabled, exactly like the git PWA routes). Native-host transport (macOS `WKURLSchemeHandler`, Windows Tauri protocol/`invoke`) and the swifter-localhost-binding limitation are deferred to Plans 4–5. The per-project "Editor" button is also Plans 4–5.

---

## Wire contract (both servers — snake_case, matching the engine)

| Route | Method | Input | Returns |
|---|---|---|---|
| `/api/file/tree` | GET | `projectId`, `path` | `FileEntry[]` — `[{ name, path, is_dir }]` |
| `/api/file/read` | GET | `projectId`, `path` | `FileReadResult` — `{ ok, content, mtime, binary, too_large, stderr }` |
| `/api/file/write` | POST | `{ projectId, path, content }` | `FileOpResult` — `{ ok, mtime, stderr }` |
| `/api/file/create` | POST | `{ projectId, path, kind }` | `FileOpResult` |
| `/api/file/rename` | POST | `{ projectId, from, to }` | `FileOpResult` |
| `/api/file/delete` | POST | `{ projectId, path }` | `FileOpResult` |
| `/editor` | GET | — (token via `#hash`, projectId via `?query`) | the editor HTML page |

`stderr` is sanitized: every occurrence of the absolute project root is replaced with `<project>` before the response leaves the server.

---

## File Structure

- **Modify** `src-tauri/src/remote_server.rs` — axum `/api/file/*` + `/editor` handlers + registration + `sanitize_paths`.
- **Create** `src-tauri/remote-assets/editor.html` — placeholder editor page (Plan 3 replaces it).
- **Modify** `Sources/Helm/RemoteServer.swift` — swifter `/api/file/*` + `/editor` routes + `fileReadRoute`/`fileOpRoute` + `sanitize`.
- **Create** `Sources/Helm/EditorWebApp.swift` — `EditorWebApp.html` placeholder string (Plan 3 replaces it).

---

## Task 1: Windows (axum) file routes + /editor

**Files:**
- Modify: `src-tauri/src/remote_server.rs`
- Create: `src-tauri/remote-assets/editor.html`

- [ ] **Step 1: Create the placeholder editor page**

Create `src-tauri/remote-assets/editor.html` (minimal — proves the file API end-to-end in a browser; Plan 3 replaces it with Monaco). Note: deliberately uses no backslash escapes so the macOS Swift-string copy (Task 2) is verbatim.

```html
<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Helm Editor</title>
<style>
  body{font:14px system-ui;margin:0;background:#14121a;color:#e8e6ef;display:flex;height:100vh}
  #tree{width:280px;overflow:auto;border-right:1px solid #2a2733;padding:8px}
  #tree div{padding:4px 6px;cursor:pointer;border-radius:6px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
  #tree div:hover{background:#ffffff14}
  pre{flex:1;margin:0;overflow:auto;padding:12px;white-space:pre-wrap}
</style></head>
<body><div id="tree">Loading…</div><pre id="view">Select a file. (Placeholder — Monaco editor lands in Plan 3.)</pre>
<script>
  let token=(location.hash.length>1)?decodeURIComponent(location.hash.slice(1)).trim():(localStorage.getItem('helm_token')||'');
  if(token) localStorage.setItem('helm_token',token);
  const pid=new URLSearchParams(location.search).get('projectId')||'';
  function api(p,opts){opts=opts||{};opts.headers=Object.assign({'x-helm-token':token,'ngrok-skip-browser-warning':'true'},opts.headers||{});return fetch(p,opts);}
  async function loadTree(rel){
    const r=await api('/api/file/tree?projectId='+encodeURIComponent(pid)+'&path='+encodeURIComponent(rel||''));
    const entries=await r.json(); const t=document.getElementById('tree'); t.innerHTML='';
    if(rel){ const up=document.createElement('div'); up.textContent='⬆ ..'; up.onclick=()=>loadTree(rel.split('/').slice(0,-1).join('/')); t.appendChild(up); }
    (entries||[]).forEach(e=>{ const d=document.createElement('div'); d.textContent=(e.is_dir?'📁 ':'📄 ')+e.name;
      d.onclick=()=>{ e.is_dir?loadTree(e.path):openFile(e.path); }; t.appendChild(d); });
  }
  async function openFile(path){
    const r=await api('/api/file/read?projectId='+encodeURIComponent(pid)+'&path='+encodeURIComponent(path));
    const j=await r.json(); const v=document.getElementById('view');
    v.textContent = j.too_large?'(too large to edit)':(j.binary?'(binary file)':(j.ok?j.content:('Error: '+(j.stderr||'cannot read'))));
  }
  loadTree('');
</script></body></html>
```

- [ ] **Step 2: Add the EDITOR const + sanitize helper + handlers**

In `remote_server.rs`, add the asset constant beside the other `include_str!` consts (near `const INDEX`):

```rust
const EDITOR: &str = include_str!("../remote-assets/editor.html");
```

Add near the other git helpers (`resolve_git_path`, `git_no_project`):

```rust
/// Replace the absolute project root in an error string with a placeholder, so a remote
/// client never sees server filesystem paths.
fn sanitize_paths(s: &str, root: &str) -> String {
    if root.is_empty() { s.to_string() } else { s.replace(root, "<project>") }
}
```

Add the file handlers (mirroring the git handlers; `resolve_git_path` already returns `(path, runtime)`):

```rust
async fn api_file_tree(AxState(ctx): AxState<Ctx>, headers: HeaderMap, Query(q): Query<HashMap<String, String>>) -> Response {
    if !header_ok(&ctx, &headers) { return unauth(); }
    let Some((path, rt)) = q.get("projectId").and_then(|id| resolve_git_path(&ctx, id)) else { return json(serde_json::json!([])); };
    let rel = q.get("path").cloned().unwrap_or_default();
    let entries = tokio::task::spawn_blocking(move || crate::file_service::list_dir(&path, &rel, &rt)).await.unwrap_or_default();
    json(serde_json::to_value(entries).unwrap_or(serde_json::Value::Null))
}

async fn api_file_read(AxState(ctx): AxState<Ctx>, headers: HeaderMap, Query(q): Query<HashMap<String, String>>) -> Response {
    if !header_ok(&ctx, &headers) { return unauth(); }
    let Some((path, rt)) = q.get("projectId").and_then(|id| resolve_git_path(&ctx, id)) else { return json(serde_json::json!({ "ok": false, "stderr": "unknown project" })); };
    let rel = q.get("path").cloned().unwrap_or_default();
    let san = path.clone();
    let mut r = tokio::task::spawn_blocking(move || crate::file_service::read_file(&path, &rel, &rt)).await.unwrap_or_default();
    r.stderr = sanitize_paths(&r.stderr, &san);
    json(serde_json::to_value(r).unwrap_or(serde_json::Value::Null))
}

async fn api_file_write(AxState(ctx): AxState<Ctx>, headers: HeaderMap, body: Bytes) -> Response {
    if !header_ok(&ctx, &headers) { return unauth(); }
    let v = body_obj(&body);
    let Some((path, rt)) = git_body_path(&ctx, &v) else { return git_no_project(); };
    let rel = git_str(&v, "path").to_string();
    let content = git_str(&v, "content").to_string();
    let san = path.clone();
    let mut r = tokio::task::spawn_blocking(move || crate::file_service::write_file(&path, &rel, &content, &rt)).await.unwrap_or_default();
    r.stderr = sanitize_paths(&r.stderr, &san);
    json(serde_json::to_value(r).unwrap_or(serde_json::Value::Null))
}

async fn api_file_create(AxState(ctx): AxState<Ctx>, headers: HeaderMap, body: Bytes) -> Response {
    if !header_ok(&ctx, &headers) { return unauth(); }
    let v = body_obj(&body);
    let Some((path, rt)) = git_body_path(&ctx, &v) else { return git_no_project(); };
    let rel = git_str(&v, "path").to_string();
    let kind = git_str(&v, "kind").to_string();
    let san = path.clone();
    let mut r = tokio::task::spawn_blocking(move || crate::file_service::create(&path, &rel, &kind, &rt)).await.unwrap_or_default();
    r.stderr = sanitize_paths(&r.stderr, &san);
    json(serde_json::to_value(r).unwrap_or(serde_json::Value::Null))
}

async fn api_file_rename(AxState(ctx): AxState<Ctx>, headers: HeaderMap, body: Bytes) -> Response {
    if !header_ok(&ctx, &headers) { return unauth(); }
    let v = body_obj(&body);
    let Some((path, rt)) = git_body_path(&ctx, &v) else { return git_no_project(); };
    let from = git_str(&v, "from").to_string();
    let to = git_str(&v, "to").to_string();
    let san = path.clone();
    let mut r = tokio::task::spawn_blocking(move || crate::file_service::rename(&path, &from, &to, &rt)).await.unwrap_or_default();
    r.stderr = sanitize_paths(&r.stderr, &san);
    json(serde_json::to_value(r).unwrap_or(serde_json::Value::Null))
}

async fn api_file_delete(AxState(ctx): AxState<Ctx>, headers: HeaderMap, body: Bytes) -> Response {
    if !header_ok(&ctx, &headers) { return unauth(); }
    let v = body_obj(&body);
    let Some((path, rt)) = git_body_path(&ctx, &v) else { return git_no_project(); };
    let rel = git_str(&v, "path").to_string();
    let san = path.clone();
    let mut r = tokio::task::spawn_blocking(move || crate::file_service::delete(&path, &rel, &rt)).await.unwrap_or_default();
    r.stderr = sanitize_paths(&r.stderr, &san);
    json(serde_json::to_value(r).unwrap_or(serde_json::Value::Null))
}
```

- [ ] **Step 3: Register the routes**

In the `Router::new()…` chain (next to the git routes), add:

```rust
        .route("/editor", get(|| async { asset(EDITOR, "text/html; charset=utf-8") }))
        .route("/api/file/tree", get(api_file_tree))
        .route("/api/file/read", get(api_file_read))
        .route("/api/file/write", post(api_file_write))
        .route("/api/file/create", post(api_file_create))
        .route("/api/file/rename", post(api_file_rename))
        .route("/api/file/delete", post(api_file_delete))
```

- [ ] **Step 4: Build**

Run: `cd ~/Workspace/personal/helm-windows && cargo build`
Expected: Build succeeds. (`resolve_git_path`, `git_body_path`, `git_str`, `git_no_project`, `header_ok`, `body_obj`, `json`, `asset`, `Bytes`, `Query`, `HashMap` are the existing helpers/imports from the git routes — reuse them as-is.)

- [ ] **Step 5: Commit**

```bash
cd ~/Workspace/personal/helm-windows
git add src-tauri/src/remote_server.rs src-tauri/remote-assets/editor.html
git commit -m "feat(editor): add /api/file/* + /editor routes to the Windows server

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 2: macOS (swifter) file routes + /editor

**Files:**
- Modify: `Sources/Helm/RemoteServer.swift`
- Create: `Sources/Helm/EditorWebApp.swift`

- [ ] **Step 1: Create the placeholder editor page (Swift string)**

Create `Sources/Helm/EditorWebApp.swift` — the SAME page as the Windows `editor.html` (Task 1 Step 1), verbatim inside a Swift multi-line string (the page has no backslashes, so it drops in unchanged):

```swift
import Foundation

enum EditorWebApp {
    static let html = """
    <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
    <title>Helm Editor</title>
    <style>
      body{font:14px system-ui;margin:0;background:#14121a;color:#e8e6ef;display:flex;height:100vh}
      #tree{width:280px;overflow:auto;border-right:1px solid #2a2733;padding:8px}
      #tree div{padding:4px 6px;cursor:pointer;border-radius:6px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
      #tree div:hover{background:#ffffff14}
      pre{flex:1;margin:0;overflow:auto;padding:12px;white-space:pre-wrap}
    </style></head>
    <body><div id="tree">Loading…</div><pre id="view">Select a file. (Placeholder — Monaco editor lands in Plan 3.)</pre>
    <script>
      let token=(location.hash.length>1)?decodeURIComponent(location.hash.slice(1)).trim():(localStorage.getItem('helm_token')||'');
      if(token) localStorage.setItem('helm_token',token);
      const pid=new URLSearchParams(location.search).get('projectId')||'';
      function api(p,opts){opts=opts||{};opts.headers=Object.assign({'x-helm-token':token,'ngrok-skip-browser-warning':'true'},opts.headers||{});return fetch(p,opts);}
      async function loadTree(rel){
        const r=await api('/api/file/tree?projectId='+encodeURIComponent(pid)+'&path='+encodeURIComponent(rel||''));
        const entries=await r.json(); const t=document.getElementById('tree'); t.innerHTML='';
        if(rel){ const up=document.createElement('div'); up.textContent='⬆ ..'; up.onclick=()=>loadTree(rel.split('/').slice(0,-1).join('/')); t.appendChild(up); }
        (entries||[]).forEach(e=>{ const d=document.createElement('div'); d.textContent=(e.is_dir?'📁 ':'📄 ')+e.name;
          d.onclick=()=>{ e.is_dir?loadTree(e.path):openFile(e.path); }; t.appendChild(d); });
      }
      async function openFile(path){
        const r=await api('/api/file/read?projectId='+encodeURIComponent(pid)+'&path='+encodeURIComponent(path));
        const j=await r.json(); const v=document.getElementById('view');
        v.textContent = j.too_large?'(too large to edit)':(j.binary?'(binary file)':(j.ok?j.content:('Error: '+(j.stderr||'cannot read'))));
      }
      loadTree('');
    </script></body></html>
    """
}
```

- [ ] **Step 2: Add the sanitize helper + route closures + routes**

In `RemoteServer.swift`, add a sanitize helper near the other `RemoteServer.` statics:

```swift
    static func sanitize(_ s: String, root: String) -> String {
        root.isEmpty ? s : s.replacingOccurrences(of: root, with: "<project>")
    }
```

Add the file route closure helpers next to `gitReadRoute`/`gitOpRoute` (they mirror those, but read the extra `path` query and call `FileService`):

```swift
    private func fileReadRoute(_ make: @escaping @Sendable (String, String) async -> Data) -> (HttpRequest) -> HttpResponse {
        return { [weak self] request in
            guard let self else { return RemoteServer.http(Data("forbidden".utf8), "text/plain", status: 403, reason: "Forbidden") }
            guard self.authorized(request) else { return self.gitForbidden() }
            let raw = request.queryParams.first { $0.0 == "projectId" }?.1
            let pid = raw?.removingPercentEncoding ?? raw
            guard let path = self.gitPath(pid) else {
                return RemoteServer.http(Data("{}".utf8), "application/json", status: 404, reason: "Not Found")
            }
            let relRaw = request.queryParams.first { $0.0 == "path" }?.1
            let rel = relRaw?.removingPercentEncoding ?? relRaw ?? ""
            return RemoteServer.http(RemoteServer.blocking { await make(path, rel) }, "application/json")
        }
    }

    private func fileOpRoute(_ op: @escaping @Sendable (String, [String: Any]) async -> FileOpResult) -> (HttpRequest) -> HttpResponse {
        return { [weak self] request in
            guard let self else { return RemoteServer.http(Data("forbidden".utf8), "text/plain", status: 403, reason: "Forbidden") }
            guard self.authorized(request) else { return self.gitForbidden() }
            let body = ((try? JSONSerialization.jsonObject(with: Data(request.body))) as? [String: Any]) ?? [:]
            guard let path = self.gitPath(body["projectId"] as? String) else {
                return RemoteServer.http(Data("{\"ok\":false,\"stderr\":\"unknown project\"}".utf8), "application/json", status: 404, reason: "Not Found")
            }
            var result = RemoteServer.blocking { await op(path, body) }
            result.stderr = RemoteServer.sanitize(result.stderr, root: path)
            return RemoteServer.http(FileJSON.encode(result), "application/json")
        }
    }
```

Register the routes where the other `server[...]` routes are set up (next to the `/api/git/*` routes):

```swift
        server["/editor"] = { _ in RemoteServer.http(Data(EditorWebApp.html.utf8), "text/html; charset=utf-8") }
        server["/api/file/tree"] = fileReadRoute { FileJSON.encode(await FileService.listDir(root: $0, rel: $1)) }
        server["/api/file/read"] = fileReadRoute { p, rel in
            var r = await FileService.read(root: p, rel: rel)
            r.stderr = RemoteServer.sanitize(r.stderr, root: p)
            return FileJSON.encode(r)
        }
        server["/api/file/write"] = fileOpRoute { await FileService.write(root: $0, rel: $1["path"] as? String ?? "", content: $1["content"] as? String ?? "") }
        server["/api/file/create"] = fileOpRoute { await FileService.create(root: $0, rel: $1["path"] as? String ?? "", kind: $1["kind"] as? String ?? "file") }
        server["/api/file/rename"] = fileOpRoute { await FileService.rename(root: $0, from: $1["from"] as? String ?? "", to: $1["to"] as? String ?? "") }
        server["/api/file/delete"] = fileOpRoute { await FileService.delete(root: $0, rel: $1["path"] as? String ?? "") }
```

> Note: `FileReadResult`/`FileOpResult` are `var`-mutable structs (Plan 1) so `result.stderr = …` works. `FileService.listDir` returns `[FileEntry]` — `FileJSON.encode` serializes it as a JSON array with snake_case keys (`is_dir`). `gitPath`, `authorized`, `gitForbidden`, `RemoteServer.blocking`, `RemoteServer.http` are the existing helpers used by the git routes.

- [ ] **Step 3: Build**

Run: `cd ~/Workspace/personal/Helm && swift build`
Expected: Build succeeds.

- [ ] **Step 4: Commit**

```bash
cd ~/Workspace/personal/Helm
git add Sources/Helm/RemoteServer.swift Sources/Helm/EditorWebApp.swift
git commit -m "feat(editor): add /api/file/* + /editor routes to the macOS server

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Manual smoke test (the user runs; routes have no unit harness)

On either app, enable Remote, then open `http://<server-url>/editor?projectId=<a real project id>#<token>` in a browser:
- The left pane lists the project's root files/folders (proves `tree` + auth + the snake_case `is_dir` contract).
- Clicking a folder navigates into it; `⬆ ..` goes up (proves relative-path traversal).
- Clicking a text file shows its contents (proves `read`); a binary or >2 MiB file shows `(binary file)` / `(too large to edit)` (proves the guards).
- A request with a wrong/absent token returns 403 (proves auth); an injected `path=../something` is refused by the engine (proves the sandbox over the wire).
- (Write/create/rename/delete have no placeholder UI yet — they're exercised by the Monaco app in Plan 3 — but are reachable now via the routes.)

---

## Self-Review

**Spec coverage (backend-serving slice):** all six `/api/file/*` routes + `/editor` exist on BOTH servers, token-gated, calling the Plan 1 engine, with `stderr` sanitized. Monaco is CDN-loaded (decided) so no asset/`vs/` work. Localhost auto-start + native-host transport are explicitly deferred to Plans 4–5 (noted), as is the per-project Editor button.

**Security:** every route checks the token first (`header_ok`/`authorized`) before any work, reusing the constant-time git-route auth. The engine enforces the path sandbox, so a wire `path=../x`/absolute is refused with `ok:false` (no separate route validation needed — the engine contains it). `stderr` is sanitized to strip the absolute project root before leaving the server (the info-leak the Plan 1 reviewer flagged for this layer). No shell; blocking file ops run on `spawn_blocking` (Windows) / `RemoteServer.blocking` (macOS) so they don't stall the event loop.

**Placeholder scan:** none — complete code. The `/editor` page is an intentional, labeled placeholder (Plan 3 replaces it), not a plan placeholder; it is fully functional (tree + read) for end-to-end verification.

**Type consistency:** routes return the Plan 1 models verbatim (`FileEntry[]`, `FileReadResult`, `FileOpResult`) — snake_case on both servers (`is_dir`, `too_large`). The placeholder JS reads exactly those keys (`e.is_dir`, `j.too_large`, `j.binary`, `j.ok`, `j.content`). Windows reuses `resolve_git_path`/`git_body_path`/`git_str`/`git_no_project`; macOS reuses `gitPath`/`authorized`/`gitForbidden`/`RemoteServer.blocking` — all confirmed to exist from the git routes.

**Deliberate scope limits:** placeholder `/editor` (Monaco in Plan 3); no localhost auto-start / native transport (Plans 4–5); no Editor button (Plans 4–5); routes are build-verified + manual smoke (no server unit-test harness, consistent with the git PWA routes — the boundary test remains deferred for the documented Tauri `AppHandle<Wry>` vs mock-runtime reason).
