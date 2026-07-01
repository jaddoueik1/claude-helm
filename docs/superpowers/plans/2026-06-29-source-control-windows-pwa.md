# Windows PWA Source Control Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Expose full source control from the Windows-served PWA — token-gated `/api/git/*` Axum routes on `remote_server.rs` (with the Rust argv-injection guard), and the source-control screen in `remote-assets/index.html`, kept byte-in-sync with the macOS PWA (Plan 3).

**Architecture:** The Rust git engine (`git_service.rs`) already has every op + `commit_diff`. This plan ports the `GitArg` validator to Rust (`helm-core`), adds Axum handlers that resolve `(path, runtime)` from the project store, validate `file`/`name`/`sha`, run the blocking git op on a `spawn_blocking` thread, and return snake_case JSON (the wire contract). The PWA git screen is the Plan 3 macOS screen with the Swift-literal doubled backslashes converted to single (it's a real `.html` file). Both servers then serve an identical PWA reading an identical contract.

**Tech Stack:** Rust (Axum, Tokio `spawn_blocking`, serde_json), `cargo test` for the ported validator; the routes are verified by `cargo build`; the PWA is verified by `cargo build` (the file is `include_str!`-embedded) + a manual smoke test.

**Plan scope note:** This is **Plan 5 of 6**. It mirrors Plan 3 (macOS PWA) on the Windows backend and consumes the Plan 1/4 Rust engine. **Because this is a network boundary, it ports the `GitArg` argv guard from Plan 3 to Rust** (Plan 4's native commands didn't need it). The **AI-draft commit button is Plan 6** (not here). The PWA screen must stay in sync with `RemoteWebApp.swift`.

---

## File Structure

- **Modify** `crates/helm-core/src/git_diff.rs` — add `is_safe_arg` (the Rust `GitArg`) + a test.
- **Modify** `src-tauri/src/remote_server.rs` — register `/api/git/*` routes + add handlers + helpers.
- **Modify** `src-tauri/remote-assets/index.html` — add the git CSS, screens, per-project button, and JS (synced with the macOS PWA).

---

## Task 1: Rust argv validator (TDD)

**Files:**
- Modify: `crates/helm-core/src/git_diff.rs`

- [ ] **Step 1: Write the failing test**

Add to the existing `#[cfg(test)] mod tests` in `git_diff.rs`:

```rust
    #[test]
    fn is_safe_arg_rejects_flag_smuggling() {
        assert!(is_safe_arg("main", false));
        assert!(is_safe_arg("feature/x", false));
        assert!(!is_safe_arg("-D", false));
        assert!(!is_safe_arg("", false));
        assert!(is_safe_arg("a/b.txt", true));
        assert!(!is_safe_arg("/etc/passwd", true));
        assert!(!is_safe_arg("a/../b", true));
        assert!(!is_safe_arg("C:\\secret", true));
        assert!(!is_safe_arg("..\\x", true));
    }
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd ~/Workspace/personal/helm-windows && cargo test -p helm-core is_safe_arg_rejects_flag_smuggling`
Expected: FAIL — `is_safe_arg` not defined.

- [ ] **Step 3: Write minimal implementation**

Add to `git_diff.rs` (above the `#[cfg(test)]` module):

```rust
/// Argument validation guarding against argv flag-smuggling into git — the Rust
/// mirror of the Swift `GitArg.isSafe` (Plan 3). Rejects empty values, a leading
/// `-` (would be parsed as a git flag), and — for paths — absolute paths (unix or
/// Windows) and parent-directory traversal on either separator.
pub fn is_safe_arg(value: &str, is_path: bool) -> bool {
    if value.is_empty() || value.starts_with('-') {
        return false;
    }
    if is_path {
        if value.starts_with('/') || value.starts_with('\\') || value.contains(':') {
            return false;
        }
        if value.split(|c| c == '/' || c == '\\').any(|seg| seg == "..") {
            return false;
        }
    }
    true
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `cd ~/Workspace/personal/helm-windows && cargo test -p helm-core is_safe_arg_rejects_flag_smuggling`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
cd ~/Workspace/personal/helm-windows
git add crates/helm-core/src/git_diff.rs
git commit -m "feat(git): port GitArg argv validation to Rust (is_safe_arg)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 2: Axum /api/git/* routes

**Files:**
- Modify: `src-tauri/src/remote_server.rs`

- [ ] **Step 1: Ensure the ClaudeRuntime import is present**

Confirm `remote_server.rs` can name `ClaudeRuntime`. If it is not already imported, add near the top imports:

```rust
use helm_core::model::ClaudeRuntime;
```

- [ ] **Step 2: Register the routes**

In the `Router::new()…` chain (right before `.with_state(ctx);`), add:

```rust
        .route("/api/git/status", get(api_git_status))
        .route("/api/git/branches", get(api_git_branches))
        .route("/api/git/log", get(api_git_log))
        .route("/api/git/stashes", get(api_git_stashes))
        .route("/api/git/diff", get(api_git_diff))
        .route("/api/git/stage", post(api_git_stage))
        .route("/api/git/unstage", post(api_git_unstage))
        .route("/api/git/stage-all", post(api_git_stage_all))
        .route("/api/git/unstage-all", post(api_git_unstage_all))
        .route("/api/git/commit", post(api_git_commit))
        .route("/api/git/fetch", post(api_git_fetch))
        .route("/api/git/pull", post(api_git_pull))
        .route("/api/git/push", post(api_git_push))
        .route("/api/git/branch/create", post(api_git_branch_create))
        .route("/api/git/branch/switch", post(api_git_branch_switch))
        .route("/api/git/branch/delete", post(api_git_branch_delete))
        .route("/api/git/stash/save", post(api_git_stash_save))
        .route("/api/git/stash/pop", post(api_git_stash_pop))
        .route("/api/git/stash/drop", post(api_git_stash_drop))
        .route("/api/git/discard", post(api_git_discard))
        .route("/api/git/discard-all", post(api_git_discard_all))
        .route("/api/git/init", post(api_git_init))
```

- [ ] **Step 3: Add helpers**

Add near the other helpers (`json`, `body_obj`, `unauth`):

```rust
/// Resolve a project's (path, runtime) from its id string, then drop the store lock
/// (so git ops never run while holding it). Returns None for unknown/invalid ids.
fn resolve_git_path(ctx: &Ctx, id: &str) -> Option<(String, ClaudeRuntime)> {
    let uid = Uuid::parse_str(id).ok()?;
    let store = ctx.store.lock();
    store.project(uid).map(|p| (p.path.clone(), p.runtime.clone()))
}

fn git_no_project() -> Response { json(serde_json::json!({ "ok": false, "stderr": "unknown project" })) }

fn git_bad_arg() -> Response {
    (StatusCode::BAD_REQUEST,
     [("content-type", "application/json")],
     serde_json::json!({ "ok": false, "stderr": "invalid argument" }).to_string()
    ).into_response()
}

/// Read the `projectId` from a parsed body and resolve its (path, runtime).
fn git_body_path(ctx: &Ctx, v: &serde_json::Value) -> Option<(String, ClaudeRuntime)> {
    v.get("projectId").and_then(serde_json::Value::as_str).and_then(|id| resolve_git_path(ctx, id))
}

fn git_str<'a>(v: &'a serde_json::Value, key: &str) -> &'a str {
    v.get(key).and_then(serde_json::Value::as_str).unwrap_or("")
}
```

- [ ] **Step 4: Add the read handlers**

```rust
async fn api_git_status(AxState(ctx): AxState<Ctx>, headers: HeaderMap, Query(q): Query<HashMap<String, String>>) -> Response {
    if !header_ok(&ctx, &headers) { return unauth(); }
    let Some((path, rt)) = q.get("projectId").and_then(|id| resolve_git_path(&ctx, id)) else { return json(serde_json::json!({})); };
    let r = tokio::task::spawn_blocking(move || crate::git_service::status(&path, &rt)).await.unwrap_or_default();
    json(serde_json::to_value(r).unwrap_or(serde_json::Value::Null))
}

