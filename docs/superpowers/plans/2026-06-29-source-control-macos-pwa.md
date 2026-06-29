# macOS PWA Source Control Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Expose full source control from the served PWA on macOS — a token-gated `/api/git/*` route family on `RemoteServer`, and a mobile source-control screen in the PWA (`RemoteWebApp.swift`) that reads the snake_case wire contract.

**Architecture:** Git models gain `Codable`; a `GitJSON.encode` helper serializes them with `convertToSnakeCase` so the JSON keys (`status_code`, `is_current`, `short_sha`, …) match what the Windows backend will emit (Plan 5), letting one PWA JS read both. `RemoteServer` gets a `gitRoutes()` family: reads resolve the project path from `?projectId=` and return encoded JSON; mutations parse the body, run the op, and return `GitOpResult`. Because Swifter route handlers are synchronous, a small `blocking` bridge runs the async `GitService` ops to completion off the main thread. The PWA adds a full-screen overlay (`#git-screen`) reached from a per-project "Source Control" button, plus a diff overlay.

**Tech Stack:** Swift (Swifter, `JSONEncoder`), XCTest (HelmCore layer), vanilla JS/HTML/CSS (inside the `RemoteWebApp.swift` string literal). The PWA is verified by `swift build` (the literal must compile) + a manual smoke test on a phone/browser.

**Plan scope note:** This is **Plan 3 of 6** for the Full Source Control spec. It consumes the Plan 1 engine + the Plan 2 `commitDiff`. It honors the **snake_case git wire contract** recorded in the Plan 1 doc. The **AI-draft commit button is Plan 6.** Windows is Plans 4–5; the Windows PWA copy (`remote-assets/index.html`) is kept in sync there.

---

## File Structure

- **Modify** `Sources/HelmCore/Models/GitModels.swift` — add `Codable` to the git models; add `GitJSON.encode`.
- **Modify** `Tests/HelmCoreTests/GitServiceTests.swift` — test the snake_case encoding.
- **Modify** `Sources/Helm/AppState+Git.swift` — add `remoteProjectPath(id:)`.
- **Modify** `Sources/Helm/RemoteServer.swift` — add the `blocking` bridge + `gitRoutes()` and call it from `routes()`.
- **Modify** `Sources/Helm/RemoteWebApp.swift` — add the git overlay screens, CSS, the per-project "Source Control" button, and the git JS.

---

## Task 1: Codable git models + GitJSON (HelmCore, TDD)

**Files:**
- Modify: `Sources/HelmCore/Models/GitModels.swift`
- Test: `Tests/HelmCoreTests/GitServiceTests.swift`

- [ ] **Step 1: Write the failing test**

Add to `GitServiceTests.swift`:

