# Editor Phase B — Plan 5: Editor UI Navigation (Quick-Open + Project Search)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add two navigation overlays to the shared editor web app — quick-open (⌘/Ctrl+P: fuzzy-filter a cached project file list, Enter/click to open) and project-wide search (⌘/Ctrl+Shift+F: results grouped by file, click a match to open and reveal the line, with case-insensitive and regex toggles and a truncation note) — wired to the `list-all` and `search` endpoints from Plan 4.

**Architecture:** The editor app is a single HTML/CSS/JS document that exists as two byte-identical copies — `helm-windows/src-tauri/remote-assets/editor.html` (a plain file, `include_str!`'d) and `Helm/Sources/Helm/EditorWebApp.swift` (the same body inside a Swift `"""` string: `enum EditorWebApp { static let html = """ …body… """ }`). Both copies get the **identical** edits; the body must stay authored **without backslashes** (a `\` would be a Swift string escape) and without JS template literals. The two overlays are fixed-position modal `.ov` divs reusing the existing dark theme variables; both share one `closeOverlays()` and one extended global `keydown` listener. Quick-open fetches the file list once and caches it (invalidated whenever the tree refreshes); search debounces and calls the engine (the argv-safe grep boundary) with a sequence guard so a stale response can't overwrite a newer one.

**Tech Stack:** HTML/CSS/vanilla JS + Monaco (`editor.revealLineInCenter`/`setPosition`). Verified by `swift build` (compiles the Swift string — catches any stray `"""`/backslash), `cargo build` (re-embeds `editor.html`), a byte-identity `diff`, and manual smoke.

**Scope note:** Phase B **Plan 5 of 6** (spec `docs/superpowers/specs/2026-06-30-editor-phase-b-navigation-fileops-design.md`, features #1 Quick-open and #2 Project-wide search). UI only — the endpoints already exist (Plan 4). Plan 6 adds the file-op UI (format, image preview, large-file read-only, trash confirm copy). The PWAs load the same `editor.html`, so they get these features for free.

---

## Task 1: Add the quick-open + project-search overlays (both copies, identical)

**Files (edit both, identically):**
- Modify: `helm-windows/src-tauri/remote-assets/editor.html`
- Modify: `Helm/Sources/Helm/EditorWebApp.swift`

Make the four edits below to **`editor.html` first**, then apply the **exact same** text to the body inside `EditorWebApp.swift` (the edits are all mid-document — CSS inside `<style>`, HTML before the loader `<script>`, JS inside the main `<script>` — none touch the Swift wrapper lines). No backslashes, no template literals.

- [ ] **Step 1: Add the overlay CSS**

Find the end of the `<style>` block:

```
  @media(max-width:640px){ #side{width:180px} }
</style></head>
```

Replace it with (insert the new rules before `</style></head>`):

```
  @media(max-width:640px){ #side{width:180px} }
  .ov{position:fixed;inset:0;z-index:50;background:#0007;display:none;justify-content:center;align-items:flex-start}
  .ov.show{display:flex}
  .ov-box{margin-top:60px;width:560px;max-width:92vw;max-height:70vh;background:var(--panel);border:1px solid var(--stroke);border-radius:10px;box-shadow:0 16px 48px #000a;display:flex;flex-direction:column;overflow:hidden}
  .ov-input{background:var(--bg);color:var(--text);border:0;border-bottom:1px solid var(--stroke);padding:10px 12px;font-size:14px;outline:none}
  .ov-list{overflow:auto;padding:4px 0}
  .ov-item{padding:5px 12px;cursor:pointer;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
  .ov-item .dim{color:var(--muted)}
  .ov-item.sel,.ov-item:hover{background:#ffffff14}
  .ov-note{color:var(--muted);font-size:11px;padding:5px 12px;border-top:1px solid var(--stroke)}
  .ov-row{display:flex;align-items:center;gap:10px;padding:6px 12px;border-bottom:1px solid var(--stroke)}
  .ov-row label{display:flex;align-items:center;gap:5px;color:var(--muted);font-size:12px;cursor:pointer}
  .sr-file{padding:5px 12px;color:var(--accent);font-weight:600;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;position:sticky;top:0;background:var(--panel)}
  .sr-match{display:flex;gap:8px;padding:3px 12px 3px 20px;cursor:pointer;white-space:pre;overflow:hidden}
  .sr-match:hover{background:#ffffff14}
  .sr-ln{color:var(--muted);min-width:38px;text-align:right}
</style></head>
```

- [ ] **Step 2: Add the overlay HTML**

Find the loader script tag:

```
<script src="/vs/loader.js"></script>
```

Replace it with (insert the two overlays before it):

```
  <div id="qo" class="ov"><div class="ov-box">
    <input id="qo-in" class="ov-input" placeholder="Go to file…" spellcheck="false" autocomplete="off">
    <div id="qo-list" class="ov-list"></div>
    <div id="qo-note" class="ov-note"></div>
  </div></div>
  <div id="sr" class="ov"><div class="ov-box">
    <input id="sr-in" class="ov-input" placeholder="Search project…" spellcheck="false" autocomplete="off">
    <div class="ov-row">
      <label><input type="checkbox" id="sr-ci"> Case-insensitive</label>
      <label><input type="checkbox" id="sr-rx"> Regex</label>
      <span id="sr-status" style="margin-left:auto;color:var(--muted);font-size:12px"></span>
    </div>
    <div id="sr-list" class="ov-list"></div>
    <div id="sr-note" class="ov-note"></div>
  </div></div>
<script src="/vs/loader.js"></script>
```

- [ ] **Step 3: Invalidate the quick-open cache on tree refresh**

Find:

```
  async function refreshTree(){ await renderDir('', 0, document.getElementById('tree')); }
```

Replace with (so a create/rename/delete refetches the file list next ⌘P):

```
  async function refreshTree(){ fileListCache=null; await renderDir('', 0, document.getElementById('tree')); }
```

- [ ] **Step 4: Add the overlay JS and extend the global keydown listener**

Find the existing single-line keydown listener:

```
  window.addEventListener('keydown', function(e){ if((e.metaKey||e.ctrlKey) && (e.key==='s'||e.key==='S')){ e.preventDefault(); saveActive(); } });
```

Replace it with the overlay functions **plus** the extended listener:

```
  // ---- Overlays: quick-open (Cmd/Ctrl+P) + project search (Cmd/Ctrl+Shift+F) ----
  function closeOverlays(){ document.getElementById('qo').classList.remove('show'); document.getElementById('sr').classList.remove('show'); if(editor) editor.focus(); }
  async function openAt(path, line){
    await openFile(path, {lineNumber:line, column:1});
    if(editor && active>=0 && tabs[active].path===path){
      const pos={lineNumber:line, column:1};
      editor.setPosition(pos); editor.revealLineInCenter(line); editor.focus(); tabs[active].cursor=pos;
    }
  }

  let fileListCache=null, qoItems=[], qoSel=0;
  async function ensureFileList(){
    if(fileListCache) return fileListCache;
    const r=await api('/api/file/list-all?projectId='+encodeURIComponent(pid));
    let j={}; try{ j=await r.json(); }catch(_){}
    fileListCache={ paths: Array.isArray(j.paths)?j.paths:[], truncated: !!j.truncated };
    return fileListCache;
  }
  function fuzzyScore(q, s){
    if(!q) return [true, 0];
    let qi=0, first=-1, last=-1, gaps=0, prev=-1;
    for(let i=0;i<s.length && qi<q.length;i++){
      if(s.charCodeAt(i)===q.charCodeAt(qi)){
        if(first<0) first=i;
        if(prev>=0 && i!==prev+1) gaps++;
        prev=i; last=i; qi++;
      }
    }
    if(qi<q.length) return [false, 0];
    return [true, (last-first) + gaps*2 + first];
  }
  function qoRender(){
    const list=document.getElementById('qo-list'); list.innerHTML='';
    qoItems.forEach(function(it, i){
      const d=document.createElement('div'); d.className='ov-item'+(i===qoSel?' sel':'');
      const b=document.createElement('span'); b.textContent=baseName(it.path); d.appendChild(b);
      const par=parentOf(it.path);
      if(par){ const p=document.createElement('span'); p.className='dim'; p.textContent='  '+par; d.appendChild(p); }
      d.onclick=function(){ qoPick(i); };
      list.appendChild(d);
    });
    const sel=list.children[qoSel]; if(sel) sel.scrollIntoView({block:'nearest'});
  }
  function qoFilter(){
    const q=document.getElementById('qo-in').value.trim().toLowerCase();
    const paths=(fileListCache&&fileListCache.paths)||[];
    const scored=[];
    for(let i=0;i<paths.length;i++){
      const res=fuzzyScore(q, paths[i].toLowerCase());
      if(res[0]) scored.push({path:paths[i], score:res[1]});
      if(!q && scored.length>=200) break;
    }
    scored.sort(function(a,b){ return a.score-b.score || a.path.length-b.path.length; });
    qoItems=scored.slice(0,200); qoSel=0; qoRender();
    document.getElementById('qo-note').textContent=(fileListCache&&fileListCache.truncated)?'Showing first 20000 files (list truncated).':'';
  }
  async function qoPick(i){ const it=qoItems[i]; if(!it) return; closeOverlays(); await openFile(it.path); }
  async function openQuickOpen(){
    closeOverlays();
    document.getElementById('qo').classList.add('show');
    const inp=document.getElementById('qo-in'); inp.value=''; document.getElementById('qo-list').innerHTML=''; document.getElementById('qo-note').textContent='';
    inp.focus();
    await ensureFileList(); qoFilter();
  }
  document.getElementById('qo').onclick=function(e){ if(e.target===this) closeOverlays(); };
  document.getElementById('qo-in').oninput=qoFilter;
  document.getElementById('qo-in').onkeydown=function(e){
    if(e.key==='ArrowDown'){ e.preventDefault(); if(qoSel<qoItems.length-1){ qoSel++; qoRender(); } }
    else if(e.key==='ArrowUp'){ e.preventDefault(); if(qoSel>0){ qoSel--; qoRender(); } }
    else if(e.key==='Enter'){ e.preventDefault(); qoPick(qoSel); }
    else if(e.key==='Escape'){ e.preventDefault(); closeOverlays(); }
  };

  let srTimer=null, srSeq=0;
  function srRender(matches, truncated){
    const list=document.getElementById('sr-list'); list.innerHTML='';
    const note=document.getElementById('sr-note');
    if(!matches.length){ note.textContent='No matches.'; return; }
    let curFile=null;
    matches.forEach(function(m){
      if(m.path!==curFile){ curFile=m.path; const fh=document.createElement('div'); fh.className='sr-file'; fh.textContent=m.path; list.appendChild(fh); }
      const row=document.createElement('div'); row.className='sr-match';
      const ln=document.createElement('span'); ln.className='sr-ln'; ln.textContent=m.line;
      const tx=document.createElement('span'); tx.textContent=(m.text||'').slice(0,400);
      row.appendChild(ln); row.appendChild(tx);
      row.onclick=function(){ closeOverlays(); openAt(m.path, m.line); };
      list.appendChild(row);
    });
    note.textContent=truncated?'Showing first 1000 matches (truncated).':(matches.length+(matches.length===1?' match':' matches'));
  }
  async function runSearch(){
    const q=document.getElementById('sr-in').value;
    const list=document.getElementById('sr-list'), note=document.getElementById('sr-note'), status=document.getElementById('sr-status');
    if(!q){ list.innerHTML=''; note.textContent=''; status.textContent=''; return; }
    const ci=document.getElementById('sr-ci').checked, rx=document.getElementById('sr-rx').checked;
    const seq=++srSeq; status.textContent='Searching…';
    const res=await fileOp('/api/file/search',{query:q, caseInsensitive:ci, regex:rx}, true);
    if(seq!==srSeq) return;
    status.textContent='';
    srRender((res&&Array.isArray(res.matches))?res.matches:[], !!(res&&res.truncated));
  }
  function srSchedule(){ if(srTimer) clearTimeout(srTimer); srTimer=setTimeout(runSearch, 250); }
  function openSearch(){
    closeOverlays();
    document.getElementById('sr').classList.add('show');
    const inp=document.getElementById('sr-in');
    const seed=(editor&&editor.getModel()&&editor.getSelection())?editor.getModel().getValueInRange(editor.getSelection()):'';
    if(seed && seed.length<=100 && seed.indexOf(String.fromCharCode(10))<0) inp.value=seed;
    document.getElementById('sr-list').innerHTML=''; document.getElementById('sr-note').textContent=''; document.getElementById('sr-status').textContent='';
    inp.focus(); inp.select();
    if(inp.value) runSearch();
  }
  document.getElementById('sr').onclick=function(e){ if(e.target===this) closeOverlays(); };
  document.getElementById('sr-in').oninput=srSchedule;
  document.getElementById('sr-in').onkeydown=function(e){ if(e.key==='Enter'){ e.preventDefault(); runSearch(); } else if(e.key==='Escape'){ e.preventDefault(); closeOverlays(); } };
  document.getElementById('sr-ci').onchange=runSearch;
  document.getElementById('sr-rx').onchange=runSearch;

  window.addEventListener('keydown', function(e){
    const mod=e.metaKey||e.ctrlKey;
    if(mod && !e.shiftKey && (e.key==='s'||e.key==='S')){ e.preventDefault(); saveActive(); }
    else if(mod && !e.shiftKey && (e.key==='p'||e.key==='P')){ e.preventDefault(); openQuickOpen(); }
    else if(mod && e.shiftKey && (e.key==='f'||e.key==='F')){ e.preventDefault(); openSearch(); }
    else if(e.key==='Escape'){ closeOverlays(); }
  });
```

- [ ] **Step 5: Apply the identical edits to `EditorWebApp.swift`**

Make the same four edits (Steps 1–4) to the HTML body inside `Helm/Sources/Helm/EditorWebApp.swift`. Do not touch the wrapper lines (`import Foundation`, `enum EditorWebApp {`, `static let html = """`, the closing `"""`, `}`). Confirm no backslash and no `` ` `` template literal was introduced.

- [ ] **Step 6: Verify byte-identity of the two copies**

Run:

```bash
diff <(tail -n +5 ~/Workspace/personal/Helm/Sources/Helm/EditorWebApp.swift | sed '$d' | sed '$d') ~/Workspace/personal/helm-windows/src-tauri/remote-assets/editor.html && echo BODIES-IDENTICAL
```

Expected: prints only `BODIES-IDENTICAL` (no diff lines). If any lines differ, the two edits diverged — reconcile until the diff is clean.

- [ ] **Step 7: Build both**

Run:

```bash
cd ~/Workspace/personal/Helm && swift build
cd ~/Workspace/personal/helm-windows && cargo build 2>&1 | tail -3
```

Expected: both succeed. `swift build` is the real check that the Swift `"""` string is still well-formed (no stray `"""`/backslash); `cargo build` re-embeds `editor.html`.

- [ ] **Step 8: Commit (both repos)**

```bash
cd ~/Workspace/personal/helm-windows && git add src-tauri/remote-assets/editor.html && git commit -m "feat(editor): quick-open (Cmd+P) and project search (Cmd+Shift+F) overlays

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
cd ~/Workspace/personal/Helm && git add Sources/Helm/EditorWebApp.swift && git commit -m "feat(editor): quick-open (Cmd+P) and project search (Cmd+Shift+F) overlays

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Manual smoke test (needs the running apps)

Open a project's Editor tab, then:
- **⌘P** → the quick-open overlay appears; typing fuzzy-filters project files (basename shown bold, parent dimmed); ↑/↓ move the selection, Enter or click opens the file; Esc or backdrop click closes. In a huge/untracked repo the "Showing first 20000 files" note appears. After creating/deleting a file, ⌘P reflects it (cache invalidated on tree refresh).
- **⌘⇧F** → the search overlay appears (seeded with the current selection if short and single-line); typing debounces a search; results are grouped under sticky file headers with line numbers; clicking a match opens the file and centers that line; the Case-insensitive and Regex toggles re-run; the "Showing first 1000 matches" note appears when truncated; "No matches." on empty results. Rapid typing never shows a stale result set (sequence guard).
- Both overlays close on Esc; the editor regains focus. The shortcuts work whether or not the editor pane is focused, and ⌘P does not trigger the webview's print dialog.

## Self-Review

**Spec coverage:** Feature #1 Quick-open — ⌘P fuzzy overlay over the once-fetched/cached `list-all` result, Enter/click opens, "first 20 000" note when truncated. Feature #2 Project search — ⌘⇧F panel, results grouped by file, click opens + reveals the line, case-insensitive toggle (plus the engine's regex opt-in as a second toggle), "first 1000 matches" note when truncated. Both call the Plan-4 endpoints; the query is sent as a JSON field (the engine remains the argv-safety boundary).

**Placeholder scan:** none — complete CSS/HTML/JS. The two copies are kept identical by construction (same edits) and verified by the `diff` gate in Step 6.

**Type consistency:** reuses existing helpers verbatim — `api`, `fileOp(url, body, quiet)` (quiet=true so search doesn't alert/refresh), `openFile(path, restoreCursor, silent)`, `baseName`/`parentOf`, `editor.revealLineInCenter`. Endpoint shapes match Plan 4: `GET /api/file/list-all?projectId=…` → `{paths, truncated}`; `POST /api/file/search {projectId, query, caseInsensitive, regex}` → `{matches:[{path,line,text}], truncated}`. Backslash-free and template-literal-free (uses `+` concatenation and `String.fromCharCode(10)` for the newline check), so the Swift `"""` string stays verbatim.

**Deliberate limits:** quick-open caps the rendered list at 200 (client-side) over the engine's 20 000 cap; search shows one capped batch (no streaming, per spec non-goals); the file list is cached per session and refreshed on any tree mutation (not live-watched — that's Phase C). No editor-app behavior outside the two overlays changes, so the keep-mounted host and tab persistence are unaffected.