async fn api_git_branches(AxState(ctx): AxState<Ctx>, headers: HeaderMap, Query(q): Query<HashMap<String, String>>) -> Response {
    if !header_ok(&ctx, &headers) { return unauth(); }
    let Some((path, rt)) = q.get("projectId").and_then(|id| resolve_git_path(&ctx, id)) else { return json(serde_json::json!([])); };
    let r = tokio::task::spawn_blocking(move || crate::git_service::branches(&path, &rt)).await.unwrap_or_default();
    json(serde_json::to_value(r).unwrap_or(serde_json::Value::Null))
}

async fn api_git_log(AxState(ctx): AxState<Ctx>, headers: HeaderMap, Query(q): Query<HashMap<String, String>>) -> Response {
    if !header_ok(&ctx, &headers) { return unauth(); }
    let Some((path, rt)) = q.get("projectId").and_then(|id| resolve_git_path(&ctx, id)) else { return json(serde_json::json!([])); };
    let r = tokio::task::spawn_blocking(move || crate::git_service::log(&path, 50, &rt)).await.unwrap_or_default();
    json(serde_json::to_value(r).unwrap_or(serde_json::Value::Null))
}

async fn api_git_stashes(AxState(ctx): AxState<Ctx>, headers: HeaderMap, Query(q): Query<HashMap<String, String>>) -> Response {
    if !header_ok(&ctx, &headers) { return unauth(); }
    let Some((path, rt)) = q.get("projectId").and_then(|id| resolve_git_path(&ctx, id)) else { return json(serde_json::json!([])); };
    let r = tokio::task::spawn_blocking(move || crate::git_service::stashes(&path, &rt)).await.unwrap_or_default();
    json(serde_json::to_value(r).unwrap_or(serde_json::Value::Null))
}

