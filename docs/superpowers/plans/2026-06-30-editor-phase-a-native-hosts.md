# Editor Phase A — Plan 2: Native-Host Keep-Mounted

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Stop the native macOS `WKWebView` / Windows iframe editor from rebuilding (and losing your open tabs + unsaved edits) when you switch away from the Editor tab and back.

**Architecture:** Lazy-create, then keep mounted. The editor host is not created until the Editor tab is first opened for a project; thereafter it stays in the view tree and is merely *hidden* when another detail tab is active — never unmounted, so Monaco never reloads. macOS: a `ZStack` in `ProjectDetailView` with an `editorOpened` flag (mirrors the terminal panes' stay-alive pattern). Windows: render the iframe once opened, then toggle `display` instead of conditional unmount.

**Tech Stack:** Swift/SwiftUI (`ProjectDetailView`/`EditorTabView`), React/TS (`ProjectDetail.tsx`). Verified by `swift build` + `npx tsc --noEmit` + a manual in-app smoke test. No backend / editor-app changes.

**Plan scope note:** Phase A **Plan 2 of 2** (spec: `docs/superpowers/specs/2026-06-30-editor-phase-a-ux-polish-design.md`). The PWAs navigate full-page to `/editor`, so they never had a reload-on-switch problem and are untouched. Within a running session this keeps everything live; the per-project `localStorage` persistence from Plan 1 covers app restart.

---

## Task 1: macOS — keep the editor `WKWebView` mounted across detail-tab switches

**Files:**
- Modify: `Helm/Sources/Helm/Views/ProjectDetailView.swift`

The current `content` renders `EditorTabView` only in the `.editor` case, so leaving and returning unmounts/reloads it. Restructure to a `ZStack`: the non-editor tabs switch normally; the editor is created on first open and kept mounted (hidden when inactive).

- [ ] **Step 1: Add the `editorOpened` state**

In `struct ProjectDetailView`, next to the existing `@State private var showNewSession = false`, add:

```swift
    @State private var editorOpened = false
```

- [ ] **Step 2: Replace the `content` computed property**

Replace the whole `content` property:

```swift
    @ViewBuilder
    private var content: some View {
        switch app.detailTab {
        case .session:
            SessionSplitView(project: project)
        case .diffs:
            SourceControlView(project: project)
        case .history:
            HistoryView(project: project) { sessionID in
                app.openSession(projectID: project.id, sessionID: sessionID)
            }
        case .editor:
            EditorTabView(project: project, isLive: !app.sessions.runningSessions(forProject: project.id).filter { $0.state == .running }.isEmpty)
                .id(project.id)
        }
    }
```

with:

```swift
    @ViewBuilder
    private var content: some View {
        ZStack {
            // Non-editor tabs switch normally; the editor draws in the overlay below.
            switch app.detailTab {
            case .session:
                SessionSplitView(project: project)
            case .diffs:
                SourceControlView(project: project)
            case .history:
                HistoryView(project: project) { sessionID in
                    app.openSession(projectID: project.id, sessionID: sessionID)
                }
            case .editor:
                Color.clear
            }
            // The editor is created the first time its tab is opened, then kept mounted
            // (hidden when another tab is active) so switching away never reloads Monaco.
            if editorOpened || app.detailTab == .editor {
                EditorTabView(project: project, isLive: !app.sessions.runningSessions(forProject: project.id).filter { $0.state == .running }.isEmpty)
                    .id(project.id)
                    .opacity(app.detailTab == .editor ? 1 : 0)
                    .allowsHitTesting(app.detailTab == .editor)
            }
        }
        .onChange(of: app.detailTab) { _, t in if t == .editor { editorOpened = true } }
        .onChange(of: project.id) { _, _ in editorOpened = false }
    }
```

(The opacity-0 / `allowsHitTesting(false)` editor is transparent to events when hidden, so the active tab below receives clicks/scroll — the same pattern the terminal panes use. `.id(project.id)` gives a fresh host per project; `onChange(of: project.id)` resets the flag so a newly-selected project lazily re-creates its editor on first open.)

- [ ] **Step 3: Build**

Run: `cd ~/Workspace/personal/Helm && swift build`
Expected: Build succeeds.

- [ ] **Step 4: Commit**

```bash
cd ~/Workspace/personal/Helm
git add Sources/Helm/Views/ProjectDetailView.swift
git commit -m "feat(editor): keep the macOS editor WKWebView mounted across tab switches

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 2: Windows — keep the editor iframe mounted across tab switches

**Files:**
- Modify: `helm-windows/src/components/ProjectDetail.tsx`

The current render unmounts the iframe (`{tab === "editor" && <iframe .../>}`), reloading it on every switch. Render it once opened and toggle `display` instead.

- [ ] **Step 1: Add the `editorOpened` state + effects**

In the `ProjectDetail` component, add a state flag and two effects (place the `useState` with the other hooks, and the effects near the top of the component body). If `useState`/`useEffect` aren't already imported from `react`, add them.

```tsx
  const [editorOpened, setEditorOpened] = useState(false);
  useEffect(() => { if (tab === "editor") setEditorOpened(true); }, [tab]);
  useEffect(() => { setEditorOpened(false); }, [projectId]);
```

- [ ] **Step 2: Replace the editor render branch**

Replace the editor tab render line:

```tsx
      {tab === "editor" && (
        <iframe
          title="editor"
          src={`${editorOrigin()}/editor?projectId=${encodeURIComponent(projectId)}`}
          style={{ flex: 1, width: "100%", height: "100%", border: "none" }}
        />
      )}
```

with (render once opened, hide via `display` when another tab is active):

```tsx
      {editorOpened && (
        <iframe
          title="editor"
          src={`${editorOrigin()}/editor?projectId=${encodeURIComponent(projectId)}`}
          style={{ flex: 1, width: "100%", height: "100%", border: "none", display: tab === "editor" ? "block" : "none" }}
        />
      )}
```

> Note: the iframe now coexists in the DOM with the other tabs' conditionally-rendered content; only one is visible at a time (`display: none` removes the iframe from layout when inactive). If the iframe doesn't fill the pane when `display: block` under your flex container, wrap it in a `<div style={{ flex: 1, minHeight: 0, display: tab === "editor" ? "flex" : "none" }}>` and give the iframe `style={{ flex: 1, width: "100%", border: "none" }}` instead — match how the sibling panels (e.g. `SourceControlPanel`) fill.

- [ ] **Step 3: Typecheck + build**

Run: `cd ~/Workspace/personal/helm-windows && npx tsc --noEmit && cargo build`
Expected: No TS errors; build succeeds.

- [ ] **Step 4: Commit**

```bash
cd ~/Workspace/personal/helm-windows
git add src/components/ProjectDetail.tsx
git commit -m "feat(editor): keep the Windows editor iframe mounted across tab switches

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Manual smoke test (the user runs — needs the running apps)

On both native apps:
- Open a project's **Editor** tab, open a couple of files, and **edit one without saving**.
- Switch to another tab (Session / Source Control), then back to **Editor** → the same tabs are still open, the **unsaved edit is still there**, and Monaco did **not** reload (no flash/reinit, cursor preserved).
- Switch to a **different project** and open its Editor → a fresh editor for that project (not the previous project's files).
- The non-editor tabs (Session terminal scroll, Source Control) behave normally — the hidden editor doesn't intercept their clicks/scroll.

---

## Self-Review

**Spec coverage:** #3 native-host keep-mounted — macOS (`ProjectDetailView` `ZStack` + `editorOpened`, lazy-create then hidden-when-inactive via opacity/hit-testing) and Windows (`ProjectDetail.tsx` render-once + `display` toggle). PWAs correctly untouched (no reload-on-switch problem). No editor-app or backend changes.

**Placeholder scan:** none — complete code. The Windows fill note offers a concrete fallback (`<div>` wrapper) tied to the existing sibling-panel pattern, not a vague "handle layout."

**Type consistency:** macOS reuses the exact `EditorTabView(project:isLive:)` + `.id(project.id)` call from Plan 4 (the `isLive` predicate matches `remoteStateJSON`); the new `editorOpened` `@State` + the two `onChange` handlers use the macOS-14 two-parameter `onChange(of:) { _, _ in }` signature. Windows reuses the existing `editorOrigin()` helper and `projectId` prop; `editorOpened` is a `useState<boolean>`.

**Deliberate limits:** within-session preservation only (app restart is covered by Plan 1's `localStorage` tab restore); the editor host stays in memory after first open for the project's lifetime (one web view per project — acceptable); lazy so nothing loads until the Editor tab is first opened.
