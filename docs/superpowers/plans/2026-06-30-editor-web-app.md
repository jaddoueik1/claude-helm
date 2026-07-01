# Editor Web App (Monaco) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the placeholder `/editor` page with the real Monaco-based editor (file tree, tabs, save, find/replace), with Monaco served from a local, cache-on-demand `/vs/` proxy on each server (no live CDN dependency).

**Architecture:** Each server gains a `/vs/<path>` route that fetches a Monaco file from jsdelivr **once**, caches it to disk (the vendor dir the app already uses for xterm), and serves the cached bytes thereafter — closing the live-CDN supply-chain risk and working offline after first load. The editor web app is a single self-contained page that loads Monaco from the local `/vs/` and talks only to the Plan 2 `/api/file/*` routes. The app is authored ONCE (backslash-free) and placed verbatim in both servers.

**Tech Stack:** Rust (axum `/vs/*path`, `ureq` blocking GET, `dirs` cache dir), Swift (swifter `middleware` catch-all, `RemoteAssets` curl-cache), HTML/CSS/vanilla JS + Monaco `monaco-editor@0.52.0`. Verified by `cargo build` / `swift build` + a browser smoke test.

**Plan scope note:** This is **Plan 3 of 5** for the in-app editor. Monaco is **cache-on-demand** (decided — matches xterm; not live-CDN, not bundled). The `/vs/` route serves static library code and is **unauthed**, exactly like the existing `/xterm.js`. The native hosts + the per-project Editor button are Plans 4–5. mtime-conflict detection is client-side and gated on a live session.

---

## Contracts used (Plans 1–2)

- `GET /api/file/tree?projectId&path` → `[{ name, path, is_dir }]`; `GET /api/file/read?projectId&path` → `{ ok, content, mtime, binary, too_large, stderr }`; `POST /api/file/{write,create,rename,delete}` `{projectId,…}` → `{ ok, mtime, stderr }`; `GET /api/state` → `{ sessions:[{id,projectId,running}] }`. Auth via `x-helm-token` header (token from URL `#hash`).
- New this plan: `GET /vs/<path>` → the Monaco file at `https://cdn.jsdelivr.net/npm/monaco-editor@0.52.0/min/vs/<path>`, cached locally (unauthed).

## File Structure

- **Modify** `src-tauri/src/remote_server.rs` — `/vs/*path` cache route + `vs_asset`/`monaco_fetch`/`monaco_rel_ok`/`monaco_ct`.
- **Modify** `Sources/Helm/RemoteAssets.swift` — `monacoAsset(_:)` (Data cache).
- **Modify** `Sources/Helm/RemoteServer.swift` — `/vs/` middleware + `monacoRelOk`/`monacoCT`.
- **Replace** `src-tauri/remote-assets/editor.html` — the Monaco app (local `/vs/`).
- **Replace** `Sources/Helm/EditorWebApp.swift` — byte-identical app in a Swift string.

---

## Task 1: Windows Monaco cache route (`/vs/*path`)

**Files:**
- Modify: `src-tauri/src/remote_server.rs`

- [ ] **Step 1: Add the cache handler + helpers**

In `remote_server.rs`, add (near the other handlers). `ureq` and `dirs` are already dependencies; add `use std::io::Read;` at the top if not present.