async fn api_git_diff(AxState(ctx): AxState<Ctx>, headers: HeaderMap, Query(q): Query<HashMap<String, String>>) -> Response {
    if !header_ok(&ctx, &headers) { return unauth(); }
    let Some((path, rt)) = q.get("projectId").and_then(|id| resolve_git_path(&ctx, id)) else { return json(serde_json::json!({ "diff": "" })); };
    let file = q.get("file").cloned();
    let sha = q.get("sha").cloned();
    let staged = q.get("staged").map(|s| s == "1").unwrap_or(false);
    if let Some(f) = &file { if !f.is_empty() && !helm_core::git_diff::is_safe_arg(f, true) { return git_bad_arg(); } }
    if let Some(s) = &sha { if !s.is_empty() && !helm_core::git_diff::is_safe_arg(s, false) { return git_bad_arg(); } }
    let diff = tokio::task::spawn_blocking(move || {
        match sha.filter(|s| !s.is_empty()) {
            Some(s) => crate::git_service::commit_diff(&path, &s, &rt),
            None => crate::git_service::diff(&path, &rt, file.as_deref(), staged),
        }
    }).await.unwrap_or_default();
    json(serde_json::json!({ "diff": diff }))
}
```

- [ ] **Step 5: Add the mutation handlers**

```rust
async fn api_git_stage(AxState(ctx): AxState<Ctx>, headers: HeaderMap, body: Bytes) -> Response {
    if !header_ok(&ctx, &headers) { return unauth(); }
    let v = body_obj(&body);
    let file = git_str(&v, "file").to_string();
    if !helm_core::git_diff::is_safe_arg(&file, true) { return git_bad_arg(); }
    let Some((path, rt)) = git_body_path(&ctx, &v) else { return git_no_project(); };
    let r = tokio::task::spawn_blocking(move || crate::git_service::stage(&path, &file, &rt)).await.unwrap_or_default();
    json(serde_json::to_value(r).unwrap_or(serde_json::Value::Null))
}

async fn api_git_unstage(AxState(ctx): AxState<Ctx>, headers: HeaderMap, body: Bytes) -> Response {
    if !header_ok(&ctx, &headers) { return unauth(); }
    let v = body_obj(&body);
    let file = git_str(&v, "file").to_string();
    if !helm_core::git_diff::is_safe_arg(&file, true) { return git_bad_arg(); }
    let Some((path, rt)) = git_body_path(&ctx, &v) else { return git_no_project(); };
    let r = tokio::task::spawn_blocking(move || crate::git_service::unstage(&path, &file, &rt)).await.unwrap_or_default();
    json(serde_json::to_value(r).unwrap_or(serde_json::Value::Null))
}

async fn api_git_stage_all(AxState(ctx): AxState<Ctx>, headers: HeaderMap, body: Bytes) -> Response {
    if !header_ok(&ctx, &headers) { return unauth(); }
    let Some((path, rt)) = git_body_path(&ctx, &body_obj(&body)) else { return git_no_project(); };
    let r = tokio::task::spawn_blocking(move || crate::git_service::stage_all(&path, &rt)).await.unwrap_or_default();
    json(serde_json::to_value(r).unwrap_or(serde_json::Value::Null))
}

async fn api_git_unstage_all(AxState(ctx): AxState<Ctx>, headers: HeaderMap, body: Bytes) -> Response {
    if !header_ok(&ctx, &headers) { return unauth(); }
    let Some((path, rt)) = git_body_path(&ctx, &body_obj(&body)) else { return git_no_project(); };
    let r = tokio::task::spawn_blocking(move || crate::git_service::unstage_all(&path, &rt)).await.unwrap_or_default();
    json(serde_json::to_value(r).unwrap_or(serde_json::Value::Null))
}

async fn api_git_commit(AxState(ctx): AxState<Ctx>, headers: HeaderMap, body: Bytes) -> Response {
    if !header_ok(&ctx, &headers) { return unauth(); }
    let v = body_obj(&body);
    let message = git_str(&v, "message").to_string();
    let Some((path, rt)) = git_body_path(&ctx, &v) else { return git_no_project(); };
    let r = tokio::task::spawn_blocking(move || crate::git_service::commit(&path, &message, &rt)).await.unwrap_or_default();
    json(serde_json::to_value(r).unwrap_or(serde_json::Value::Null))
}

async fn api_git_fetch(AxState(ctx): AxState<Ctx>, headers: HeaderMap, body: Bytes) -> Response {
    if !header_ok(&ctx, &headers) { return unauth(); }
    let Some((path, rt)) = git_body_path(&ctx, &body_obj(&body)) else { return git_no_project(); };
    let r = tokio::task::spawn_blocking(move || crate::git_service::fetch(&path, &rt)).await.unwrap_or_default();
    json(serde_json::to_value(r).unwrap_or(serde_json::Value::Null))
}

