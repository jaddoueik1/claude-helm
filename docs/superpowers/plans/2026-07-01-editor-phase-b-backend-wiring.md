# Editor Phase B — Plan 4: Backend Wiring of the New Ops

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Expose the four new file-engine ops — `list_all`, `read_bytes`, `search`, `format` — over all four editor transports (macOS swifter HTTP + `WKURLSchemeHandler`; Windows axum HTTP + Tauri custom protocol), token-gated and `stderr`-sanitized exactly like the existing file ops, and cap `format`'s input size at the engine so the network-reachable op is bounded.

**Architecture:** Each transport already has a file-op dispatch pattern (route table / switch, project-root resolution from `projectId`, snake_case JSON encoding, token gate on the HTTP servers, `stderr` path-sanitization). This plan mirrors that pattern for the four new ops — no new abstractions except one generic macOS POST helper (`fileBodyRoute`) for the non-`FileOpResult` return types. The result structs (`FileListResult`, `FileBytesResult`, `SearchResult`, `FileFormatResult`) already exist and auto-serialize (Swift `FileJSON.encode` / Rust serde), so no transport-side type registration is needed. The editor web app JS is **not** touched here (that is Plans 5–6), so the two byte-identical editor-app copies stay identical trivially.

**Tech Stack:** Swift (`RemoteServer` swifter routes, `EditorSchemeHandler` `WKURLSchemeHandler`), Rust (`remote_server` axum handlers, `editor_protocol` Tauri protocol). Verified by `swift build`, `swift test --filter FileServiceTests`, `cargo build`, `cargo test file_service`, plus manual smoke (routes are build-verified per the spec's testing plan).

**Scope note:** Phase B **Plan 4 of 6** (spec: `docs/superpowers/specs/2026-06-30-editor-phase-b-navigation-fileops-design.md`, §Architecture & data flow). Backend only — the editor UI that calls these endpoints is Plans 5 (quick-open + search panel) and 6 (format command/on-save, image preview, large-file read-only, trash confirm copy). **Deferred (documented):** (a) a `format` execution timeout — a wedged formatter can't be killed without engine child-handle plumbing; the input-size cap added here removes the main DoS lever, and the allowlisted formatters all read-to-EOF-then-emit, so this is a tracked follow-up not a blocker; (b) the spec's "confirmed hard-delete on trash failure" `force` flag — it would ripple a signature change through both engines and all four transports for a rarely-hit path (native trash is reliable); a trash failure surfaces a clear `ok:false` error, and the fallback can be added with the trash UI in Plan 6.

## Endpoint contract (what Plans 5–6 will call)

| Endpoint | Method | Request | Response struct |
|---|---|---|---|
| `/api/file/list-all` | GET | `?projectId=<id>` | `FileListResult { paths, truncated }` |
| `/api/file/read-bytes` | GET | `?projectId=<id>&path=<rel>` | `FileBytesResult { ok, base64, mime, too_large, stderr }` |
| `/api/file/search` | POST | `{ projectId, query, regex?, caseInsensitive? }` | `SearchResult { matches, truncated }` |
| `/api/file/format` | POST | `{ projectId, path, content }` | `FileFormatResult { ok, formatted, stderr }` |

On the HTTP servers every request carries the `x-helm-token` header (unchanged gate); the scheme handler and Tauri protocol are same-origin and ungated (unchanged). `stderr` is path-sanitized for `read-bytes` and `format` (the ops that carry `stderr`); `list-all` and `search` have no `stderr` field. The search query is passed straight to the engine, which is the argv-injection safety boundary (`-e`/`-F`/`--`, no shell — already implemented and tested in Plan 2).

---

## Task 1: Engine — cap `format` input size (both engines, TDD)

**Files:**
- Modify: `helm-windows/src-tauri/src/file_service.rs`
- Modify: `Helm/Sources/HelmCore/Services/FileService.swift`
- Modify: `helm-windows/src-tauri/src/file_service.rs` (tests) and `Helm/Tests/HelmCoreTests/FileServiceTests.swift`

`format` streams `content` to a subprocess with no bound; every other engine op is capped. Cap the format payload at the edit cap (`MAX_FILE_BYTES` / `maxFileBytes`, 2 MiB) — you only ever format an editable buffer — so a network caller can't feed an unbounded stream. The check runs before the formatter is even looked up, so it's deterministic and needs no formatter installed.

- [ ] **Step 1: Rust — write the failing test**

Append to the `mod tests` block in `file_service.rs`:

```rust
    #[test]
    fn format_refuses_oversize_content() {
        let root = tmp_root();
        let big = "a".repeat(MAX_FILE_BYTES as usize + 1);
        let r = format(&root, "a.rs", &big, &ClaudeRuntime::Native);
        assert!(!r.ok);
        assert!(r.stderr.contains("too large"), "stderr: {}", r.stderr);
        fs::remove_dir_all(&root).ok();
    }
```

- [ ] **Step 2: Rust — run it red**

Run: `cd ~/Workspace/personal/helm-windows && cargo test --manifest-path src-tauri/Cargo.toml format_refuses_oversize_content 2>&1 | tail -15`
Expected: FAIL (no size guard yet; a 2 MiB `.rs` buffer is handed to rustfmt).

- [ ] **Step 3: Rust — add the cap**

In `format`, add the size guard immediately after the sandbox resolve and before the extension lookup:

```rust
pub fn format(root: &str, rel: &str, content: &str, rt: &ClaudeRuntime) -> FileFormatResult {
    let Some(joined) = resolve_in_root(root, rel) else { return fmt_err("path escapes project root"); };
    if content.len() > MAX_FILE_BYTES as usize { return fmt_err("file too large to format"); }
    let ext = ext_of(rel);
```

(Leave the rest of `format` unchanged.)

- [ ] **Step 4: Rust — run it green**

Run: `cd ~/Workspace/personal/helm-windows && cargo test --manifest-path src-tauri/Cargo.toml file_service 2>&1 | grep "test result"`
Expected: all `file_service` tests pass (now 17).

- [ ] **Step 5: Swift — write the failing test**

Append to `FileServiceTests.swift`:

```swift
    func testFormatRefusesOversizeContent() async throws {
        let root = try tmpRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let big = String(repeating: "a", count: FileService.maxFileBytes + 1)
        let r = await FileService.format(root: root, rel: "a.rs", content: big)
        XCTAssertFalse(r.ok)
        XCTAssertTrue(r.stderr.contains("too large"), r.stderr)
    }
```

- [ ] **Step 6: Swift — run it red**

Run: `cd ~/Workspace/personal/Helm && swift test --filter FileServiceTests/testFormatRefusesOversizeContent 2>&1 | tail -15`
Expected: FAIL.

- [ ] **Step 7: Swift — add the cap**

In `format`, add the guard immediately after the sandbox guard and before the extension lookup:

```swift
            guard let joined = resolveInRoot(root: root, rel: rel), canonicalContained(root: root, joined: joined) else {
                return FileFormatResult(ok: false, stderr: "path escapes project root")
            }
            if content.utf8.count > maxFileBytes { return FileFormatResult(ok: false, stderr: "file too large to format") }
            let ext = extOf(rel)
```

- [ ] **Step 8: Swift — run it green**

Run: `cd ~/Workspace/personal/Helm && swift test --filter FileServiceTests 2>&1 | grep "Executed"`
Expected: `Executed 17 tests, with 0 failures`.

- [ ] **Step 9: Commit (both repos)**

```bash
cd ~/Workspace/personal/helm-windows && git add src-tauri/src/file_service.rs && git commit -m "feat(editor): cap format input at the edit size limit (Rust)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
cd ~/Workspace/personal/Helm && git add Sources/HelmCore/Services/FileService.swift Tests/HelmCoreTests/FileServiceTests.swift && git commit -m "feat(editor): cap format input at the edit size limit (Swift)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 2: macOS HTTP — wire the four ops in `RemoteServer`

**Files:**
- Modify: `Helm/Sources/Helm/RemoteServer.swift`

Add one generic POST helper (`fileBodyRoute`) for the non-`FileOpResult` return types (search/format), then register the four routes. `fileReadRoute` (which returns `Data` from a `(root, rel)` closure) is reused as-is for the two GET ops.

- [ ] **Step 1: Add the `fileBodyRoute` helper**

Immediately after the existing `fileOpRoute(...)` function (it ends around line 428), add — this is `fileOpRoute` with the closure returning `Data` (so the closure encodes its own result type) instead of a `FileOpResult`; the guards are identical:

```swift
    private func fileBodyRoute(_ make: @escaping @Sendable (String, [String: Any]) async -> Data) -> (HttpRequest) -> HttpResponse {
        return { [weak self] request in
            guard let self else { return RemoteServer.http(Data("forbidden".utf8), "text/plain", status: 403, reason: "Forbidden") }
            guard self.authorized(request) else { return self.gitForbidden() }
            let body = ((try? JSONSerialization.jsonObject(with: Data(request.body))) as? [String: Any]) ?? [:]
            guard let path = self.gitPath(body["projectId"] as? String) else {
                return RemoteServer.http(Data("{\"ok\":false,\"stderr\":\"unknown project\"}".utf8), "application/json", status: 404, reason: "Not Found")
            }
            return RemoteServer.http(RemoteServer.blocking { await make(path, body) }, "application/json")
        }
    }
```

- [ ] **Step 2: Register the four routes**

In `fileRoutes()`, after the existing `server["/api/file/delete"] = ...` line, add:

```swift
        server["/api/file/list-all"] = fileReadRoute { p, _ in FileJSON.encode(await FileService.listAll(root: p)) }
        server["/api/file/read-bytes"] = fileReadRoute { p, rel in
            var r = await FileService.readBytes(root: p, rel: rel)
            r.stderr = RemoteServer.sanitize(r.stderr, root: p)
            return FileJSON.encode(r)
        }
        server["/api/file/search"] = fileBodyRoute { p, b in
            FileJSON.encode(await FileService.search(root: p, query: b["query"] as? String ?? "", regex: b["regex"] as? Bool ?? false, caseInsensitive: b["caseInsensitive"] as? Bool ?? false))
        }
        server["/api/file/format"] = fileBodyRoute { p, b in
            var r = await FileService.format(root: p, rel: b["path"] as? String ?? "", content: b["content"] as? String ?? "")
            r.stderr = RemoteServer.sanitize(r.stderr, root: p)
            return FileJSON.encode(r)
        }
```

- [ ] **Step 3: Build**

Run: `cd ~/Workspace/personal/Helm && swift build`
Expected: Build succeeds.

- [ ] **Step 4: Commit**

```bash
cd ~/Workspace/personal/Helm && git add Sources/Helm/RemoteServer.swift && git commit -m "feat(editor): wire list-all/read-bytes/search/format on the macOS HTTP server

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 3: macOS scheme handler — wire the four ops in `EditorSchemeHandler`

**Files:**
- Modify: `Helm/Sources/Helm/Views/EditorSchemeHandler.swift`

The handler switches on `path`, with `root` fixed to the tab's project (the request's `projectId` is ignored on purpose), `q(_:)` reading query params, `b(_:)` reading string body keys, and `obj` the parsed JSON body. Mirror the existing cases.