```rust
/// Validate a Monaco-relative path before it is joined onto the cache dir AND the CDN URL.
fn monaco_rel_ok(rel: &str) -> bool {
    !rel.is_empty()
        && !rel.starts_with('/')
        && !rel.contains('\\')
        && !rel.contains(':')
        && rel.split('/').all(|s| {
            !s.is_empty() && s != ".." && s != "."
                && s.chars().all(|c| c.is_ascii_alphanumeric() || c == '.' || c == '_' || c == '-')
        })
}

fn monaco_ct(rel: &str) -> &'static str {
    if rel.ends_with(".js") { "application/javascript" }
    else if rel.ends_with(".css") { "text/css" }
    else if rel.ends_with(".ttf") { "font/ttf" }
    else if rel.ends_with(".json") { "application/json" }
    else if rel.ends_with(".svg") { "image/svg+xml" }
    else { "application/octet-stream" }
}

/// Return the cached Monaco file bytes, downloading once from jsdelivr and caching to disk.
fn monaco_fetch(rel: &str) -> Option<Vec<u8>> {
    use std::io::Read;
    let base = dirs::config_dir().unwrap_or_else(|| std::path::PathBuf::from("."))
        .join("Helm").join("vendor").join("monaco");
    let path = base.join(rel);
    if let Ok(b) = std::fs::read(&path) { if !b.is_empty() { return Some(b); } }
    let url = format!("https://cdn.jsdelivr.net/npm/monaco-editor@0.52.0/min/vs/{}", rel);
    let resp = ureq::get(&url).call().ok()?;
    let mut bytes = Vec::new();
    resp.into_reader().read_to_end(&mut bytes).ok()?;
    if bytes.is_empty() { return None; }
    if let Some(parent) = path.parent() { let _ = std::fs::create_dir_all(parent); }
    let _ = std::fs::write(&path, &bytes);
    Some(bytes)
}

async fn vs_asset(Path(path): Path<String>) -> Response {
    let rel = path.trim_start_matches('/').to_string();
    if !monaco_rel_ok(&rel) { return (StatusCode::NOT_FOUND, "not found").into_response(); }
    let ct = monaco_ct(&rel);
    let fetched = tokio::task::spawn_blocking(move || monaco_fetch(&rel)).await.ok().flatten();
    match fetched {
        Some(bytes) => ([("content-type", ct), ("cache-control", "public, max-age=31536000")], bytes).into_response(),
        None => (StatusCode::BAD_GATEWAY, "monaco fetch failed").into_response(),
    }
}
```

- [ ] **Step 2: Register the route**

In the `Router::new()…` chain (next to the file routes), add:

```rust
        .route("/vs/*path", get(vs_asset))
```