async fn api_git_pull(AxState(ctx): AxState<Ctx>, headers: HeaderMap, body: Bytes) -> Response {
    if !header_ok(&ctx, &headers) { return unauth(); }
    let Some((path, rt)) = git_body_path(&ctx, &body_obj(&body)) else { return git_no_project(); };
    let r = tokio::task::spawn_blocking(move || crate::git_service::pull(&path, &rt)).await.unwrap_or_default();
    json(serde_json::to_value(r).unwrap_or(serde_json::Value::Null))
}

async fn api_git_push(AxState(ctx): AxState<Ctx>, headers: HeaderMap, body: Bytes) -> Response {
    if !header_ok(&ctx, &headers) { return unauth(); }
    let Some((path, rt)) = git_body_path(&ctx, &body_obj(&body)) else { return git_no_project(); };
    let r = tokio::task::spawn_blocking(move || crate::git_service::push(&path, &rt)).await.unwrap_or_default();
    json(serde_json::to_value(r).unwrap_or(serde_json::Value::Null))
}

async fn api_git_branch_create(AxState(ctx): AxState<Ctx>, headers: HeaderMap, body: Bytes) -> Response {
    if !header_ok(&ctx, &headers) { return unauth(); }
    let v = body_obj(&body);
    let name = git_str(&v, "name").to_string();
    if !helm_core::git_diff::is_safe_arg(&name, false) { return git_bad_arg(); }
    let Some((path, rt)) = git_body_path(&ctx, &v) else { return git_no_project(); };
    let r = tokio::task::spawn_blocking(move || crate::git_service::create_branch(&path, &name, &rt)).await.unwrap_or_default();
    json(serde_json::to_value(r).unwrap_or(serde_json::Value::Null))
}

async fn api_git_branch_switch(AxState(ctx): AxState<Ctx>, headers: HeaderMap, body: Bytes) -> Response {
    if !header_ok(&ctx, &headers) { return unauth(); }
    let v = body_obj(&body);
    let name = git_str(&v, "name").to_string();
    if !helm_core::git_diff::is_safe_arg(&name, false) { return git_bad_arg(); }
    let Some((path, rt)) = git_body_path(&ctx, &v) else { return git_no_project(); };
    let r = tokio::task::spawn_blocking(move || crate::git_service::switch_branch(&path, &name, &rt)).await.unwrap_or_default();
    json(serde_json::to_value(r).unwrap_or(serde_json::Value::Null))
}

async fn api_git_branch_delete(AxState(ctx): AxState<Ctx>, headers: HeaderMap, body: Bytes) -> Response {
    if !header_ok(&ctx, &headers) { return unauth(); }
    let v = body_obj(&body);
    let name = git_str(&v, "name").to_string();
    if !helm_core::git_diff::is_safe_arg(&name, false) { return git_bad_arg(); }
    let Some((path, rt)) = git_body_path(&ctx, &v) else { return git_no_project(); };
    let r = tokio::task::spawn_blocking(move || crate::git_service::delete_branch(&path, &name, &rt)).await.unwrap_or_default();
    json(serde_json::to_value(r).unwrap_or(serde_json::Value::Null))
}

async fn api_git_stash_save(AxState(ctx): AxState<Ctx>, headers: HeaderMap, body: Bytes) -> Response {
    if !header_ok(&ctx, &headers) { return unauth(); }
    let v = body_obj(&body);
    let message = v.get("message").and_then(serde_json::Value::as_str).map(str::to_string);
    let Some((path, rt)) = git_body_path(&ctx, &v) else { return git_no_project(); };
    let r = tokio::task::spawn_blocking(move || crate::git_service::stash_save(&path, message.as_deref(), &rt)).await.unwrap_or_default();
    json(serde_json::to_value(r).unwrap_or(serde_json::Value::Null))
}

async fn api_git_stash_pop(AxState(ctx): AxState<Ctx>, headers: HeaderMap, body: Bytes) -> Response {
    if !header_ok(&ctx, &headers) { return unauth(); }
    let v = body_obj(&body);
    let index = v.get("index").and_then(serde_json::Value::as_i64).unwrap_or(0) as i32;
    let Some((path, rt)) = git_body_path(&ctx, &v) else { return git_no_project(); };
    let r = tokio::task::spawn_blocking(move || crate::git_service::stash_pop(&path, index, &rt)).await.unwrap_or_default();
    json(serde_json::to_value(r).unwrap_or(serde_json::Value::Null))
}

async fn api_git_stash_drop(AxState(ctx): AxState<Ctx>, headers: HeaderMap, body: Bytes) -> Response {
    if !header_ok(&ctx, &headers) { return unauth(); }
    let v = body_obj(&body);
    let index = v.get("index").and_then(serde_json::Value::as_i64).unwrap_or(0) as i32;
    let Some((path, rt)) = git_body_path(&ctx, &v) else { return git_no_project(); };
    let r = tokio::task::spawn_blocking(move || crate::git_service::stash_drop(&path, index, &rt)).await.unwrap_or_default();
    json(serde_json::to_value(r).unwrap_or(serde_json::Value::Null))
}