- [ ] **Step 1: Add the four cases**

In the `switch` inside `respond()`, add these cases alongside the existing `/api/file/*` cases (before the `default`), matching the surrounding style (each assigns to the `json` Data var):

```swift
        case "/api/file/list-all":
            json = FileJSON.encode(await FileService.listAll(root: root))
        case "/api/file/read-bytes":
            var r = await FileService.readBytes(root: root, rel: q("path")); r.stderr = RemoteServer.sanitize(r.stderr, root: root)
            json = FileJSON.encode(r)
        case "/api/file/search":
            json = FileJSON.encode(await FileService.search(root: root, query: b("query"), regex: (obj["regex"] as? Bool) ?? false, caseInsensitive: (obj["caseInsensitive"] as? Bool) ?? false))
        case "/api/file/format":
            var r = await FileService.format(root: root, rel: b("path"), content: b("content")); r.stderr = RemoteServer.sanitize(r.stderr, root: root)
            json = FileJSON.encode(r)
```

(If the local param helpers are named differently than `q`/`b`/`obj`, use whatever the existing `/api/file/read` and `/api/file/write` cases in this same switch use — match them exactly.)

- [ ] **Step 2: Build**

Run: `cd ~/Workspace/personal/Helm && swift build`
Expected: Build succeeds.

