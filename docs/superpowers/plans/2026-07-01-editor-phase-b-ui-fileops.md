# Editor Phase B — Plan 6: Editor UI File Ops (Format, Image Preview, Read-Only, Trash Copy)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Surface the remaining Phase B file ops in the shared editor app: (3) a **Format Document** command (⇧⌥F / command palette) plus an opt-in **format-on-save** setting; (4) **image preview** for image files via `read_bytes`; (5) **large-file read-only** — files over the edit cap open viewable-but-not-editable; (6) a trash-aware **delete confirm** using the `trashed` result flag.

**Architecture:** The editor app is one HTML/CSS/JS document in two byte-identical copies (`helm-windows/src-tauri/remote-assets/editor.html` and the Swift `"""` string in `Helm/Sources/Helm/EditorWebApp.swift`); both get identical, backslash-free, template-literal-free edits. Two changes touch the tab lifecycle: an **image tab** carries `{path, image:"data:…"}` and no Monaco model (a `#preview` pane shows it while `#editor` is hidden); a **read-only tab** carries `readOnly:true` and toggles `editor.updateOptions({readOnly})` on activation, with save disabled and a lock hint. Format calls `/api/file/format` and applies the result to the live model via `editor.executeEdits` (undo-preserving, never touching disk); format-on-save runs it before the write and never blocks the save (missing formatter → one-time toast; error → toast, save the original). A lightweight `#toast` gives non-blocking notices.

**Tech Stack:** HTML/CSS/vanilla JS + Monaco (`executeEdits`, `updateOptions`, `addAction`). Verified by `swift build`, `cargo build`, a byte-identity `diff`, and manual smoke.