async fn api_git_discard(AxState(ctx): AxState<Ctx>, headers: HeaderMap, body: Bytes) -> Response {
    if !header_ok(&ctx, &headers) { return unauth(); }
    let v = body_obj(&body);
    let file = git_str(&v, "file").to_string();
    if !helm_core::git_diff::is_safe_arg(&file, true) { return git_bad_arg(); }
    let untracked = v.get("untracked").and_then(serde_json::Value::as_bool).unwrap_or(false);
    let Some((path, rt)) = git_body_path(&ctx, &v) else { return git_no_project(); };
    let r = tokio::task::spawn_blocking(move || crate::git_service::discard(&path, &file, untracked, &rt)).await.unwrap_or_default();
    json(serde_json::to_value(r).unwrap_or(serde_json::Value::Null))
}

async fn api_git_discard_all(AxState(ctx): AxState<Ctx>, headers: HeaderMap, body: Bytes) -> Response {
    if !header_ok(&ctx, &headers) { return unauth(); }
    let Some((path, rt)) = git_body_path(&ctx, &body_obj(&body)) else { return git_no_project(); };
    let r = tokio::task::spawn_blocking(move || crate::git_service::discard_all(&path, &rt)).await.unwrap_or_default();
    json(serde_json::to_value(r).unwrap_or(serde_json::Value::Null))
}

async fn api_git_init(AxState(ctx): AxState<Ctx>, headers: HeaderMap, body: Bytes) -> Response {
    if !header_ok(&ctx, &headers) { return unauth(); }
    let Some((path, rt)) = git_body_path(&ctx, &body_obj(&body)) else { return git_no_project(); };
    let r = tokio::task::spawn_blocking(move || crate::git_service::init_repo(&path, &rt)).await.unwrap_or_default();
    json(serde_json::to_value(r).unwrap_or(serde_json::Value::Null))
}
```

- [ ] **Step 6: Build to verify it compiles**

Run: `cd ~/Workspace/personal/helm-windows && cargo build`
Expected: Build succeeds. (If `header_ok`/`json`/`body_obj`/`Bytes`/`Query`/`HashMap`/`Uuid`/`StatusCode` names differ, match the existing handlers already in the file. The `store.project(uid)` lookup and `(p.path, p.runtime)` field names are confirmed from the existing code.)

- [ ] **Step 7: Commit**

```bash
cd ~/Workspace/personal/helm-windows
git add src-tauri/src/remote_server.rs
git commit -m "feat(git): add token-gated /api/git/* routes to the Windows remote server

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 3: PWA git screen in remote-assets/index.html

This ports the Plan 3 macOS git screen into the Windows-served PWA. **`index.html` is a real `.html` file, so JS escapes use a SINGLE backslash** (`'\n'`, `'…'`), unlike the Swift literal. The result must be functionally identical to `RemoteWebApp.swift`'s git screen.

**Files:**
- Modify: `src-tauri/remote-assets/index.html`

- [ ] **Step 1: Add the git CSS**

In the `<style>` block (near the other rules, e.g. after the `.card` rule), add:

```css
      #git-screen{position:fixed;inset:0;background:var(--bg);display:none;flex-direction:column;z-index:26;overflow:auto;}
      #git-screen header{position:sticky;top:0;}
      .git-sec{margin:14px;} .git-sec h3{font-size:12px;color:var(--text2);margin:0 0 6px;text-transform:uppercase;letter-spacing:.04em;}
      .gfile{display:flex;align-items:center;gap:8px;padding:8px;border-bottom:1px solid var(--stroke);}
      .gfile .gp{flex:1;font-size:13px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;}
      .gcode{font:11px/1 ui-monospace,monospace;font-weight:700;width:22px;}
      .gadd{color:var(--green);} .gdel{color:#f5726e;} .gmod{color:#e0a33e;}
      #git-msg{width:100%;min-height:64px;font:inherit;background:var(--surface);border:1px solid var(--stroke);
               color:var(--text);border-radius:10px;padding:10px;resize:vertical;}
      .gwarn{color:#e0a33e;font-size:12px;margin:6px 0;}
      #git-diff-screen{position:fixed;inset:0;background:var(--bg);display:none;flex-direction:column;z-index:27;}
      #git-diff-body{flex:1;overflow:auto;padding:10px;}
      .dl{font:12px/1.45 ui-monospace,monospace;white-space:pre;padding:0 6px;}
      .dl.da{color:var(--green);background:rgba(76,204,117,.10);}
      .dl.dd{color:#f5726e;background:rgba(245,90,90,.10);}
      .dl.dh{color:var(--accent);}
```

- [ ] **Step 2: Add the git overlay screens HTML**