- [ ] **Step 3: Commit**

```bash
cd ~/Workspace/personal/Helm && git add Sources/Helm/Views/EditorSchemeHandler.swift && git commit -m "feat(editor): wire list-all/read-bytes/search/format in the macOS scheme handler

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 4: Windows HTTP — wire the four ops in `remote_server`

**Files:**
- Modify: `helm-windows/src-tauri/src/remote_server.rs`

Add four routes to the axum router and four handlers mirroring the existing `api_file_*` fns (token gate via `header_ok`/`unauth`, project+runtime via `resolve_git_path` for GET / `git_body_path` for POST, `spawn_blocking` the sync engine call, `sanitize_paths` on `stderr`). All four result structs derive `Default`, so `.unwrap_or_default()` on the join result is valid.

- [ ] **Step 1: Add the routes**

In the router builder, after `.route("/api/file/delete", post(api_file_delete))`, add:

```rust
        .route("/api/file/list-all", get(api_file_list_all))
        .route("/api/file/read-bytes", get(api_file_read_bytes))
        .route("/api/file/search", post(api_file_search))
        .route("/api/file/format", post(api_file_format))
```

- [ ] **Step 2: Add the handlers**

After `api_file_delete` (immediately before the `// ---- Git read handlers ----` comment), add:

```rust
async fn api_file_list_all(AxState(ctx): AxState<Ctx>, headers: HeaderMap, Query(q): Query<HashMap<String, String>>) -> Response {
    if !header_ok(&ctx, &headers) { return unauth(); }
    let Some((path, rt)) = q.get("projectId").and_then(|id| resolve_git_path(&ctx, id)) else { return json(serde_json::json!({})); };
    let r = tokio::task::spawn_blocking(move || crate::file_service::list_all(&path, &rt)).await.unwrap_or_default();
    json(serde_json::to_value(r).unwrap_or(serde_json::Value::Null))
}

async fn api_file_read_bytes(AxState(ctx): AxState<Ctx>, headers: HeaderMap, Query(q): Query<HashMap<String, String>>) -> Response {
    if !header_ok(&ctx, &headers) { return unauth(); }
    let Some((path, rt)) = q.get("projectId").and_then(|id| resolve_git_path(&ctx, id)) else { return json(serde_json::json!({ "ok": false, "stderr": "unknown project" })); };
    let rel = q.get("path").cloned().unwrap_or_default();
    let san = path.clone();
    let mut r = tokio::task::spawn_blocking(move || crate::file_service::read_bytes(&path, &rel, &rt)).await.unwrap_or_default();
    r.stderr = sanitize_paths(&r.stderr, &san);
    json(serde_json::to_value(r).unwrap_or(serde_json::Value::Null))
}

async fn api_file_search(AxState(ctx): AxState<Ctx>, headers: HeaderMap, body: Bytes) -> Response {
    if !header_ok(&ctx, &headers) { return unauth(); }
    let v = body_obj(&body);
    let Some((path, rt)) = git_body_path(&ctx, &v) else { return git_no_project(); };
    let query = git_str(&v, "query").to_string();
    let regex = v.get("regex").and_then(serde_json::Value::as_bool).unwrap_or(false);
    let ci = v.get("caseInsensitive").and_then(serde_json::Value::as_bool).unwrap_or(false);
    let r = tokio::task::spawn_blocking(move || crate::file_service::search(&path, &query, regex, ci, &rt)).await.unwrap_or_default();
    json(serde_json::to_value(r).unwrap_or(serde_json::Value::Null))
}

async fn api_file_format(AxState(ctx): AxState<Ctx>, headers: HeaderMap, body: Bytes) -> Response {
    if !header_ok(&ctx, &headers) { return unauth(); }
    let v = body_obj(&body);
    let Some((path, rt)) = git_body_path(&ctx, &v) else { return git_no_project(); };
    let rel = git_str(&v, "path").to_string();
    let content = git_str(&v, "content").to_string();
    let san = path.clone();
    let mut r = tokio::task::spawn_blocking(move || crate::file_service::format(&path, &rel, &content, &rt)).await.unwrap_or_default();
    r.stderr = sanitize_paths(&r.stderr, &san);
    json(serde_json::to_value(r).unwrap_or(serde_json::Value::Null))
}
```