(`Path` is the axum extractor already imported for `ws_term`; `StatusCode`, `get` are already imported. axum 0.7's `/vs/*path` captures multi-segment tails like `editor/editor.main.js` into the `path` string.)

- [ ] **Step 3: Build**

Run: `cd ~/Workspace/personal/helm-windows && cargo build`
Expected: Build succeeds.

- [ ] **Step 4: Commit**

```bash
cd ~/Workspace/personal/helm-windows
git add src-tauri/src/remote_server.rs
git commit -m "feat(editor): cache-on-demand Monaco /vs/ proxy on the Windows server

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 2: macOS Monaco cache route (`/vs/` middleware)

**Files:**
- Modify: `Sources/Helm/RemoteAssets.swift`
- Modify: `Sources/Helm/RemoteServer.swift`

- [ ] **Step 1: Add the Data-based Monaco cache to `RemoteAssets`**

In `Sources/Helm/RemoteAssets.swift`, add to the `RemoteAssets` enum (it can see the private `vendorDir`):

```swift
    /// Return the cached Monaco file bytes, downloading once from jsdelivr and caching to disk.
    /// (Data-based, unlike the String `load` — Monaco includes binary assets such as fonts.)
    static func monacoAsset(_ rel: String) -> Data? {
        let path = vendorDir.appendingPathComponent("monaco", isDirectory: true).appendingPathComponent(rel)
        if let d = try? Data(contentsOf: path), !d.isEmpty { return d }
        try? FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        let url = "https://cdn.jsdelivr.net/npm/monaco-editor@0.52.0/min/vs/" + rel
        let curl = ["/usr/bin/curl", "/opt/homebrew/bin/curl"]
            .first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/curl"
        _ = ProcessRunner.run(executable: curl, arguments: ["-fsSL", url, "-o", path.path])
        guard let d = try? Data(contentsOf: path), !d.isEmpty else { return nil }
        return d
    }
```

- [ ] **Step 2: Add the `/vs/` middleware + helpers to `RemoteServer`**

In `Sources/Helm/RemoteServer.swift`, add the two `nonisolated static` helpers (next to `sanitize`):

```swift
    nonisolated static func monacoRelOk(_ rel: String) -> Bool {
        if rel.isEmpty || rel.hasPrefix("/") || rel.contains("\\") || rel.contains(":") { return false }
        for seg in rel.split(separator: "/", omittingEmptySubsequences: false) {
            if seg.isEmpty || seg == ".." || seg == "." { return false }
            if !seg.allSatisfy({ ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "." || $0 == "_" || $0 == "-" }) { return false }
        }
        return true
    }

    nonisolated static func monacoCT(_ rel: String) -> String {
        if rel.hasSuffix(".js") { return "application/javascript" }
        if rel.hasSuffix(".css") { return "text/css" }
        if rel.hasSuffix(".ttf") { return "font/ttf" }
        if rel.hasSuffix(".json") { return "application/json" }
        if rel.hasSuffix(".svg") { return "image/svg+xml" }
        return "application/octet-stream"
    }
```

Then register the catch-all middleware at the START of the `routes()` function (swifter checks `middleware` before routes), before the `server[...] = …` registrations:

```swift
        server.middleware.append { request in
            guard request.path.hasPrefix("/vs/") else { return nil }
            var rel = String(request.path.dropFirst(4))
            if let q = rel.firstIndex(of: "?") { rel = String(rel[..<q]) }
            guard RemoteServer.monacoRelOk(rel), let data = RemoteAssets.monacoAsset(rel) else {
                return RemoteServer.http(Data("not found".utf8), "text/plain", status: 404, reason: "Not Found")
            }
            return RemoteServer.http(data, RemoteServer.monacoCT(rel))
        }
```

- [ ] **Step 3: Build**

Run: `cd ~/Workspace/personal/Helm && swift build`
Expected: Build succeeds.

- [ ] **Step 4: Commit**

```bash
cd ~/Workspace/personal/Helm
git add Sources/Helm/RemoteAssets.swift Sources/Helm/RemoteServer.swift
git commit -m "feat(editor): cache-on-demand Monaco /vs/ proxy on the macOS server

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 3: The Monaco editor app (Windows copy)

**Files:**
- Modify (replace contents): `src-tauri/remote-assets/editor.html`

- [ ] **Step 1: Replace `editor.html` with the full app**

Replace the ENTIRE contents of `src-tauri/remote-assets/editor.html` with the following. It loads Monaco from the local `/vs/` (served by Task 1's cache route). Authored backslash-free on purpose — do not introduce any `\`.

```html
<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Helm Editor</title>
<style>
  :root{ --bg:#14121a; --panel:#1b1922; --stroke:#2a2733; --text:#e8e6ef; --muted:#9a96a8; --accent:#a78bfa; }
  *{box-sizing:border-box}
  html,body{margin:0;height:100%}
  body{font:13px system-ui,-apple-system,Segoe UI,sans-serif;background:var(--bg);color:var(--text);display:flex;height:100vh;overflow:hidden}
  #side{width:260px;min-width:160px;background:var(--panel);border-right:1px solid var(--stroke);display:flex;flex-direction:column}
  #side-head{display:flex;align-items:center;gap:4px;padding:8px;border-bottom:1px solid var(--stroke)}
  #proj{flex:1;font-weight:600;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
  #side-head button,.mini{background:transparent;border:0;color:var(--muted);cursor:pointer;font-size:13px;padding:2px 4px;border-radius:4px}
  #side-head button:hover,.mini:hover{background:#ffffff14;color:var(--text)}
  #tree{flex:1;overflow:auto;padding:4px 0}
  .row{display:flex;align-items:center;gap:4px;padding:3px 8px;cursor:pointer;white-space:nowrap}
  .row:hover{background:#ffffff10}
  .row .lbl{flex:1;overflow:hidden;text-overflow:ellipsis}
  .row .mini{visibility:hidden}
  .row:hover .mini{visibility:visible}
  #main{flex:1;display:flex;flex-direction:column;min-width:0}
  #warn{color:#e0a33e;font-size:12px;padding:0 10px;line-height:0;overflow:hidden;transition:line-height .1s}
  #warn.show{line-height:28px;border-bottom:1px solid var(--stroke)}
  #tabs{display:flex;overflow-x:auto;background:var(--panel);border-bottom:1px solid var(--stroke);min-height:34px}
  .tab{display:flex;align-items:center;gap:6px;padding:6px 10px;border-right:1px solid var(--stroke);cursor:pointer;color:var(--muted);white-space:nowrap}
  .tab.active{color:var(--text);background:var(--bg)}
  .tab .x{opacity:.6;font-size:14px}
  .tab .x:hover{opacity:1;color:#f5726e}
  #editor{flex:1;min-height:0}
  @media(max-width:640px){ #side{width:180px} }
</style></head>
<body>
  <div id="side">
    <div id="side-head">
      <span id="proj">Files</span>
      <button id="b-newfile" title="New file">＋</button>
      <button id="b-newdir" title="New folder">＋📁</button>
      <button id="b-refresh" title="Refresh">↻</button>
    </div>
    <div id="tree">Loading…</div>
  </div>
  <div id="main">
    <div id="warn"></div>
    <div id="tabs"></div>
    <div id="editor"></div>
  </div>
<script src="/vs/loader.js"></script>
<script>
  let token=(location.hash.length>1)?decodeURIComponent(location.hash.slice(1)).trim():(localStorage.getItem('helm_token')||'');
  if(token) localStorage.setItem('helm_token',token);
  const pid=new URLSearchParams(location.search).get('projectId')||'';
  let editor=null, tabs=[], active=-1, liveSession=false;

  const LANGS={js:'javascript',jsx:'javascript',mjs:'javascript',cjs:'javascript',ts:'typescript',tsx:'typescript',
    json:'json',html:'html',htm:'html',css:'css',scss:'scss',less:'less',md:'markdown',markdown:'markdown',
    py:'python',rs:'rust',go:'go',java:'java',kt:'kotlin',kts:'kotlin',swift:'swift',c:'c',h:'c',m:'objective-c',
    cpp:'cpp',cc:'cpp',cxx:'cpp',hpp:'cpp',cs:'csharp',rb:'ruby',php:'php',sh:'shell',bash:'shell',zsh:'shell',
    yml:'yaml',yaml:'yaml',toml:'ini',ini:'ini',cfg:'ini',xml:'xml',sql:'sql',dockerfile:'dockerfile',
    vue:'html',svelte:'html',lua:'lua',r:'r',dart:'dart',scala:'scala',pl:'perl'};
  function langOf(path){ const i=path.lastIndexOf('.'); const e=(i>=0?path.slice(i+1):path).toLowerCase(); return LANGS[e]||'plaintext'; }
  function baseName(p){ const i=p.lastIndexOf('/'); return i>=0?p.slice(i+1):p; }
  function parentOf(p){ const i=p.lastIndexOf('/'); return i>=0?p.slice(0,i):''; }

  function api(p,opts){ opts=opts||{}; opts.headers=Object.assign({'x-helm-token':token,'ngrok-skip-browser-warning':'true'},opts.headers||{}); return fetch(p,opts); }
  async function treeList(rel){ const r=await api('/api/file/tree?projectId='+encodeURIComponent(pid)+'&path='+encodeURIComponent(rel||'')); let j=[]; try{ j=await r.json(); }catch(_){} return Array.isArray(j)?j:[]; }
  async function readFile(path){ const r=await api('/api/file/read?projectId='+encodeURIComponent(pid)+'&path='+encodeURIComponent(path)); return await r.json(); }
  async function fileOp(url,body,quiet){ const r=await api(url,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(Object.assign({projectId:pid},body))}); let j={}; try{ j=await r.json(); }catch(_){} if(!quiet){ if(j&&j.ok===false) alert(j.stderr||'Operation failed'); await refreshTree(); } return j; }
  function mkMini(txt,fn){ const b=document.createElement('button'); b.className='mini'; b.textContent=txt; b.onclick=function(e){ e.stopPropagation(); fn(); }; return b; }

  async function renderDir(rel, depth, container){
    const entries=await treeList(rel); container.innerHTML='';
    entries.forEach(function(e){
      const row=document.createElement('div'); row.className='row'; row.style.paddingLeft=(8+depth*14)+'px';
      const lbl=document.createElement('span'); lbl.className='lbl'; lbl.textContent=(e.is_dir?'▸ ':'   ')+e.name; row.appendChild(lbl);
      row.appendChild(mkMini('✎',function(){ renameEntry(e); }));
      row.appendChild(mkMini('🗑',function(){ deleteEntry(e); }));
      container.appendChild(row);
      if(e.is_dir){
        const child=document.createElement('div'); container.appendChild(child); let open=false;
        lbl.onclick=async function(){ open=!open; lbl.textContent=(open?'▾ ':'▸ ')+e.name; if(open){ await renderDir(e.path, depth+1, child); } else { child.innerHTML=''; } };
      } else {
        lbl.onclick=function(){ openFile(e.path); };
      }
    });
    if(!entries.length && depth===0) container.textContent='(empty)';
  }
  async function refreshTree(){ await renderDir('', 0, document.getElementById('tree')); }

  function renameEntry(e){ const nn=prompt('Rename to', e.name); if(!nn||!nn.trim()||nn===e.name) return; const par=parentOf(e.path); const to=par?par+'/'+nn.trim():nn.trim(); fileOp('/api/file/rename',{from:e.path,to:to}); }
  function deleteEntry(e){ if(confirm('Delete '+e.name+'? This cannot be undone.')) fileOp('/api/file/delete',{path:e.path}); }

  function renderTabs(){
    const t=document.getElementById('tabs'); t.innerHTML='';
    tabs.forEach(function(tab,i){
      const d=document.createElement('div'); d.className='tab'+(i===active?' active':'');
      const dirty=tab.model.getValue()!==tab.saved;
      d.textContent=(dirty?'● ':'')+baseName(tab.path); d.title=tab.path; d.onclick=function(){ activate(i); };
      const x=document.createElement('span'); x.className='x'; x.textContent='×'; x.onclick=function(ev){ ev.stopPropagation(); closeTab(i); };
      d.appendChild(x); t.appendChild(d);
    });
  }
  function activate(i){ active=i; if(editor) editor.setModel(tabs[i].model); renderTabs(); if(editor) editor.focus(); }
  function closeTab(i){
    const tab=tabs[i]; if(tab.model.getValue()!==tab.saved && !confirm('Discard unsaved changes to '+baseName(tab.path)+'?')) return;
    tab.model.dispose(); tabs.splice(i,1);
    if(active>=tabs.length) active=tabs.length-1; if(active===i && i>0) active=i-1;
    if(tabs.length){ activate(Math.max(0,active)); } else { active=-1; if(editor) editor.setModel(null); renderTabs(); }
  }

  async function openFile(path){
    const ex=tabs.findIndex(function(t){ return t.path===path; }); if(ex>=0){ activate(ex); return; }
    const r=await readFile(path);
    if(r&&r.too_large){ alert('File is too large to edit.'); return; }
    if(r&&r.binary){ alert('Binary file — cannot edit.'); return; }
    if(!r||!r.ok){ alert('Cannot open file: '+((r&&r.stderr)||'error')); return; }
    const model=monaco.editor.createModel(r.content, langOf(path));
    model.onDidChangeContent(function(){ renderTabs(); });
    tabs.push({ path:path, model:model, saved:r.content, mtime:r.mtime });
    activate(tabs.length-1);
  }

  async function saveActive(){
    if(active<0) return; const tab=tabs[active]; const val=tab.model.getValue();
    if(liveSession){
      const cur=await readFile(tab.path);
      if(cur&&cur.ok&&cur.mtime!==tab.mtime&&cur.content!==tab.saved){
        if(!confirm('This file changed on disk since you opened it (a live session may have edited it). Overwrite?')) return;
      }
    }
    const res=await fileOp('/api/file/write',{path:tab.path,content:val}, true);
    if(res&&res.ok){ tab.saved=val; tab.mtime=res.mtime; renderTabs(); }
    else { alert('Save failed: '+((res&&res.stderr)||'error')); }
  }

  async function boot(){
    await refreshTree();
    try{ const s=await (await api('/api/state')).json();
      liveSession=(s.sessions||[]).some(function(x){ return x.running && x.projectId===pid; });
      if(liveSession){ const w=document.getElementById('warn'); w.textContent='⚠ A session is live in this project — saving may collide with its edits.'; w.className='show'; }
    }catch(_){}
  }

  document.getElementById('b-newfile').onclick=function(){ const p=prompt('New file (path relative to project root)'); if(p&&p.trim()){ fileOp('/api/file/create',{path:p.trim(),kind:'file'}).then(function(){ openFile(p.trim()); }); } };
  document.getElementById('b-newdir').onclick=function(){ const p=prompt('New folder (path relative to project root)'); if(p&&p.trim()) fileOp('/api/file/create',{path:p.trim(),kind:'dir'}); };
  document.getElementById('b-refresh').onclick=refreshTree;
  window.addEventListener('keydown', function(e){ if((e.metaKey||e.ctrlKey) && (e.key==='s'||e.key==='S')){ e.preventDefault(); saveActive(); } });

  window.MonacoEnvironment={ getWorkerUrl:function(){ return 'data:text/javascript;charset=utf-8,'+encodeURIComponent("self.MonacoEnvironment={baseUrl:'"+location.origin+"/'};importScripts('"+location.origin+"/vs/base/worker/workerMain.js');"); } };
  require.config({ paths:{ vs:'/vs' } });
  require(['vs/editor/editor.main'], function(){
    editor=monaco.editor.create(document.getElementById('editor'), { theme:'vs-dark', automaticLayout:true, model:null, minimap:{enabled:false} });
    editor.addCommand(monaco.KeyMod.CtrlCmd|monaco.KeyCode.KeyS, saveActive);
    boot();
  });
</script>
</body></html>
```

- [ ] **Step 2: Build + backslash check**

Run: `cd ~/Workspace/personal/helm-windows && cargo build && ! grep -q '\\\\' src-tauri/remote-assets/editor.html && echo "OK: built + backslash-free"`
Expected: prints `OK: built + backslash-free`.

- [ ] **Step 3: Commit**

```bash
cd ~/Workspace/personal/helm-windows
git add src-tauri/remote-assets/editor.html
git commit -m "feat(editor): real Monaco editor web app (tree, tabs, save, find/replace)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 4: Mirror the app into the macOS Swift string

**Files:**
- Modify (replace contents): `Sources/Helm/EditorWebApp.swift`

- [ ] **Step 1: Replace `EditorWebApp.swift` with the same app**

Replace the entire contents of `Sources/Helm/EditorWebApp.swift` with the byte-for-byte content of `src-tauri/remote-assets/editor.html` (Task 3) inside a Swift `"""` string. Copy the file's exact bytes (do not re-type — avoids drift); it is backslash-free and contains no `\(`, so it is valid in a `"""` literal unchanged:

```swift
import Foundation

enum EditorWebApp {
    static let html = """
<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Helm Editor</title>
<!-- ...PASTE THE FULL, VERBATIM editor.html FROM TASK 3 STEP 1 HERE... -->
</body></html>
"""
}
```

> The first line (`<!doctype html>…`) and last line (`</body></html>`) shown are the real first/last lines; everything between is the identical HTML from Task 3.

- [ ] **Step 2: Build**

Run: `cd ~/Workspace/personal/Helm && swift build`
Expected: Build succeeds.

- [ ] **Step 3: Verify the two copies are identical**

Run:
```bash
cd ~/Workspace/personal/Helm && \
awk 'f&&/^"""$/{exit} f{print} /static let html = """$/{f=1}' Sources/Helm/EditorWebApp.swift > /tmp/mac-editor.html && \
diff /tmp/mac-editor.html ~/Workspace/personal/helm-windows/src-tauri/remote-assets/editor.html && echo "IDENTICAL"
```
Expected: prints `IDENTICAL`.

- [ ] **Step 4: Commit**

```bash
cd ~/Workspace/personal/Helm
git add Sources/Helm/EditorWebApp.swift
git commit -m "feat(editor): mirror the Monaco editor web app into the macOS server

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Manual smoke test (the user runs)

Enable Remote on either app, open `http://<server-url>/editor?projectId=<id>#<token>`:
- Monaco loads (first open is slower while `/vs/` files download+cache; later opens are instant and work offline). The `<vendor>/monaco/` cache fills on first use.
- File tree lists the project; folders expand/collapse; clicking a file opens a syntax-highlighted tab.
- Multiple tabs; ● dirty dot on edit; × closes (prompts if unsaved); ⌘/Ctrl-S saves; ⌘/Ctrl-F / ⌘/Ctrl-H find/replace.
- New file/folder, rename, delete (with confirm) all reflect in the tree.
- Binary / >2 MiB → notice; out-of-root path → refused by the engine.
- Live session → amber warning + overwrite-confirm on a changed-on-disk save.
- A WSL-resident project (Windows) works.

---

## Self-Review

**Spec coverage:** Monaco (cache-on-demand `/vs/`) + tree with create/rename/delete + multi-file tabs + dirty indicators + find/replace + save (⌘/Ctrl-S) + language-from-extension + live-session warning + mtime-conflict guard — all in the one shared app. The supply-chain concern is closed: no live-CDN dependency (fetch-once-cache, matching xterm).

**Security:** `/vs/` is unauthed static library code (like `/xterm.js`), but its path is validated (`monaco_rel_ok`/`monacoRelOk`: reject `..`, absolute, `:`, backslash, non-`[A-Za-z0-9._-]`) before being joined onto BOTH the on-disk cache path and the CDN URL — so it can neither traverse the cache dir nor fetch outside the pinned `monaco-editor@0.52.0` package. First fetch is trust-on-first-use, identical to the existing xterm posture. The `/api/file/*` routes remain token-gated + engine-sandboxed (Plan 2).

**Placeholder scan:** the only "paste here" is Task 4 Step 1 — an explicit verbatim-copy with a diff check (Step 3) proving byte-identity; full source is in Task 3.

**Type consistency:** the app reads the Plan 1/2 keys exactly (`e.is_dir`, `r.ok/content/mtime/binary/too_large/stderr`, `res.ok/mtime`, `x.projectId/running`) and posts matching bodies; the `/vs/` route serves what `loader.js` + `require.config({paths:{vs:'/vs'}})` + the worker proxy request.

**Backslash-free guarantee:** Task 3 Step 2 asserts it; the worker proxy uses `location.origin` (no backslashes), `langOf` avoids regex literals — so the macOS `"""` copy (Task 4) is verbatim and the diff in Step 3 enforces sync.

**Deliberate scope limits:** native hosts + Editor button (Plans 4–5); mtime-conflict client-side + live-session-gated (no server change); cache-on-demand needs internet on first load only; verified by build + manual smoke (no JS harness, consistent with the PWA git screen).