Immediately after the `#browse-screen` closing `</div>` (before `<script>`), add:

```html
    <div id="git-screen">
      <header><button class="soft" onclick="closeGit()">‹ Back</button>
        <span id="git-title" class="grow"></span>
        <button class="soft" onclick="gitRefreshAll()">↻</button></header>
      <div id="git-body"></div>
    </div>

    <div id="git-diff-screen">
      <header><button class="soft" onclick="closeDiff()">‹ Back</button>
        <span id="git-diff-title" class="grow"></span></header>
      <div id="git-diff-body"></div>
    </div>
```

- [ ] **Step 3: Add the per-project "Source Control" button**

In `render(s)`, in the `sp.projects.forEach(p=>{ … })` block, after the line that appends the `+ Session` (or `Remove`) button, add:

```javascript
          acts.appendChild(mk('Source Control','soft',()=>openGit(p.id,p.name,(running[p.id]||[]).length)));
```

- [ ] **Step 4: Add the git JS**

Immediately after the `function post(path,obj){ … }` line, add this block (single-backslash escapes — valid JS in a real `.html` file):

```javascript
    // ---- Source Control (synced with RemoteWebApp.swift) ----
    let gitPid=null, gitName='', gitLive=0;
    function gb(label,cls,fn){ const b=document.createElement('button'); b.className=cls; b.textContent=label; b.onclick=fn; return b; }
    function openGit(pid,name,live){ gitPid=pid; gitName=name||''; gitLive=live||0; document.getElementById('git-screen').style.display='flex'; gitRefreshAll(); }
    function closeGit(){ document.getElementById('git-screen').style.display='none'; refresh(); }
    async function gitGet(p){ const r=await api(p); return r.json(); }
    async function gitDo(path,obj){
      const r=await post(path, Object.assign({projectId:gitPid}, obj||{}));
      let j={}; try{ j=await r.json(); }catch(_){}
      if(j && j.ok===false){ alert(j.stderr||'Git command failed'); }
      await gitRefreshAll();
      return j;
    }
    function pidq(extra){ return '?projectId='+encodeURIComponent(gitPid)+(extra||''); }

    async function gitRefreshAll(){
      document.getElementById('git-title').textContent=gitName;
      const body=document.getElementById('git-body'); body.innerHTML='Loading…';
      let status,branches,commits,stashes;
      try{
        [status,branches,commits,stashes]=await Promise.all([
          gitGet('/api/git/status'+pidq()),
          gitGet('/api/git/branches'+pidq()),
          gitGet('/api/git/log'+pidq()),
          gitGet('/api/git/stashes'+pidq()),
        ]);
      }catch(e){ body.textContent='Could not load git status.'; return; }
      body.innerHTML='';
      if(!status || !status.is_repository){ body.appendChild(gitInitCard()); return; }
      body.appendChild(gitBranchBar(status, branches||[]));
      body.appendChild(gitChangeSection('Staged', (status.changes||[]).filter(c=>c.staged), true));
      body.appendChild(gitChangeSection('Changes', (status.changes||[]).filter(c=>!c.staged), false));
      body.appendChild(gitCommitBox(status));
      body.appendChild(gitHistory(commits||[], stashes||[]));
    }

    function gitInitCard(){
      const d=document.createElement('div'); d.className='git-sec';
      d.innerHTML='<p class="muted">This project is not a git repository.</p>';
      d.appendChild(gb('Initialize repository','',()=>gitDo('/api/git/init')));
      return d;
    }

    function gitBranchBar(status, branches){
      const d=document.createElement('div'); d.className='git-sec';
      const row=document.createElement('div'); row.className='row';
      const ahead=status.ahead||0, behind=status.behind||0;
      const sel=document.createElement('select'); sel.className='soft';
      (branches||[]).forEach(b=>{ const o=document.createElement('option'); o.value=b.name; o.textContent=b.name; o.selected=!!b.is_current; sel.appendChild(o); });
      sel.onchange=()=>{ if(sel.value && sel.value!==(status.branch||'')) gitDo('/api/git/branch/switch',{name:sel.value}); };
      row.appendChild(sel);
      const ab=document.createElement('span'); ab.className='meta'; ab.textContent=(ahead||behind)?('↑'+ahead+' ↓'+behind):''; row.appendChild(ab);
      const grow=document.createElement('span'); grow.className='grow'; row.appendChild(grow);
      d.appendChild(row);
      const acts=document.createElement('div'); acts.className='row'; acts.style.marginTop='8px'; acts.style.flexWrap='wrap'; acts.style.gap='6px';
      acts.appendChild(gb('Fetch','soft tiny',()=>gitDo('/api/git/fetch')));
      acts.appendChild(gb('Pull','soft tiny',()=>gitDo('/api/git/pull')));
      acts.appendChild(gb('Push','soft tiny',()=>gitDo('/api/git/push')));
      acts.appendChild(gb('Stash','soft tiny',()=>{ if((status.changes||[]).length) gitDo('/api/git/stash/save',{}); }));
      acts.appendChild(gb('New branch','soft tiny',()=>{ const n=prompt('New branch name'); if(n&&n.trim()) gitDo('/api/git/branch/create',{name:n.trim()}); }));
      acts.appendChild(gb('Delete branch','danger tiny',()=>{ const n=prompt('Delete which branch?'); if(n&&n.trim()&&confirm('Delete branch '+n.trim()+'?')) gitDo('/api/git/branch/delete',{name:n.trim()}); }));
      d.appendChild(acts);
      return d;
    }

    function gitGlyph(c){
      const code=(c.status_code||'').trim();
      const cls = (code==='??'||code[0]==='A')?'gadd' : (code[0]==='D')?'gdel' : 'gmod';
      return '<span class="gcode '+cls+'">'+esc(code||'•')+'</span>';
    }

    function gitChangeSection(title, changes, staged){
      const d=document.createElement('div'); d.className='git-sec';
      const h=document.createElement('div'); h.className='row';
      const t=document.createElement('h3'); t.className='grow'; t.textContent=title+' ('+changes.length+')'; h.appendChild(t);
      if(changes.length){
        h.appendChild(gb(staged?'Unstage all':'Stage all','soft tiny',()=>gitDo(staged?'/api/git/unstage-all':'/api/git/stage-all')));
        if(!staged) h.appendChild(gb('Discard all','danger tiny',()=>{ if(confirm('Discard ALL tracked changes? Untracked files are kept. This cannot be undone.')) gitDo('/api/git/discard-all'); }));
      }
      d.appendChild(h);
      changes.forEach(c=>{
        const row=document.createElement('div'); row.className='gfile';
        const g=document.createElement('span'); g.innerHTML=gitGlyph(c); row.appendChild(g.firstChild);
        const p=document.createElement('span'); p.className='gp'; p.textContent=c.path;
        p.onclick=()=>showFileDiff(c.path, staged); row.appendChild(p);
        if(staged){
          row.appendChild(gb('−','soft tiny',()=>gitDo('/api/git/unstage',{file:c.path})));
        }else{
          row.appendChild(gb('+','soft tiny',()=>gitDo('/api/git/stage',{file:c.path})));
          row.appendChild(gb('↺','danger tiny',()=>{ if(confirm('Discard changes to '+c.path+'? This cannot be undone.')) gitDo('/api/git/discard',{file:c.path, untracked:(c.status_code||'').trim()==='??'}); }));
        }
        d.appendChild(row);
      });
      return d;
    }

    function gitCommitBox(status){
      const d=document.createElement('div'); d.className='git-sec';
      if(gitLive>0){ const w=document.createElement('div'); w.className='gwarn';
        w.textContent='⚠ A session is live in this project — changes may be mid-edit.'; d.appendChild(w); }
      const ta=document.createElement('textarea'); ta.id='git-msg'; ta.placeholder='Commit message'; d.appendChild(ta);
      const row=document.createElement('div'); row.className='row'; row.style.marginTop='8px';
      const grow=document.createElement('span'); grow.className='grow'; row.appendChild(grow);
      const staged=(status.changes||[]).some(c=>c.staged);
      const btn=gb('Commit','',async()=>{ const m=ta.value.trim(); if(!m) return; await gitDo('/api/git/commit',{message:m}); });
      if(!staged){ btn.disabled=true; btn.style.opacity='.5'; }
      row.appendChild(btn); d.appendChild(row);
      return d;
    }

    function gitHistory(commits, stashes){
      const d=document.createElement('div'); d.className='git-sec';
      const h=document.createElement('h3'); h.textContent='Recent commits'; d.appendChild(h);
      commits.slice(0,50).forEach(c=>{
        const row=document.createElement('div'); row.className='gfile';
        const meta=document.createElement('div'); meta.className='gp';
        meta.innerHTML='<div>'+esc(c.subject||'')+'</div><div class="meta">'+esc((c.short_sha||'')+' · '+(c.author||'')+' · '+(c.date||''))+'</div>';
        meta.onclick=()=>showCommitDiff(c.sha, c.subject); row.appendChild(meta);
        d.appendChild(row);
      });
      if(!commits.length){ const e=document.createElement('p'); e.className='muted'; e.textContent='No commits.'; d.appendChild(e); }
      const sh=document.createElement('h3'); sh.textContent='Stashes'; sh.style.marginTop='12px'; d.appendChild(sh);
      stashes.forEach(s=>{
        const row=document.createElement('div'); row.className='gfile';
        const p=document.createElement('span'); p.className='gp'; p.textContent=s.message; row.appendChild(p);
        row.appendChild(gb('Pop','soft tiny',()=>gitDo('/api/git/stash/pop',{index:s.index})));
        row.appendChild(gb('Drop','danger tiny',()=>{ if(confirm('Drop this stash?')) gitDo('/api/git/stash/drop',{index:s.index}); }));
        d.appendChild(row);
      });
      if(!stashes.length){ const e=document.createElement('p'); e.className='muted'; e.textContent='No stashes.'; d.appendChild(e); }
      return d;
    }

    async function showFileDiff(file, staged){ openDiff(file, '/api/git/diff'+pidq('&file='+encodeURIComponent(file)+(staged?'&staged=1':''))); }
    async function showCommitDiff(sha, subject){ openDiff(subject||sha, '/api/git/diff'+pidq('&sha='+encodeURIComponent(sha))); }
    async function openDiff(title, url){
      document.getElementById('git-diff-title').textContent=title||'Diff';
      const body=document.getElementById('git-diff-body'); body.innerHTML='Loading…';
      document.getElementById('git-diff-screen').style.display='flex';
      let j={}; try{ j=await (await api(url)).json(); }catch(_){}
      const text=(j&&j.diff)||'';
      body.innerHTML = text ? text.split('\n').map(l=>{
        const c = (l[0]==='+'&&l.slice(0,3)!=='+++')?'da' : (l[0]==='-'&&l.slice(0,3)!=='---')?'dd' : (l.slice(0,2)==='@@')?'dh' : '';
        return '<div class="dl '+c+'">'+esc(l||' ')+'</div>';
      }).join('') : '<p class="muted">No changes to show.</p>';
    }
    function closeDiff(){ document.getElementById('git-diff-screen').style.display='none'; }
```