- [ ] **Step 3: Build**

Run: `cd ~/Workspace/personal/helm-windows && cargo build 2>&1 | tail -8`
Expected: Build succeeds. (If `git_body_path`/`git_no_project` are named differently, grep the existing POST handlers — they use whatever the `api_file_write` handler uses — and match.)

- [ ] **Step 4: Commit**

```bash
cd ~/Workspace/personal/helm-windows && git add src-tauri/src/remote_server.rs && git commit -m "feat(editor): wire list-all/read-bytes/search/format on the Windows HTTP server

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 5: Windows Tauri protocol — wire the four ops in `editor_protocol`

**Files:**
- Modify: `helm-windows/src-tauri/src/editor_protocol.rs`

`handle_editor_request` is synchronous and matches on `path`, resolving `(root, rt)` via `resolve(app, &q("projectId"))` (GET) or from the JSON body (POST). Mirror the existing arms.

- [ ] **Step 1: Add the four match arms**

In the `match path.as_str()` block, add these arms before the final `_ => resp(404, ...)`:

```rust
        "/api/file/list-all" => {
            let Some((root, rt)) = resolve(app, &q("projectId")) else { return resp(404, "application/json", b"{}".to_vec()); };
            let r = crate::file_service::list_all(&root, &rt);
            resp(200, "application/json", serde_json::to_vec(&r).unwrap_or_default())
        }
        "/api/file/read-bytes" => {
            let Some((root, rt)) = resolve(app, &q("projectId")) else { return resp(404, "application/json", br#"{"ok":false,"stderr":"unknown project"}"#.to_vec()); };
            let mut r = crate::file_service::read_bytes(&root, &q("path"), &rt);
            r.stderr = crate::remote_server::sanitize_paths(&r.stderr, &root);
            resp(200, "application/json", serde_json::to_vec(&r).unwrap_or_default())
        }
        "/api/file/search" => {
            let body: serde_json::Value = serde_json::from_slice(req.body()).unwrap_or(serde_json::Value::Null);
            let bs = |k: &str| body.get(k).and_then(|v| v.as_str()).unwrap_or("").to_string();
            let bb = |k: &str| body.get(k).and_then(|v| v.as_bool()).unwrap_or(false);
            let Some((root, rt)) = resolve(app, &bs("projectId")) else { return resp(404, "application/json", b"{}".to_vec()); };
            let r = crate::file_service::search(&root, &bs("query"), bb("regex"), bb("caseInsensitive"), &rt);
            resp(200, "application/json", serde_json::to_vec(&r).unwrap_or_default())
        }
        "/api/file/format" => {
            let body: serde_json::Value = serde_json::from_slice(req.body()).unwrap_or(serde_json::Value::Null);
            let bs = |k: &str| body.get(k).and_then(|v| v.as_str()).unwrap_or("").to_string();
            let Some((root, rt)) = resolve(app, &bs("projectId")) else { return resp(404, "application/json", br#"{"ok":false,"stderr":"unknown project"}"#.to_vec()); };
            let mut r = crate::file_service::format(&root, &bs("path"), &bs("content"), &rt);
            r.stderr = crate::remote_server::sanitize_paths(&r.stderr, &root);
            resp(200, "application/json", serde_json::to_vec(&r).unwrap_or_default())
        }
```

- [ ] **Step 2: Build**

Run: `cd ~/Workspace/personal/helm-windows && cargo build 2>&1 | tail -8`
Expected: Build succeeds.

- [ ] **Step 3: Commit**

```bash
cd ~/Workspace/personal/helm-windows && git add src-tauri/src/editor_protocol.rs && git commit -m "feat(editor): wire list-all/read-bytes/search/format in the Tauri protocol

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Final build/test gate (run after all tasks)

```bash
cd ~/Workspace/personal/Helm && swift build && swift test --filter FileServiceTests 2>&1 | grep "Executed"
cd ~/Workspace/personal/helm-windows && cargo build && cargo test --manifest-path src-tauri/Cargo.toml file_service 2>&1 | grep "test result"
```
Expected: Swift 17/17, Rust file_service 17/17, both builds clean.

## Manual smoke test (needs the running apps)

With Remote enabled and a project open in the editor, exercise each new endpoint (e.g. via the browser devtools console against the editor origin, with the `x-helm-token` header):
- `GET /api/file/list-all?projectId=<id>` → `{ paths: [...], truncated: false }`.
- `GET /api/file/read-bytes?projectId=<id>&path=<a.png>` → `{ ok: true, base64: "...", mime: "image/png" }`.
- `POST /api/file/search {projectId, query:"needle"}` → `{ matches: [...], truncated }`.
- `POST /api/file/format {projectId, path:"a.ts", content:"const x=1"}` → `{ ok: true, formatted: "const x = 1;\n" }` (prettier present) or `{ ok:false, stderr:"formatter not available" }`.
Confirm each is `403` without the token on the HTTP servers, and that `stderr` on a forced error shows `<project>` instead of the real root.

## Self-Review

**Spec coverage:** §Architecture & data flow — "each op exposed identically on all four transports: the HTTP `/api/file/*` routes (both servers, token-gated, `stderr`-sanitized), the macOS scheme handler, and the Tauri protocol." All four ops wired on all four transports (Tasks 2–5). §Security "Caps surfaced" — `format` gains an input-size cap (Task 1) alongside the already-bounded `list_all`/`search`/`read_bytes`; the search query stays a pattern operand handled by the engine's argv-safe layer; token gating + `stderr` sanitization reuse the existing helpers unchanged.

**Placeholder scan:** none — concrete code for every transport. The two "match the existing helper name" notes (macOS scheme-handler param helpers; Rust `git_body_path`/`git_no_project`) point at the exact sibling op to copy, not a vague instruction.

**Type consistency:** endpoints, methods, and body keys match the table above and the existing convention (`projectId`, `path`, `content`; camelCase `caseInsensitive` on request, snake_case `too_large` on response via the encoders). Engine signatures used verbatim: Swift `listAll(root:)`, `readBytes(root:rel:)`, `search(root:query:regex:caseInsensitive:)`, `format(root:rel:content:)`; Rust `list_all(&path,&rt)`, `read_bytes(&path,&rel,&rt)`, `search(&path,&query,regex,ci,&rt)`, `format(&path,&rel,&content,&rt)`. `stderr` sanitized only on the two ops that carry it. Result structs already `Encodable`/`Serialize` + `Default`, so no registration and `.unwrap_or_default()` is valid.

**Deliberate limits:** no editor-app JS changes (Plans 5–6 own the UI; byte-identity preserved for free); `format` timeout and trash `force`-fallback deferred with rationale above; routes are build-verified + manual-smoke (consistent with the spec's testing plan — the engine ops they call are already unit-tested).