**Scope note:** Phase B **Plan 6 of 6** (final; spec `docs/superpowers/specs/2026-06-30-editor-phase-b-navigation-fileops-design.md`, features #3–#6). UI only — engines (Plans 1–3) and transports (Plan 4) exist. The trash confirm uses the `trashed` flag as the spec directs: the confirm assumes Trash (the case on macOS and native Windows) and, if the op reports `trashed:false` (a WSL hard-delete), a toast tells the user it was permanent — the honest realization of a flag that is only known on the result.

---

## Task 1: Image preview + large-file read-only (tab-lifecycle changes)

**Files (edit both, identically):**
- Modify: `helm-windows/src-tauri/remote-assets/editor.html`
- Modify: `Helm/Sources/Helm/EditorWebApp.swift`

- [ ] **Step 1: Add the `#preview` pane CSS**

Insert before `</style></head>`:

```
  #preview{flex:1;min-height:0;overflow:auto;display:none;align-items:flex-start;justify-content:center;background:var(--bg);padding:16px}
  #preview.show{display:flex}
  #preview img{max-width:100%;height:auto;background:#fff2;border:1px solid var(--stroke)}
</style></head>
```

- [ ] **Step 2: Add the `#preview` element**

Find:

```
    <div id="editor"></div>
```

Replace with:

```
    <div id="editor"></div>
    <div id="preview"></div>
```

- [ ] **Step 3: Add the `extOf` helper + image extension list**

Find:

```
  function baseName(p){ const i=p.lastIndexOf('/'); return i>=0?p.slice(i+1):p; }
```

Replace with (add the helper + list right after it):

```
  function baseName(p){ const i=p.lastIndexOf('/'); return i>=0?p.slice(i+1):p; }
  function extOf(p){ const i=p.lastIndexOf('.'); return (i>=0?p.slice(i+1):'').toLowerCase(); }
  const IMG_EXTS=['png','jpg','jpeg','gif','webp','svg','bmp','ico'];
```

- [ ] **Step 4: Replace `openFile` (route binaries to image preview; carry `readOnly`)**

Replace the whole `openFile` function:

```
  async function openFile(path, restoreCursor, silent){
    if(!editor){ if(!silent) alert('Editor is still loading — try again in a moment.'); return; }
    const ex=tabs.findIndex(function(t){ return t.path===path; }); if(ex>=0){ activate(ex); return; }
    const r=await readFile(path);
    const again=tabs.findIndex(function(t){ return t.path===path; }); if(again>=0){ activate(again); return; }
    if(r&&r.too_large){ if(!silent) alert('File is too large to open.'); return; }
    if(r&&r.binary){ if(IMG_EXTS.indexOf(extOf(path))>=0){ await openImage(path, silent); } else if(!silent){ alert('Binary file — cannot edit.'); } return; }
    if(!r||!r.ok){ if(!silent) alert('Cannot open file: '+((r&&r.stderr)||'error')); return; }
    const uri=monaco.Uri.file('/'+path);
    const model=monaco.editor.getModel(uri) || monaco.editor.createModel(r.content, langOf(path), uri);
    model.onDidChangeContent(onModelChange);
    tabs.push({ path:path, model:model, saved:r.content, mtime:r.mtime, cursor: restoreCursor||null, readOnly: !!r.read_only });
    activate(tabs.length-1);
    persistTabs();
  }
  async function openImage(path, silent){
    const r=await api('/api/file/read-bytes?projectId='+encodeURIComponent(pid)+'&path='+encodeURIComponent(path));
    let j={}; try{ j=await r.json(); }catch(_){}
    if(!j.ok){ if(!silent) alert(j.too_large?'Image is too large to preview.':'Cannot preview this file.'); return; }
    tabs.push({ path:path, image:'data:'+(j.mime||'application/octet-stream')+';base64,'+j.base64 });
    activate(tabs.length-1);
    persistTabs();
  }
```

- [ ] **Step 5: Replace `activate` (show image pane or text editor + read-only toggle)**

Replace the whole `activate` function:

```
  function activate(i){
    active=i; const tab=tabs[i];
    const prev=document.getElementById('preview'), ed=document.getElementById('editor');
    if(tab.image){
      prev.innerHTML=''; const img=document.createElement('img'); img.src=tab.image; prev.appendChild(img);
      prev.classList.add('show'); ed.style.display='none';
    } else {
      prev.classList.remove('show'); prev.innerHTML=''; ed.style.display='';
      if(editor){
        editor.setModel(tab.model);
        editor.updateOptions({ readOnly: !!tab.readOnly });
        const c=tab.cursor;
        if(c){ editor.setPosition(c); editor.revealPositionInCenter(c); }
        editor.focus();
      }
    }
    renderTabs(); persistTabs();
  }
```

- [ ] **Step 6: Replace `closeTab` (guard tabs without a model)**

Replace the whole `closeTab` function:

```
  function closeTab(i){
    const tab=tabs[i];
    if(tab.model){
      if(tab.model.getValue()!==tab.saved && !confirm('Discard unsaved changes to '+baseName(tab.path)+'?')) return;
      tab.model.dispose();
    }
    tabs.splice(i,1);
    if(i<active) active--;
    if(active>=tabs.length) active=tabs.length-1;
    if(tabs.length){ activate(Math.max(0,active)); }
    else {
      active=-1; if(editor) editor.setModel(null);
      const prev=document.getElementById('preview'); prev.classList.remove('show'); prev.innerHTML=''; document.getElementById('editor').style.display='';
      renderTabs(); persistTabs();
    }
  }
```

- [ ] **Step 7: Replace `renderTabs` (image/read-only hints; dirty guard for modelless tabs)**

Replace the whole `renderTabs` function:

```
  function renderTabs(){
    const t=document.getElementById('tabs'); t.innerHTML='';
    tabs.forEach(function(tab,i){
      const d=document.createElement('div'); d.className='tab'+(i===active?' active':'');
      const dirty=tab.model && tab.model.getValue()!==tab.saved;
      const hint=tab.image?'🖼 ':(tab.readOnly?'🔒 ':'');
      d.textContent=(dirty?'● ':'')+hint+baseName(tab.path);
      d.title=tab.path+(tab.readOnly?' (read-only: exceeds the edit size limit)':'');
      d.onclick=function(){ activate(i); };
      const x=document.createElement('span'); x.className='x'; x.textContent='×'; x.onclick=function(ev){ ev.stopPropagation(); closeTab(i); };
      d.appendChild(x); t.appendChild(d);
    });
  }
```

- [ ] **Step 8: Guard `saveActive` for image/read-only tabs**

Find the first line of `saveActive`:

```
    if(active<0) return; const tab=tabs[active]; const val=tab.model.getValue();
```

Replace with:

```
    if(active<0) return; const tab=tabs[active];
    if(tab.image) return;
    if(tab.readOnly){ toast('This file is read-only (exceeds the edit size limit).'); return; }
    const val=tab.model.getValue();
```

(Task 2 adds the `#toast` element and the `toast()` function; add them there. If you run the manual smoke before Task 2, a read-only save just no-ops — acceptable between commits.)

- [ ] **Step 9: Apply identically to `EditorWebApp.swift`, verify, build, commit**

Apply Steps 1–8 to the body in `EditorWebApp.swift`. Then:

```bash
diff <(tail -n +5 ~/Workspace/personal/Helm/Sources/Helm/EditorWebApp.swift | sed '$d' | sed '$d') ~/Workspace/personal/helm-windows/src-tauri/remote-assets/editor.html && echo BODIES-IDENTICAL
cd ~/Workspace/personal/Helm && swift build
cd ~/Workspace/personal/helm-windows && cargo build 2>&1 | tail -3
```
Expected: `BODIES-IDENTICAL`, both builds succeed. Then commit (both repos, message `feat(editor): image preview + large-file read-only tabs`, trailer `Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>`, staging only the one editor file per repo).

---

## Task 2: Format Document command + format-on-save + toast

**Files (edit both, identically):**
- Modify: `helm-windows/src-tauri/remote-assets/editor.html`
- Modify: `Helm/Sources/Helm/EditorWebApp.swift`

- [ ] **Step 1: Add the toast CSS**

Insert before `</style></head>`:

```
  #toast{position:fixed;left:50%;bottom:24px;transform:translateX(-50%);max-width:80vw;background:#000c;color:var(--text);border:1px solid var(--stroke);border-radius:8px;padding:8px 14px;font-size:12px;opacity:0;pointer-events:none;transition:opacity .2s;z-index:60;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
  #toast.show{opacity:1}
</style></head>
```

- [ ] **Step 2: Add the toast element**

Find:

```
<script src="/vs/loader.js"></script>
```

Replace with (add the toast div before the loader):

```
  <div id="toast"></div>
<script src="/vs/loader.js"></script>
```

- [ ] **Step 3: Add the "Format on save" setting to the panel**

Find:

```
      <label><input type="checkbox" id="s-autosave"> Autosave</label>
```

Replace with:

```
      <label><input type="checkbox" id="s-autosave"> Autosave</label>
      <label><input type="checkbox" id="s-formatsave"> Format on save</label>
```

- [ ] **Step 4: Persist `formatOnSave` in settings**

Find (inside `loadSettings`):

```
      wrap: !!s.wrap, minimap: !!s.minimap, autosave: !!s.autosave,
```

Replace with:

```
      wrap: !!s.wrap, minimap: !!s.minimap, autosave: !!s.autosave, formatOnSave: !!s.formatOnSave,
```

- [ ] **Step 5: Add the toast + format functions**

Find:

```
  let autosaveTimer=null;
```

Replace with (add the helpers just before it):

```
  let toastTimer=null;
  function toast(msg){ const t=document.getElementById('toast'); t.textContent=msg; t.classList.add('show'); if(toastTimer) clearTimeout(toastTimer); toastTimer=setTimeout(function(){ t.classList.remove('show'); }, 2600); }
  const noticed={};
  function notifyOnce(key,msg){ if(noticed[key]) return; noticed[key]=true; toast(msg); }
  function isNoFormatter(m){ m=m||''; return m.indexOf('no formatter')>=0 || m.indexOf('not available')>=0; }
  function applyFormatted(text){
    const model=editor.getModel(); if(!model) return;
    if(model.getValue()===text) return;
    editor.executeEdits('format', [{ range: model.getFullModelRange(), text: text }]);
    editor.pushUndoStop();
  }
  async function formatActive(){
    if(active<0) return; const tab=tabs[active]; if(tab.image||tab.readOnly) return;
    const res=await fileOp('/api/file/format',{ path:tab.path, content:tab.model.getValue() }, true);
    if(res&&res.ok){ applyFormatted(res.formatted); }
    else if(res){ if(isNoFormatter(res.stderr)){ toast('No formatter available for this file type.'); } else { alert('Format failed: '+((res.stderr)||'error')); } }
  }
  let autosaveTimer=null;
```

- [ ] **Step 6: Run format before the write in `saveActive` when the setting is on**

Find (the line added in Task 1, Step 8):

```
    if(tab.readOnly){ toast('This file is read-only (exceeds the edit size limit).'); return; }
    const val=tab.model.getValue();
```

Replace with:

```
    if(tab.readOnly){ toast('This file is read-only (exceeds the edit size limit).'); return; }
    if(settings.formatOnSave){
      const fr=await fileOp('/api/file/format',{ path:tab.path, content:tab.model.getValue() }, true);
      if(fr&&fr.ok){ applyFormatted(fr.formatted); }
      else if(fr){ if(isNoFormatter(fr.stderr)){ notifyOnce('fmt-'+extOf(tab.path), 'No formatter for this file type — saved without formatting.'); } else { toast('Format failed — saved unformatted.'); } }
    }
    const val=tab.model.getValue();
```

- [ ] **Step 7: Sync + handle the settings checkbox**

Find:

```
    document.getElementById('s-autosave').checked=settings.autosave;
```

Replace with:

```
    document.getElementById('s-autosave').checked=settings.autosave;
    document.getElementById('s-formatsave').checked=settings.formatOnSave;
```

Then find:

```
  document.getElementById('s-autosave').onchange=function(e){ settings.autosave=e.target.checked; saveSettings(); };
```

Replace with:

```
  document.getElementById('s-autosave').onchange=function(e){ settings.autosave=e.target.checked; saveSettings(); };
  document.getElementById('s-formatsave').onchange=function(e){ settings.formatOnSave=e.target.checked; saveSettings(); };
```

- [ ] **Step 8: Register the Format Document action (⇧⌥F + command palette)**

Find:

```
    editor.addCommand(monaco.KeyMod.CtrlCmd|monaco.KeyCode.KeyS, saveActive);
```

Replace with:

```
    editor.addCommand(monaco.KeyMod.CtrlCmd|monaco.KeyCode.KeyS, saveActive);
    editor.addAction({ id:'helm.format', label:'Format Document', keybindings:[monaco.KeyMod.Shift|monaco.KeyMod.Alt|monaco.KeyCode.KeyF], contextMenuGroupId:'1_modification', run: formatActive });
```

- [ ] **Step 9: Apply identically to `EditorWebApp.swift`, verify, build, commit**

Apply Steps 1–8 to `EditorWebApp.swift`, then run the same `diff` / `swift build` / `cargo build` gate as Task 1 Step 9. Commit (both repos, message `feat(editor): Format Document command + opt-in format-on-save`, trailer, one file per repo).

---

## Task 3: Trash-aware delete confirm

**Files (edit both, identically):**
- Modify: `helm-windows/src-tauri/remote-assets/editor.html`
- Modify: `Helm/Sources/Helm/EditorWebApp.swift`

- [ ] **Step 1: Update `deleteEntry`**

Find:

```
  function deleteEntry(e){ if(confirm('Delete '+e.name+'? This cannot be undone.')) fileOp('/api/file/delete',{path:e.path}); }
```

Replace with (confirm assumes Trash; toast if it turned out to be a permanent WSL delete):

```
  async function deleteEntry(e){
    if(!confirm('Move '+e.name+' to Trash?')) return;
    const res=await fileOp('/api/file/delete',{path:e.path});
    if(res&&res.ok&&res.trashed===false) toast('Deleted permanently (no Recycle Bin for this location).');
  }
```

- [ ] **Step 2: Apply identically to `EditorWebApp.swift`, verify, build, commit**

Apply Step 1 to `EditorWebApp.swift`, then run the same `diff` / `swift build` / `cargo build` gate. Commit (both repos, message `feat(editor): trash-aware delete confirm (Move to Trash / permanent notice)`, trailer, one file per repo).

---

## Final gate (after all tasks)

```bash
diff <(tail -n +5 ~/Workspace/personal/Helm/Sources/Helm/EditorWebApp.swift | sed '$d' | sed '$d') ~/Workspace/personal/helm-windows/src-tauri/remote-assets/editor.html && echo BODIES-IDENTICAL
grep -c '\\|`' ~/Workspace/personal/helm-windows/src-tauri/remote-assets/editor.html   # expect 0
cd ~/Workspace/personal/Helm && swift build
cd ~/Workspace/personal/helm-windows && cargo build 2>&1 | tail -3
```
Expected: `BODIES-IDENTICAL`, 0 backslashes/backticks, both builds clean.

## Manual smoke test (needs the running apps)

- **Image preview:** open a `.png`/`.svg`/etc from the tree → a preview tab (🖼) shows the image; other binaries still show the "Binary file — cannot edit" notice; an over-cap image shows "too large to preview". Closing the tab is clean; switching between an image tab and a code tab shows/hides the editor correctly.
- **Read-only:** open a file between 2 MiB and 10 MiB → it opens viewable with a 🔒 tab hint; scrolling and ⌘F find work; typing does nothing; ⌘S toasts "read-only". Switching to a normal file restores editing.
- **Format command:** ⇧⌥F (or command palette → "Format Document") on a JS/TS/py/rs/go/c file with the formatter installed reformats the buffer in place; ⌘Z undoes it in one step; on a file type with no formatter, a toast says so; the file on disk is untouched until you save.
- **Format on save:** enable "Format on save" in ⚙ settings → ⌘S formats then saves; with no formatter, the save still succeeds and a one-time toast appears (no repeated nagging); a formatter error saves the original with a toast.
- **Trash:** delete a file from the tree → confirm reads "Move name to Trash?"; on macOS / native Windows it lands in Trash/Recycle Bin; on a WSL-resident project a toast notes it was permanent.

## Self-Review

**Spec coverage:** #3 Format — "Format Document" action (⇧⌥F + palette) applies formatted text to the live model via `executeEdits` (undo-preserving, disk untouched) + opt-in "format on save" that runs before the write, never blocks it (missing formatter → one-time notice; error → keep original + notice). #4 Image/binary preview — image extensions fetch `read_bytes` and render `data:` `<img>`; other binaries keep the notice. #5 Large-file read-only — `read_only` files open in a read-only model with a lock hint; view/scroll/find work, edit/save disabled. #6 Trash — confirm says "Move to Trash?" and a `trashed:false` result toasts the permanent-delete case.

**Placeholder scan:** none — full replacement functions. The one cross-task dependency (Task 1 Step 8 references `toast`, added in Task 2) is called out with its benign between-commits behavior.

**Type consistency:** reuses `fileOp(...,true)` (quiet), `api`, `readFile`, `baseName`, `langOf`, `settings`/`saveSettings`/`syncSettingsUI`, and the tab shape `{path, model, saved, mtime, cursor}` extended with `readOnly` / `image`. Endpoints match Plan 4: `GET /api/file/read-bytes` → `{ok, base64, mime, too_large}`; `POST /api/file/format {path, content}` → `{ok, formatted, stderr}`; `POST /api/file/delete` → `{ok, trashed, stderr}`; `read` → adds `read_only`. Backslash-free and template-literal-free (string `+` concatenation only). Both copies kept byte-identical (diff gate per task).

**Deliberate limits:** image tabs are view-only (no editing/saving of binaries); the "format on save" missing-formatter notice is once-per-extension-per-session (via `notifyOnce`) to avoid nagging; the trash confirm can't know the runtime pre-op so it assumes Trash and corrects post-op via the `trashed` flag (the flag's only available moment); no formatter-config UI (auto-detected, per spec non-goals).
