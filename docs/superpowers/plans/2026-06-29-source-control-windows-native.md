# Windows Native Source Control Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Bring full source control to the Windows app (`helm-windows`, Tauri + React) — the Rust `commit_diff` mirror, Tauri command wrappers over the existing Rust git engine, the `api.ts` contract, and a React Source Control panel replacing the `diffs` tab.

**Architecture:** The Rust engine (`git_service.rs`) already has the full op set from Plan 1; this plan adds the one missing read (`commit_diff`), then exposes every op as a thin Tauri command (`resolve_project` → `git_service::*`), registers them, types them in `api.ts` (snake_case responses per the wire contract), and builds a React panel mirroring the macOS native panel from Plan 2 (branch bar, staged/unstaged changes with diff/stage/discard, commit box with live-session warning, history + stashes, diff pane, `git init`).

**Tech Stack:** Rust (Tauri commands), TypeScript/React (Zustand store, Tailwind), `cargo test` for the one TDD'd engine function; the Tauri commands and React panel are verified by `cargo build` + the frontend typecheck/build, plus a manual smoke test (the human runs the app).

**Plan scope note:** This is **Plan 4 of 6**. It consumes the Plan 1 Rust engine and pays back the **Rust `commit_diff` mirror deferred from Plan 2**. Responses use **snake_case** (the engine's serde default = the wire contract). The Windows PWA is Plan 5; the **AI-draft commit button is Plan 6** (not here).

---

## File Structure

- **Modify** `crates/helm-core/src/git_diff.rs` — (none needed; models already `Serialize`). *No change unless a test helper is missing.*
- **Modify** `src-tauri/src/git_service.rs` — add `commit_diff` + a TDD test.
- **Modify** `src-tauri/src/commands.rs` — add git command wrappers + extend `git_diff` with `staged`.
- **Modify** `src-tauri/src/lib.rs` — register the new commands.
- **Modify** `src/api.ts` — add types (`GitOpResult`, `GitCommit`, `GitBranch`, `GitStash`) + api methods; extend `gitDiff`.
- **Create** `src/components/SourceControlPanel.tsx` — the panel.
- **Modify** `src/components/ProjectDetail.tsx` — render the panel for the `diffs` tab (renamed "source control").
- **Delete** `src/components/DiffView.tsx` — superseded.

---

## Task 1: Rust `commit_diff` (TDD)

**Files:**
- Modify: `src-tauri/src/git_service.rs`

- [ ] **Step 1: Write the failing test**

Add to the `#[cfg(test)] mod tests` in `git_service.rs` (it already has `seeded_repo()`):

```rust
    #[test]
    fn commit_diff_shows_commit() {
        let p = seeded_repo();
        let rt = ClaudeRuntime::Native;
        let commits = log(&p, 5, &rt);
        let sha = commits[0].sha.clone();
        let d = commit_diff(&p, &sha, &rt);
        assert!(d.contains("a.txt"));
        assert!(d.contains("seed"));
        fs::remove_dir_all(&p).ok();
    }
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd ~/Workspace/personal/helm-windows && cargo test -p helm commit_diff_shows_commit`
Expected: FAIL — `commit_diff` not defined.

- [ ] **Step 3: Write minimal implementation**

Add to `git_service.rs` (after the `diff` function):

```rust
/// Unified diff (with the commit header) for a single commit, via `git show`.
/// Mirrors the Swift engine's `commitDiff`. Routes through the WSL-aware `git()` helper.
pub fn commit_diff(path: &str, sha: &str, runtime: &ClaudeRuntime) -> String {
    git(&["show", "--no-color", sha], path, runtime)
        .map(|o| String::from_utf8_lossy(&o.stdout).to_string())
        .unwrap_or_default()
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `cd ~/Workspace/personal/helm-windows && cargo test -p helm commit_diff_shows_commit`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
cd ~/Workspace/personal/helm-windows
git add src-tauri/src/git_service.rs
git commit -m "feat(git): add Rust commit_diff (mirror of Swift commitDiff)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 2: Tauri command wrappers

**Files:**
- Modify: `src-tauri/src/commands.rs`
- Modify: `src-tauri/src/lib.rs`

- [ ] **Step 1: Extend the git_diff import**

In `commands.rs`, change:
```rust
use helm_core::git_diff::GitStatus;
```
to:
```rust
use helm_core::git_diff::{GitStatus, GitBranch, GitCommit, GitStash, GitOpResult};
```

- [ ] **Step 2: Extend `git_diff` to accept `staged`**

Replace the existing `git_diff` command with:

```rust
#[tauri::command]
pub fn git_diff(state: State<AppState>, project_id: Uuid, file: Option<String>, staged: Option<bool>) -> String {
    let Some(project) = resolve_project(&state, project_id) else { return String::new(); };
    crate::git_service::diff(&project.path, &project.runtime, file.as_deref(), staged.unwrap_or(false))
}
```

- [ ] **Step 3: Add the new git commands**

Append to `commands.rs` (after `git_diff`). A small helper keeps the "unknown project" path DRY:

```rust
fn no_project() -> GitOpResult {
    GitOpResult { ok: false, stdout: String::new(), stderr: "project not found".into() }
}

#[tauri::command]
pub fn git_commit_diff(state: State<AppState>, project_id: Uuid, sha: String) -> String {
    let Some(p) = resolve_project(&state, project_id) else { return String::new(); };
    crate::git_service::commit_diff(&p.path, &sha, &p.runtime)
}

#[tauri::command]
pub fn git_branches(state: State<AppState>, project_id: Uuid) -> Vec<GitBranch> {
    let Some(p) = resolve_project(&state, project_id) else { return vec![]; };
    crate::git_service::branches(&p.path, &p.runtime)
}

#[tauri::command]
pub fn git_log(state: State<AppState>, project_id: Uuid) -> Vec<GitCommit> {
    let Some(p) = resolve_project(&state, project_id) else { return vec![]; };
    crate::git_service::log(&p.path, 50, &p.runtime)
}

#[tauri::command]
pub fn git_stashes(state: State<AppState>, project_id: Uuid) -> Vec<GitStash> {
    let Some(p) = resolve_project(&state, project_id) else { return vec![]; };
    crate::git_service::stashes(&p.path, &p.runtime)
}

#[tauri::command]
pub fn git_stage(state: State<AppState>, project_id: Uuid, file: String) -> GitOpResult {
    let Some(p) = resolve_project(&state, project_id) else { return no_project(); };
    crate::git_service::stage(&p.path, &file, &p.runtime)
}

#[tauri::command]
pub fn git_unstage(state: State<AppState>, project_id: Uuid, file: String) -> GitOpResult {
    let Some(p) = resolve_project(&state, project_id) else { return no_project(); };
    crate::git_service::unstage(&p.path, &file, &p.runtime)
}

#[tauri::command]
pub fn git_stage_all(state: State<AppState>, project_id: Uuid) -> GitOpResult {
    let Some(p) = resolve_project(&state, project_id) else { return no_project(); };
    crate::git_service::stage_all(&p.path, &p.runtime)
}

#[tauri::command]
pub fn git_unstage_all(state: State<AppState>, project_id: Uuid) -> GitOpResult {
    let Some(p) = resolve_project(&state, project_id) else { return no_project(); };
    crate::git_service::unstage_all(&p.path, &p.runtime)
}

#[tauri::command]
pub fn git_commit(state: State<AppState>, project_id: Uuid, message: String) -> GitOpResult {
    let Some(p) = resolve_project(&state, project_id) else { return no_project(); };
    crate::git_service::commit(&p.path, &message, &p.runtime)
}

#[tauri::command]
pub fn git_fetch(state: State<AppState>, project_id: Uuid) -> GitOpResult {
    let Some(p) = resolve_project(&state, project_id) else { return no_project(); };
    crate::git_service::fetch(&p.path, &p.runtime)
}

#[tauri::command]
pub fn git_pull(state: State<AppState>, project_id: Uuid) -> GitOpResult {
    let Some(p) = resolve_project(&state, project_id) else { return no_project(); };
    crate::git_service::pull(&p.path, &p.runtime)
}

#[tauri::command]
pub fn git_push(state: State<AppState>, project_id: Uuid) -> GitOpResult {
    let Some(p) = resolve_project(&state, project_id) else { return no_project(); };
    crate::git_service::push(&p.path, &p.runtime)
}

#[tauri::command]
pub fn git_create_branch(state: State<AppState>, project_id: Uuid, name: String) -> GitOpResult {
    let Some(p) = resolve_project(&state, project_id) else { return no_project(); };
    crate::git_service::create_branch(&p.path, &name, &p.runtime)
}

#[tauri::command]
pub fn git_switch_branch(state: State<AppState>, project_id: Uuid, name: String) -> GitOpResult {
    let Some(p) = resolve_project(&state, project_id) else { return no_project(); };
    crate::git_service::switch_branch(&p.path, &name, &p.runtime)
}

#[tauri::command]
pub fn git_delete_branch(state: State<AppState>, project_id: Uuid, name: String) -> GitOpResult {
    let Some(p) = resolve_project(&state, project_id) else { return no_project(); };
    crate::git_service::delete_branch(&p.path, &name, &p.runtime)
}

#[tauri::command]
pub fn git_stash_save(state: State<AppState>, project_id: Uuid, message: Option<String>) -> GitOpResult {
    let Some(p) = resolve_project(&state, project_id) else { return no_project(); };
    crate::git_service::stash_save(&p.path, message.as_deref(), &p.runtime)
}

#[tauri::command]
pub fn git_stash_pop(state: State<AppState>, project_id: Uuid, index: i32) -> GitOpResult {
    let Some(p) = resolve_project(&state, project_id) else { return no_project(); };
    crate::git_service::stash_pop(&p.path, index, &p.runtime)
}

#[tauri::command]
pub fn git_stash_drop(state: State<AppState>, project_id: Uuid, index: i32) -> GitOpResult {
    let Some(p) = resolve_project(&state, project_id) else { return no_project(); };
    crate::git_service::stash_drop(&p.path, index, &p.runtime)
}

#[tauri::command]
pub fn git_discard(state: State<AppState>, project_id: Uuid, file: String, untracked: bool) -> GitOpResult {
    let Some(p) = resolve_project(&state, project_id) else { return no_project(); };
    crate::git_service::discard(&p.path, &file, untracked, &p.runtime)
}

#[tauri::command]
pub fn git_discard_all(state: State<AppState>, project_id: Uuid) -> GitOpResult {
    let Some(p) = resolve_project(&state, project_id) else { return no_project(); };
    crate::git_service::discard_all(&p.path, &p.runtime)
}

#[tauri::command]
pub fn git_init(state: State<AppState>, project_id: Uuid) -> GitOpResult {
    let Some(p) = resolve_project(&state, project_id) else { return no_project(); };
    crate::git_service::init_repo(&p.path, &p.runtime)
}
```

- [ ] **Step 4: Register the commands in lib.rs**

In `src-tauri/src/lib.rs`, in the `tauri::generate_handler![…]` list, after the existing `commands::git_diff,` line, add:

```rust
            commands::git_commit_diff,
            commands::git_branches,
            commands::git_log,
            commands::git_stashes,
            commands::git_stage,
            commands::git_unstage,
            commands::git_stage_all,
            commands::git_unstage_all,
            commands::git_commit,
            commands::git_fetch,
            commands::git_pull,
            commands::git_push,
            commands::git_create_branch,
            commands::git_switch_branch,
            commands::git_delete_branch,
            commands::git_stash_save,
            commands::git_stash_pop,
            commands::git_stash_drop,
            commands::git_discard,
            commands::git_discard_all,
            commands::git_init,
```

- [ ] **Step 5: Build to verify it compiles**

Run: `cd ~/Workspace/personal/helm-windows && cargo build`
Expected: Build succeeds.

- [ ] **Step 6: Commit**

```bash
cd ~/Workspace/personal/helm-windows
git add src-tauri/src/commands.rs src-tauri/src/lib.rs
git commit -m "feat(git): add Tauri commands for full source control

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 3: api.ts types + methods

**Files:**
- Modify: `src/api.ts`

- [ ] **Step 1: Add the types**

After the existing `GitStatus` interface (line ~20), add:

```typescript
export interface GitOpResult { ok: boolean; stdout: string; stderr: string; }
export interface GitCommit { sha: string; short_sha: string; author: string; date: string; subject: string; }
export interface GitBranch { name: string; is_current: boolean; }
export interface GitStash { index: number; message: string; }
```

- [ ] **Step 2: Extend `gitDiff` and add the methods**

Replace the existing `gitDiff` line and add the new methods right after `gitDiff` in the `api` object:

```typescript
  gitDiff: (projectId: string, file?: string, staged?: boolean) =>
    invoke<string>("git_diff", { projectId, file, staged }),
  gitCommitDiff: (projectId: string, sha: string) => invoke<string>("git_commit_diff", { projectId, sha }),
  gitBranches: (projectId: string) => invoke<GitBranch[]>("git_branches", { projectId }),
  gitLog: (projectId: string) => invoke<GitCommit[]>("git_log", { projectId }),
  gitStashes: (projectId: string) => invoke<GitStash[]>("git_stashes", { projectId }),
  gitStage: (projectId: string, file: string) => invoke<GitOpResult>("git_stage", { projectId, file }),
  gitUnstage: (projectId: string, file: string) => invoke<GitOpResult>("git_unstage", { projectId, file }),
  gitStageAll: (projectId: string) => invoke<GitOpResult>("git_stage_all", { projectId }),
  gitUnstageAll: (projectId: string) => invoke<GitOpResult>("git_unstage_all", { projectId }),
  gitCommit: (projectId: string, message: string) => invoke<GitOpResult>("git_commit", { projectId, message }),
  gitFetch: (projectId: string) => invoke<GitOpResult>("git_fetch", { projectId }),
  gitPull: (projectId: string) => invoke<GitOpResult>("git_pull", { projectId }),
  gitPush: (projectId: string) => invoke<GitOpResult>("git_push", { projectId }),
  gitCreateBranch: (projectId: string, name: string) => invoke<GitOpResult>("git_create_branch", { projectId, name }),
  gitSwitchBranch: (projectId: string, name: string) => invoke<GitOpResult>("git_switch_branch", { projectId, name }),
  gitDeleteBranch: (projectId: string, name: string) => invoke<GitOpResult>("git_delete_branch", { projectId, name }),
  gitStashSave: (projectId: string, message?: string) => invoke<GitOpResult>("git_stash_save", { projectId, message }),
  gitStashPop: (projectId: string, index: number) => invoke<GitOpResult>("git_stash_pop", { projectId, index }),
  gitStashDrop: (projectId: string, index: number) => invoke<GitOpResult>("git_stash_drop", { projectId, index }),
  gitDiscard: (projectId: string, file: string, untracked: boolean) => invoke<GitOpResult>("git_discard", { projectId, file, untracked }),
  gitDiscardAll: (projectId: string) => invoke<GitOpResult>("git_discard_all", { projectId }),
  gitInit: (projectId: string) => invoke<GitOpResult>("git_init", { projectId }),
```

- [ ] **Step 3: Typecheck**

Run: `cd ~/Workspace/personal/helm-windows && npx tsc --noEmit`
Expected: No errors. (If the project uses a different typecheck script, check `package.json` `scripts` — likely `npm run build` runs `tsc && vite build`.)

- [ ] **Step 4: Commit**

```bash
cd ~/Workspace/personal/helm-windows
git add src/api.ts
git commit -m "feat(git): add source-control types + api methods

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 4: React SourceControlPanel + wire-in

**Files:**
- Create: `src/components/SourceControlPanel.tsx`
- Modify: `src/components/ProjectDetail.tsx`
- Delete: `src/components/DiffView.tsx`

- [ ] **Step 1: Create the panel**

Create `src/components/SourceControlPanel.tsx`:

```tsx
import { useCallback, useEffect, useState } from "react";
import { api, GitStatus, GitBranch, GitCommit, GitStash, GitFileChange, GitOpResult } from "../api";
import { useHelm } from "../store";

function diffLineClass(line: string): string {
  if (line.startsWith("+") && !line.startsWith("+++")) return "text-green-300";
  if (line.startsWith("-") && !line.startsWith("---")) return "text-red-300";
  if (line.startsWith("@@")) return "text-cyan-300";
  if (line.startsWith("commit ") || line.startsWith("diff ") || line.startsWith("index ")) return "text-white/40";
  return "text-white/70";
}

type DiffTarget =
  | { kind: "file"; path: string; staged: boolean }
  | { kind: "commit"; sha: string }
  | null;

function glyphClass(code: string): string {
  const c = code.trim();
  if (c === "??" || c[0] === "A") return "text-green-300";
  if (c[0] === "D") return "text-red-300";
  return "text-amber-300";
}

export function SourceControlPanel({ projectId }: { projectId: string }) {
  const sessionByProject = useHelm((s) => s.sessionByProject);
  const [status, setStatus] = useState<GitStatus | null>(null);
  const [branches, setBranches] = useState<GitBranch[]>([]);
  const [commits, setCommits] = useState<GitCommit[]>([]);
  const [stashes, setStashes] = useState<GitStash[]>([]);
  const [target, setTarget] = useState<DiffTarget>(null);
  const [diff, setDiff] = useState("");
  const [message, setMessage] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  const hasLive = !!sessionByProject[projectId];

  const reload = useCallback(async () => {
    const [s, b, c, st] = await Promise.all([
      api.gitStatus(projectId), api.gitBranches(projectId),
      api.gitLog(projectId), api.gitStashes(projectId),
    ]);
    setStatus(s); setBranches(b); setCommits(c); setStashes(st);
  }, [projectId]);

  useEffect(() => { reload(); }, [reload]);

  useEffect(() => {
    if (!target) { setDiff(""); return; }
    if (target.kind === "file") api.gitDiff(projectId, target.path, target.staged).then(setDiff);
    else api.gitCommitDiff(projectId, target.sha).then(setDiff);
  }, [target, projectId]);

  const run = useCallback(async (op: () => Promise<GitOpResult>): Promise<GitOpResult | null> => {
    if (busy) return null;
    setBusy(true); setError(null);
    let res: GitOpResult | null = null;
    try { res = await op(); if (!res.ok) setError(res.stderr || "Git command failed"); }
    catch (e) { setError(String(e)); }
    await reload(); setBusy(false);
    return res;
  }, [busy, reload]);

  if (status && !status.is_repository) {
    return (
      <div className="h-full flex flex-col items-center justify-center gap-3 text-white/50 text-sm">
        <div>This project is not a git repository.</div>
        <button className="bg-accent text-white px-3 py-1.5 rounded text-sm"
          onClick={() => run(() => api.gitInit(projectId))}>Initialize repository</button>
        {error && <div className="text-red-300 text-xs">{error}</div>}
      </div>
    );
  }

  const staged = (status?.changes ?? []).filter((c) => c.staged);
  const unstaged = (status?.changes ?? []).filter((c) => !c.staged);

  const fileRow = (c: GitFileChange, isStaged: boolean) => (
    <div key={(isStaged ? "s:" : "u:") + c.path}
      className={`flex items-center gap-2 px-2 py-1 rounded ${
        target?.kind === "file" && target.path === c.path && target.staged === isStaged ? "bg-white/10" : "hover:bg-white/5"}`}>
      <span className={`font-mono text-xs w-5 ${glyphClass(c.status_code)}`}>{c.status_code.trim() || "•"}</span>
      <button className="flex-1 text-left text-xs truncate"
        onClick={() => setTarget({ kind: "file", path: c.path, staged: isStaged })}>{c.path}</button>
      {isStaged ? (
        <button className="text-xs px-1 hover:text-white" title="Unstage"
          onClick={() => run(() => api.gitUnstage(projectId, c.path))}>−</button>
      ) : (
        <>
          <button className="text-xs px-1 hover:text-white" title="Stage"
            onClick={() => run(() => api.gitStage(projectId, c.path))}>＋</button>
          <button className="text-xs px-1 text-red-300 hover:text-red-200" title="Discard"
            onClick={() => { if (confirm(`Discard changes to ${c.path}? This cannot be undone.`))
              run(() => api.gitDiscard(projectId, c.path, c.status_code.trim() === "??")); }}>↺</button>
        </>
      )}
    </div>
  );

  const section = (title: string, list: GitFileChange[], isStaged: boolean) =>
    list.length > 0 && (
      <div className="mb-3">
        <div className="flex items-center gap-2 mb-1">
          <span className="text-xs uppercase tracking-wide text-white/50 flex-1">{title} ({list.length})</span>
          <button className="text-xs accent hover:opacity-80"
            onClick={() => run(() => isStaged ? api.gitUnstageAll(projectId) : api.gitStageAll(projectId))}>
            {isStaged ? "Unstage all" : "Stage all"}</button>
          {!isStaged && (
            <button className="text-xs text-red-300 hover:text-red-200"
              onClick={() => { if (confirm("Discard ALL tracked changes? Untracked files are kept. This cannot be undone."))
                run(() => api.gitDiscardAll(projectId)); }}>Discard all</button>
          )}
        </div>
        {list.map((c) => fileRow(c, isStaged))}
      </div>
    );

  return (
    <div className="flex flex-col h-full">
      {/* Branch bar */}
      <div className="flex items-center gap-2 px-3 py-2 border-b border-white/10 flex-wrap">
        <select className="bg-white/5 rounded px-2 py-1 text-sm"
          value={status?.branch ?? ""}
          onChange={(e) => { if (e.target.value && e.target.value !== status?.branch) run(() => api.gitSwitchBranch(projectId, e.target.value)); }}>
          {branches.map((b) => <option key={b.name} value={b.name}>{b.name}</option>)}
          {!branches.length && <option value="">{status?.branch ?? "—"}</option>}
        </select>
        {status && (status.ahead > 0 || status.behind > 0) &&
          <span className="text-xs text-white/50">↑{status.ahead} ↓{status.behind}</span>}
        <div className="flex-1" />
        {busy && <span className="text-xs text-white/40">…</span>}
        <button className="text-xs px-2 py-1 rounded hover:bg-white/5" onClick={() => run(() => api.gitFetch(projectId))}>Fetch</button>
        <button className="text-xs px-2 py-1 rounded hover:bg-white/5" onClick={() => run(() => api.gitPull(projectId))}>Pull</button>
        <button className="text-xs px-2 py-1 rounded hover:bg-white/5" onClick={() => run(() => api.gitPush(projectId))}>Push</button>
        <button className="text-xs px-2 py-1 rounded hover:bg-white/5"
          onClick={() => { if ((status?.changes ?? []).length) run(() => api.gitStashSave(projectId)); }}>Stash</button>
        <button className="text-xs px-2 py-1 rounded hover:bg-white/5"
          onClick={() => { const n = prompt("New branch name"); if (n && n.trim()) run(() => api.gitCreateBranch(projectId, n.trim())); }}>New branch</button>
        <button className="text-xs px-2 py-1 rounded text-red-300 hover:bg-white/5"
          onClick={() => { const n = prompt("Delete which branch?"); if (n && n.trim() && confirm(`Delete branch ${n.trim()}?`)) run(() => api.gitDeleteBranch(projectId, n.trim())); }}>Delete branch</button>
      </div>

      {error && <div className="px-3 py-1 text-xs text-red-300 border-b border-white/10">{error}</div>}

      <div className="flex flex-1 min-h-0">
        {/* Left column */}
        <div className="w-80 border-r border-white/10 overflow-y-auto p-2">
          {section("Staged", staged, true)}
          {section("Changes", unstaged, false)}

          {/* Commit box */}
          <div className="mt-2">
            {hasLive && <div className="text-xs text-amber-300 mb-1">⚠ A session is live in this project — changes may be mid-edit.</div>}
            <textarea className="w-full bg-white/5 rounded p-2 text-sm min-h-[64px]"
              placeholder="Commit message" value={message} onChange={(e) => setMessage(e.target.value)} />
            <div className="flex justify-end mt-1">
              <button className="bg-accent text-white px-3 py-1 rounded text-sm disabled:opacity-50"
                disabled={!status?.changes.some((c) => c.staged) || !message.trim() || busy}
                onClick={async () => { const r = await run(() => api.gitCommit(projectId, message.trim())); if (r && r.ok) setMessage(""); }}>
                Commit</button>
            </div>
          </div>

          {/* History */}
          <div className="mt-4">
            <div className="text-xs uppercase tracking-wide text-white/50 mb-1">Recent commits</div>
            {commits.map((c) => (
              <button key={c.sha} className="block w-full text-left px-2 py-1 rounded hover:bg-white/5"
                onClick={() => setTarget({ kind: "commit", sha: c.sha })}>
                <div className="text-xs truncate">{c.subject}</div>
                <div className="text-[10px] text-white/40">{c.short_sha} · {c.author} · {c.date}</div>
              </button>
            ))}
            {!commits.length && <div className="text-xs text-white/40">No commits.</div>}
          </div>

          {/* Stashes */}
          <div className="mt-4">
            <div className="text-xs uppercase tracking-wide text-white/50 mb-1">Stashes</div>
            {stashes.map((s) => (
              <div key={s.index} className="flex items-center gap-2 px-2 py-1">
                <span className="flex-1 text-xs truncate">{s.message}</span>
                <button className="text-xs accent" onClick={() => run(() => api.gitStashPop(projectId, s.index))}>Pop</button>
                <button className="text-xs text-red-300" onClick={() => { if (confirm("Drop this stash?")) run(() => api.gitStashDrop(projectId, s.index)); }}>Drop</button>
              </div>
            ))}
            {!stashes.length && <div className="text-xs text-white/40">No stashes.</div>}
          </div>
        </div>

        {/* Diff pane */}
        <pre className="flex-1 overflow-auto p-3 text-xs leading-relaxed">
          {target
            ? diff.split("\n").map((l, i) => <div key={i} className={diffLineClass(l)}>{l || " "}</div>)
            : <div className="text-white/40">Select a file or commit to view its diff.</div>}
        </pre>
      </div>
    </div>
  );
}
```

> **Zustand selector note:** the panel reads `useHelm((s) => s.sessionByProject)`. Confirm `sessionByProject` is the store field that maps `projectId → sessionId` (the Explore confirmed it exists). If the selector form isn't used elsewhere, `const { sessionByProject } = useHelm();` also works.

- [ ] **Step 2: Wire into ProjectDetail.tsx**

In `src/components/ProjectDetail.tsx`:
1. Add the import: `import { SourceControlPanel } from "./SourceControlPanel";`
2. Remove the `DiffView` import.
3. Change the diffs tab render from `{tab === "diffs" && <DiffView projectId={projectId} />}` to `{tab === "diffs" && <SourceControlPanel projectId={projectId} />}`.
4. Make the tab button read "Source Control" instead of the auto-capitalized "Diffs" — in the `tabs.map((t) => …)` button, change the label from `{t}` to `{t === "diffs" ? "Source Control" : t}` (the existing `capitalize` class leaves "Source Control" intact and still capitalizes the other keys).

(The tab key stays `"diffs"` to avoid touching the `Tab` type and tabs array; only the rendered component and its label change. This matches the macOS "Source Control" rename from Plan 2.)

- [ ] **Step 3: Delete the superseded DiffView**

```bash
cd ~/Workspace/personal/helm-windows
rm src/components/DiffView.tsx
```

- [ ] **Step 4: Typecheck + build the whole app**

Run: `cd ~/Workspace/personal/helm-windows && npx tsc --noEmit && cargo build`
Expected: No TS errors (DiffView fully removed, no dangling import); Rust builds. (If a different frontend build script exists, also run it.)

- [ ] **Step 5: Manual smoke test** (run the app — `npm run tauri dev` or the project's dev script)

Verify by hand (the React UI has no test harness):
- The **diffs** tab now shows the Source Control panel: branch select, staged/unstaged changes, commit box, history, stashes.
- Stage/unstage/discard a file; selecting a file shows its diff; selecting a commit shows the commit diff.
- Commit (enabled only with something staged) clears the changes.
- Fetch/Pull/Push run; errors surface in the red error bar.
- Branch select switches; New/Delete branch prompt and work. Stash saves; Pop/Drop work.
- A non-repo project shows **Initialize repository**.
- With a running session in the project, the amber live-session note shows above the commit box.
- A WSL-resident project still works (the engine routes through WSL).

- [ ] **Step 6: Commit**

```bash
cd ~/Workspace/personal/helm-windows
git add src/components/SourceControlPanel.tsx src/components/ProjectDetail.tsx
git rm src/components/DiffView.tsx
git commit -m "feat(git): add React Source Control panel; retire DiffView

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Self-Review

**Spec coverage (Windows-native slice):** `commit_diff` engine mirror (Task 1); Tauri commands for every op + registration (Task 2); typed `api.ts` contract (Task 3); a React panel with branch bar (switch/new/delete + fetch/pull/push + stash), staged/unstaged changes with per-file diff/stage/unstage/discard + stage-all/unstage-all/discard-all, commit box gated on staged content + live-session warning, history (tap → commit diff), stashes (pop/drop), diff pane, and `git init` (Task 4). Mirrors the macOS native panel (Plan 2).

**Wire contract:** the Rust structs serialize snake_case (serde default); `api.ts` types use snake_case fields (`status_code`, `is_current`, `short_sha`) — consistent with Plan 1's contract and the existing `GitStatus`/`GitFileChange` types.

**Placeholder scan:** none — complete code/commands throughout. The two "confirm the script/selector" notes (Task 3 Step 3, Task 4 Step 1) point at real, existing conventions.

**Type consistency:** `commit_diff` (Task 1) is called by `git_commit_diff` (Task 2), exposed as `gitCommitDiff` (Task 3), used by the panel (Task 4). `GitOpResult`/`GitCommit`/`GitBranch`/`GitStash` types (Task 3) match the Rust structs and are consumed by the panel.

**Deliberate scope limits (not defects):**
- No AI-draft commit button (Plan 6).
- Tauri commands return `GitOpResult`/lists directly (not `Result<_, String>`); failures are carried in `GitOpResult.ok/stderr`, matching the engine and the macOS surfaces. Unknown-project returns `ok:false`.
- Destructive confirmations and branch create/delete use `window.confirm`/`window.prompt` (desktop-simple), mirroring the PWA. No argv-injection guard is added here because these commands take input from the local app UI (the user themselves), not an untrusted network boundary — unlike the PWA routes in Plan 3. (If desired later, the `GitArg`-style guard could be ported to Rust.)
- The tab key stays `"diffs"`; the rendered component and its display label ("Source Control") change.