```swift
func testGitJSONUsesSnakeCaseKeys() {
    let commit = GitCommit(sha: "abc", shortSha: "ab", author: "A", date: "2026-06-29", subject: "s")
    let cj = String(data: GitJSON.encode(commit), encoding: .utf8) ?? ""
    XCTAssertTrue(cj.contains("\"short_sha\""))
    XCTAssertFalse(cj.contains("\"shortSha\""))

    let change = GitFileChange(path: "a.txt", statusCode: " M", staged: false)
    let fj = String(data: GitJSON.encode(change), encoding: .utf8) ?? ""
    XCTAssertTrue(fj.contains("\"status_code\""))

    let branch = GitBranch(name: "main", isCurrent: true)
    let bj = String(data: GitJSON.encode(branch), encoding: .utf8) ?? ""
    XCTAssertTrue(bj.contains("\"is_current\""))

    let status = GitStatus(isRepository: true, branch: "main", changes: [change])
    let sj = String(data: GitJSON.encode(status), encoding: .utf8) ?? ""
    XCTAssertTrue(sj.contains("\"is_repository\""))
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd ~/Workspace/personal/Helm && swift test --filter GitServiceTests/testGitJSONUsesSnakeCaseKeys`
Expected: FAIL — `GitJSON` is undefined (and the models aren't `Encodable`).

- [ ] **Step 3: Write minimal implementation**

In `GitModels.swift`, add `Codable` to each git type's conformance list. Change the declarations:
- `public struct GitFileChange: Identifiable, Sendable, Hashable {` → `public struct GitFileChange: Identifiable, Sendable, Hashable, Codable {`
- `public struct GitStatus: Sendable {` → `public struct GitStatus: Sendable, Codable {`
- `public struct GitOpResult: Sendable, Equatable {` → `public struct GitOpResult: Sendable, Equatable, Codable {`
- `public struct GitCommit: Identifiable, Sendable, Hashable {` → `public struct GitCommit: Identifiable, Sendable, Hashable, Codable {`
- `public struct GitBranch: Identifiable, Sendable, Hashable {` → `public struct GitBranch: Identifiable, Sendable, Hashable, Codable {`
- `public struct GitStash: Identifiable, Sendable, Hashable {` → `public struct GitStash: Identifiable, Sendable, Hashable, Codable {`

(The computed `id`/`statusLabel` properties are not stored, so they are not encoded — synthesis is over stored properties only.)

Then append to the end of `GitModels.swift`:

```swift
/// JSON encoding for the git wire contract shared by the macOS and Windows PWAs.
public enum GitJSON {
    /// Encodes a git model with snake_case keys (`status_code`, `is_current`,
    /// `short_sha`, `is_repository`), matching the Rust backend's serde output so
    /// one PWA frontend can read responses from either server.
    public static func encode<T: Encodable>(_ value: T) -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return (try? encoder.encode(value)) ?? Data("null".utf8)
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `cd ~/Workspace/personal/Helm && swift test --filter GitServiceTests/testGitJSONUsesSnakeCaseKeys`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
cd ~/Workspace/personal/Helm
git add Sources/HelmCore/Models/GitModels.swift Tests/HelmCoreTests/GitServiceTests.swift
git commit -m "feat(git): Codable git models + GitJSON snake_case encoder

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 2: RemoteServer /api/git/* routes

**Files:**
- Modify: `Sources/Helm/AppState+Git.swift`
- Modify: `Sources/Helm/RemoteServer.swift`

- [ ] **Step 1: Add a project-path resolver to AppState**

Append to `Sources/Helm/AppState+Git.swift` (inside the existing `extension AppState`):

```swift
    /// Resolve a project's working-directory path from its id string (for the
    /// PWA git routes). Returns nil for an unknown/invalid id.
    func remoteProjectPath(id: String) -> String? {
        guard let uid = UUID(uuidString: id) else { return nil }
        return workspace.project(withID: uid)?.path
    }
```

> If `workspace.project(withID:)` is not the exact accessor (confirm against `AppState.swift` — it is used around the session-lookup code), use whatever existing API returns a `Project` for a `UUID` and read its `.path`.

- [ ] **Step 2: Add the async→sync bridge + a result box to RemoteServer.swift**

At the **top level** of `RemoteServer.swift` (file scope, e.g. just below the `import` lines), add:

```swift
/// Holds an async result so a synchronous Swifter handler can wait on it.
private final class GitResultBox<T>: @unchecked Sendable { var value: T? }
```

Inside the `RemoteServer` class, add this static helper (near the other `static func http`):

```swift
    /// Runs an async git op to completion from a synchronous Swifter handler.
    /// Safe here: Swifter handlers run off the main thread and GitService dispatches
    /// its work to a background queue, so the wait cannot deadlock the main actor.
    nonisolated static func blocking<T: Sendable>(_ op: @escaping @Sendable () async -> T) -> T {
        let sem = DispatchSemaphore(value: 0)
        let box = GitResultBox<T>()
        Task.detached { box.value = await op(); sem.signal() }
        sem.wait()
        return box.value!
    }
```

- [ ] **Step 3: Register the git routes**

In `RemoteServer.swift`, find `private func routes()` and add a call to `gitRoutes()` at the end of its body (after the existing route registrations, before the closing brace of `routes()`):

```swift
        gitRoutes()
```

Then add these methods to the `RemoteServer` class (place them near `mutationRoute`):

```swift
    private func gitForbidden() -> HttpResponse {
        RemoteServer.http(Data("forbidden".utf8), "text/plain", status: 403, reason: "Forbidden")
    }

    /// Resolve a project path from its id, on the main actor.
    private func gitPath(_ id: String?) -> String? {
        guard let id, !id.isEmpty else { return nil }
        return DispatchQueue.main.sync { self.app?.remoteProjectPath(id: id) }
    }

    /// Token-gated GET: resolves the project path from `?projectId=` and returns the
    /// JSON produced by `make(path)` (already snake_case-encoded).
    private func gitReadRoute(_ make: @escaping @Sendable (String) async -> Data) -> (HttpRequest) -> HttpResponse {
        return { [weak self] request in
            guard let self else { return RemoteServer.http(Data("forbidden".utf8), "text/plain", status: 403, reason: "Forbidden") }
            guard self.authorized(request) else { return self.gitForbidden() }
            let raw = request.queryParams.first { $0.0 == "projectId" }?.1
            let pid = raw?.removingPercentEncoding ?? raw
            guard let path = self.gitPath(pid) else {
                return RemoteServer.http(Data("{}".utf8), "application/json", status: 404, reason: "Not Found")
            }
            return RemoteServer.http(RemoteServer.blocking { await make(path) }, "application/json")
        }
    }

    /// Token-gated POST: parses the JSON body, resolves the path from `projectId`,
    /// runs `op(path, body)`, returns the GitOpResult as JSON.
    private func gitOpRoute(_ op: @escaping @Sendable (String, [String: Any]) async -> GitOpResult) -> (HttpRequest) -> HttpResponse {
        return { [weak self] request in
            guard let self else { return RemoteServer.http(Data("forbidden".utf8), "text/plain", status: 403, reason: "Forbidden") }
            guard self.authorized(request) else { return self.gitForbidden() }
            let body = ((try? JSONSerialization.jsonObject(with: Data(request.body))) as? [String: Any]) ?? [:]
            guard let path = self.gitPath(body["projectId"] as? String) else {
                return RemoteServer.http(Data("{\"ok\":false,\"stderr\":\"unknown project\"}".utf8), "application/json", status: 404, reason: "Not Found")
            }
            let result = RemoteServer.blocking { await op(path, body) }
            return RemoteServer.http(GitJSON.encode(result), "application/json")
        }
    }

    private func gitRoutes() {
        server["/api/git/status"]   = gitReadRoute { GitJSON.encode(await GitService.status(at: $0)) }
        server["/api/git/branches"] = gitReadRoute { GitJSON.encode(await GitService.branches(at: $0)) }
        server["/api/git/log"]      = gitReadRoute { GitJSON.encode(await GitService.log(at: $0, limit: 50)) }
        server["/api/git/stashes"]  = gitReadRoute { GitJSON.encode(await GitService.stashes(at: $0)) }

        // Diff: ?projectId=&file=&staged=1  OR  ?projectId=&sha=…  → {"diff":"…"}
        server["/api/git/diff"] = { [weak self] request in
            guard let self else { return RemoteServer.http(Data("forbidden".utf8), "text/plain", status: 403, reason: "Forbidden") }
            guard self.authorized(request) else { return self.gitForbidden() }
            func q(_ k: String) -> String? { let r = request.queryParams.first { $0.0 == k }?.1; return r?.removingPercentEncoding ?? r }
            guard let path = self.gitPath(q("projectId")) else {
                return RemoteServer.http(Data("{}".utf8), "application/json", status: 404, reason: "Not Found")
            }
            let file = q("file"); let staged = q("staged") == "1"; let sha = q("sha")
            let diff: String = RemoteServer.blocking {
                if let sha, !sha.isEmpty { return await GitService.commitDiff(at: path, sha: sha) }
                return await GitService.diff(at: path, file: file, staged: staged)
            }
            let data = (try? JSONSerialization.data(withJSONObject: ["diff": diff])) ?? Data("{\"diff\":\"\"}".utf8)
            return RemoteServer.http(data, "application/json")
        }

        server["/api/git/stage"]         = gitOpRoute { await GitService.stage(at: $0, file: $1["file"] as? String ?? "") }
        server["/api/git/unstage"]       = gitOpRoute { await GitService.unstage(at: $0, file: $1["file"] as? String ?? "") }
        server["/api/git/stage-all"]     = gitOpRoute { p, _ in await GitService.stageAll(at: p) }
        server["/api/git/unstage-all"]   = gitOpRoute { p, _ in await GitService.unstageAll(at: p) }
        server["/api/git/commit"]        = gitOpRoute { await GitService.commit(at: $0, message: $1["message"] as? String ?? "") }
        server["/api/git/fetch"]         = gitOpRoute { p, _ in await GitService.fetch(at: p) }
        server["/api/git/pull"]          = gitOpRoute { p, _ in await GitService.pull(at: p) }
        server["/api/git/push"]          = gitOpRoute { p, _ in await GitService.push(at: p) }
        server["/api/git/branch/create"] = gitOpRoute { await GitService.createBranch(at: $0, name: $1["name"] as? String ?? "") }
        server["/api/git/branch/switch"] = gitOpRoute { await GitService.switchBranch(at: $0, name: $1["name"] as? String ?? "") }
        server["/api/git/branch/delete"] = gitOpRoute { await GitService.deleteBranch(at: $0, name: $1["name"] as? String ?? "") }
        server["/api/git/stash/save"]    = gitOpRoute { await GitService.stashSave(at: $0, message: $1["message"] as? String) }
        server["/api/git/stash/pop"]     = gitOpRoute { await GitService.stashPop(at: $0, index: $1["index"] as? Int ?? 0) }
        server["/api/git/stash/drop"]    = gitOpRoute { await GitService.stashDrop(at: $0, index: $1["index"] as? Int ?? 0) }
        server["/api/git/discard"]       = gitOpRoute { await GitService.discard(at: $0, file: $1["file"] as? String ?? "", untracked: ($1["untracked"] as? Bool) ?? false) }
        server["/api/git/discard-all"]   = gitOpRoute { p, _ in await GitService.discardAll(at: p) }
        server["/api/git/init"]          = gitOpRoute { p, _ in await GitService.initRepo(at: p) }
    }
```

- [ ] **Step 4: Build to verify it compiles**

Run: `cd ~/Workspace/personal/Helm && swift build`
Expected: Build succeeds. (If `authorized`/`server`/`queryParams` names differ, match the existing route code already in the file.)

- [ ] **Step 5: Commit**

```bash
cd ~/Workspace/personal/Helm
git add Sources/Helm/AppState+Git.swift Sources/Helm/RemoteServer.swift
git commit -m "feat(git): add token-gated /api/git/* routes to RemoteServer

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 3: PWA git screen in RemoteWebApp.swift

`RemoteWebApp.swift` is a single Swift multiline string literal containing the whole PWA (HTML + CSS + JS). **Escaping rule:** any backslash the JS needs must be doubled in the Swift literal (e.g. a JS newline `'\n'` is written `'\\n'`). JS template literals (`` `${x}` ``) are fine — Swift does not interpolate `${}`.

**Files:**
- Modify: `Sources/Helm/RemoteWebApp.swift`

- [ ] **Step 1: Add the git screen CSS**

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

In `render(s)`, in the `sp.projects.forEach(p=>{ … })` block, after the line that appends the `+ Session` button (`acts.appendChild(mk('+ Session',…));`), add:

```javascript
          acts.appendChild(mk('Source Control','soft',()=>openGit(p.id,p.name,(running[p.id]||[]).length)));
```

- [ ] **Step 4: Add the git JS**

Immediately after the `function post(path,obj){ … }` line, add this block. It is self-contained (defines its own button helper `gb`), reads the snake_case wire contract, and surfaces `stderr` from failed ops via `alert`.

```javascript
    // ---- Source Control (Plan 3) ----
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
      body.innerHTML = text ? text.split('\\n').map(l=>{
        const c = (l[0]==='+'&&l.slice(0,3)!=='+++')?'da' : (l[0]==='-'&&l.slice(0,3)!=='---')?'dd' : (l.slice(0,2)==='@@')?'dh' : '';
        return '<div class="dl '+c+'">'+esc(l||' ')+'</div>';
      }).join('') : '<p class="muted">No changes to show.</p>';
    }
    function closeDiff(){ document.getElementById('git-diff-screen').style.display='none'; }
```

- [ ] **Step 5: Build to verify the Swift literal still compiles**

Run: `cd ~/Workspace/personal/Helm && swift build`
Expected: Build succeeds (a malformed string literal would fail the build).

- [ ] **Step 6: Manual smoke test** (the PWA can't be unit-tested)

Run the app (`swift run`), start the remote server from Settings, open the PWA (scan the QR or load the URL + token), then:
- Tap **Source Control** on a project card → the git screen shows the branch, changes, commit box, history, stashes.
- Stage / unstage a file; the lists update. Tap a file path → the diff overlay shows the colorized diff.
- Type a message → **Commit** (enabled only with something staged) clears the changes.
- **Discard** on a file and **Discard all** prompt a confirm; confirming reverts.
- **Fetch/Pull/Push** run; an error (e.g. no upstream) shows an `alert` with the git stderr.
- The branch `<select>` switches branches; **New branch** / **Delete branch** prompt and work.
- **Stash** saves; **Pop/Drop** work. Tap a commit → its diff shows.
- A non-repo project shows **Initialize repository**, which works.

- [ ] **Step 7: Commit**

```bash
cd ~/Workspace/personal/Helm
git add Sources/Helm/RemoteWebApp.swift
git commit -m "feat(git): add Source Control screen to the macOS PWA

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Self-Review

**Spec coverage (the macOS-PWA slice):** all `/api/git/*` operations exist and are token-gated (Task 2); the PWA surfaces branch bar (switch/create/delete + fetch/pull/push + stash) , staged/unstaged changes with per-file diff/stage/unstage/discard + stage-all/unstage-all/discard-all, a commit box gated on staged content, history (tap → commit diff), stashes (save/pop/drop), a file/commit diff overlay, and `git init` for non-repos (Task 3). Full parity per the approved "all token-gated" PWA scope.

**Wire contract:** responses are snake_case via `GitJSON.encode` (Task 1, tested); the PWA reads `status_code`/`is_repository`/`is_current`/`short_sha`. Request bodies use the PWA's existing camelCase convention (`projectId`), parsed by the routes.

**Placeholder scan:** none — complete code/commands throughout. The only judgment hooks are the two "confirm the existing accessor/route names" notes (Task 2 Step 1 and Step 4), which point at real, existing code.

**Type consistency:** `GitJSON.encode` (Task 1) is used by every route and by `gitOpRoute` (Task 2). `remoteProjectPath` (Task 2 Step 1) is called by `gitPath` (Task 2 Step 3). The PWA JS field names match the snake_case keys the encoder produces.

**Deliberate scope limits (not defects):**
- No AI-draft commit button (Plan 6).
- The live-session warning IS shown in the PWA commit box, but it's sourced from the dashboard's per-project running count (passed into `openGit`), not from the git status payload — so it reflects the count at the moment the screen was opened, which is sufficient for a non-blocking warning.
- Branch switch/create/delete use a `<select>` + `prompt`/`confirm` (mobile-simple) rather than a custom menu.
- `nil` `GitStatus.branch` is omitted by Swift's encoder vs `null` on the Rust side; harmless because the PWA reads `status.branch || ''`.