- [ ] **Step 5: Build (the file is embedded via include_str!)**

Run: `cd ~/Workspace/personal/helm-windows && cargo build`
Expected: Build succeeds (the updated `index.html` is embedded).

- [ ] **Step 6: Sync check vs the macOS PWA**

The git JS here must be functionally identical to `RemoteWebApp.swift`'s git screen (Plan 3), differing only in single-vs-doubled backslashes. Eyeball that every function name, route path, and request/response key matches. (A `node --check` on the extracted `<script>` is a good sanity check if available.)

- [ ] **Step 7: Manual smoke test** (run the app — `npm run tauri dev` — enable Remote, open the PWA at the URL/QR)

Verify by hand:
- A project card shows **Source Control**; tapping it opens the git screen (branch bar, changes, commit box, history, stashes).
- Stage/unstage/discard; tap a file → diff overlay; tap a commit → commit diff.
- Commit (enabled only with something staged); fetch/pull/push surface errors via `alert`.
- Branch switch/new/delete; stash save/pop/drop; `git init` on a non-repo.
- A WSL-resident project works (routes through WSL).
- Sending an invalid arg (e.g. a branch named `-x`) is rejected with a 400 — confirm the validation fires.

- [ ] **Step 8: Commit**

```bash
cd ~/Workspace/personal/helm-windows
git add src-tauri/remote-assets/index.html
git commit -m "feat(git): add Source Control screen to the Windows PWA (synced with macOS)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Self-Review

**Spec coverage (Windows-PWA slice):** all `/api/git/*` routes exist, token-gated, on the Windows server (Task 2); the served PWA gets the full source-control screen (Task 3) identical to the macOS PWA. Full parity per the approved "all token-gated" scope.

**Security (this IS a network boundary, unlike Plan 4):** the `is_safe_arg` argv guard is ported to Rust (Task 1, tested) and enforced on `file`/`name`/`sha` in the routes before any git invocation (Task 2). `message`/`index` are not validated (`-m` consumes the message; `index` is parsed as `i64`). The validator additionally rejects Windows absolute paths (`C:\`, `\`) and `..` on both separators. Engine ops already use `--`/`-m` separators; the diff `--no-index` fallback is guarded by the `is_safe_arg(file, true)` path check.

**Concurrency:** the store lock is dropped before any git op (`resolve_git_path` clones `(path, runtime)` and returns); blocking git calls run on `tokio::task::spawn_blocking`, so slow ops (push/pull) don't stall the Axum runtime.

**Wire contract:** responses are snake_case (serde default) — byte-identical to the macOS routes — so the shared PWA JS reads the same keys (`status_code`, `is_current`, `short_sha`).

**Placeholder scan:** none — complete code/commands. The two "match existing names" notes (Task 2 Step 1/Step 6) point at confirmed existing code.

**Type consistency:** `is_safe_arg` (Task 1) is called by the Task 2 routes; the routes call the confirmed `git_service::*` signatures; the PWA JS (Task 3) reads the snake_case keys the routes emit and posts `{projectId, …}` bodies the routes parse.

**Sync requirement:** Task 3's git JS is the Plan 3 macOS screen with backslashes converted. If the macOS PWA changes later, both copies must change together (the pre-existing dual-PWA smell, out of scope to unify).

**Deliberate scope limits:** No AI-draft button (Plan 6). Branch ops via `<select>`/`prompt` (mobile-simple), mirroring Plan 3.
