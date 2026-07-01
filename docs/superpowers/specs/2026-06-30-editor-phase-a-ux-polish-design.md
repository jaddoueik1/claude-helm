# Editor Enhancements — Phase A: UX & Polish — Design

> **Status:** Approved design (brainstorm complete).
>
> **Context:** First of four phases of editor enhancements, agreed order **A → B → C → D**:
> - **A — UX & polish** (this spec): client-side editor improvements + one native-host fix.
> - **B — Navigation & file ops:** quick-open ⌘P, project-wide search ⌘⇧F, format-on-save, trash-delete, image/binary preview, read-only large files. *(Each adds a backend file-op.)*
> - **C — Claude-session-aware:** live file-watch sync, inline git gutter, "open in editor" from Source Control.
> - **D — LSP:** real cross-file IntelliSense via language servers (`rust-analyzer`/`pyright`/`gopls`) over `monaco-languageclient`.
>
> Platform note: governs the **Helm** apps (macOS `~/Workspace/personal/Helm` + Windows `~/Workspace/personal/helm-windows`). The checked-in Backbase/Android `CLAUDE.md` does not apply.

## Goal

Make the in-app editor pleasant for real use: working IntelliSense, a remembered workspace, no reload when you switch tabs, basic settings, and optional autosave — **without adding any backend file-operation** (Phase A is purely client-side plus one native-host change).

## Scope

Five items. **#1, #2, #4, #5 live entirely in the shared editor web app** (`src-tauri/remote-assets/editor.html` on Windows + the byte-identical `EditorWebApp.html` Swift string on macOS). **#3 is native-host-only.** No engine, route, scheme-handler, or Tauri-protocol changes.

Explicitly **out of Phase A** (moved to B because they need a new backend op): image/binary preview (needs raw bytes; `read` currently refuses binary) and read-only viewing of files over the 2 MiB cap.

---

## #1 — Monaco language workers (configuration, not plumbing)

The `/vs/` cache already serves Monaco's language workers (the worker URL was made origin-independent in the editor's macOS-hosts work), so this is configuration:

- Enable **completions, hover, signature help, and document formatting** for the languages Monaco bundles workers for: TypeScript/JavaScript, JSON, CSS/SCSS/LESS, HTML.
- **Suppress whole-project *semantic* diagnostics.** Without loading the project's `node_modules`/`tsconfig`, the TS worker would flag false errors ("cannot find module 'react'", unresolved types). Set `typescriptDefaults`/`javascriptDefaults` `diagnosticsOptions` to `noSemanticValidation: true, noSyntaxValidation: false` — so the editor gives real autocomplete + hover + *syntax* validation, but no noisy red squiggles it can't compute accurately.
- Give each open model a **file-path URI** (`monaco.Uri.file('/' + path)`) so the TS worker resolves symbols across the files you have open. Models are created once per path and **disposed on tab close** (avoids the duplicate-URI error that the v1 editor sidestepped by using language strings).
- JSON: keep default syntax validation on. CSS/HTML: Monaco defaults.

## #2 — Persist & restore open tabs + cursor

Per-project workspace memory in `localStorage`:

- **Key:** `helm.editor.tabs.<projectId>`. **Value:** `{ openPaths: string[], activePath: string|null, cursorByPath: { [path]: { lineNumber, column } } }`.
- **Save** (debounced ~300 ms) whenever tabs open/close/reorder, the active tab changes, or the cursor moves.
- **Restore on load:** reopen `openPaths` (each via the existing `read`; **silently skip** any that no longer exist or are binary/too-large), restore `activePath`, and set each editor's cursor from `cursorByPath`.
- Within a running session, #3 keeps everything live; this layer covers **app restart / cold start**. Unsaved buffer contents are *not* persisted to `localStorage` (kept alive by #3 within a session; lost on restart — acceptable).

## #3 — Native-host: keep the editor mounted across tab switches

**Approach: lazy-create, then keep mounted (hidden when inactive).** The editor host is not created until the Editor tab is first opened; thereafter it stays mounted and is merely hidden when another detail tab is active — so switching away and back never reloads Monaco, and open tabs + unsaved edits survive the session. No eager Monaco load (nothing happens until first open).

- **macOS** (`Sources/Helm/Views/ProjectDetailView.swift` + `EditorTabView.swift`): once the Editor tab has been opened for a project, keep `EditorTabView` (the `WKWebView` host) in the view tree, shown only when `detailTab == .editor` and hidden otherwise — mirroring the terminal panes' existing stay-alive pattern (kept in the hierarchy, toggled visible). Keyed `.id(project.id)` so a different project still gets a fresh host.
- **Windows** (`src/components/ProjectDetail.tsx`): render the `<iframe>` once the Editor tab is first selected, then keep it mounted with `display: none` when the editor tab isn't active (instead of the current conditional unmount).
- **PWAs:** unaffected — they navigate full-page to `/editor`, so they never had a reload-on-switch problem. They get #1/#2/#4/#5 for free via the shared editor app.

## #4 — Editor settings

A small **gear menu** in the editor toolbar with: **word-wrap** (off/on), **minimap** (off/on), **font size** (number), **theme** (`vs-dark` / `vs` / `hc-black`). Applied live via `editor.updateOptions({...})` and `monaco.editor.setTheme(...)`, persisted **globally** at `helm.editor.settings` in `localStorage`, and re-applied on load. **Defaults:** wrap off, minimap off, 13 px, `vs-dark`. Out-of-range values are clamped on read.

## #5 — Opt-in autosave

A settings toggle, **default off**. When **on**, a per-tab debounce (~1 s after edits stop) saves the edited tab through the existing `write` path — so the live-session warning and the mtime-conflict guard still apply. Off by default because Helm runs live Claude sessions editing the same files, and on-by-default autosave would risk clobbering them. The toggle persists with the other settings.

---

## Architecture & data flow

The shared editor app keeps three small `localStorage` records — global settings, and per-project tab state — read on load and written (debounced) on change; Monaco options/theme are applied from settings on load and on change. The native hosts change only *when* their web view is mounted (lazy + kept alive), not what it loads. Nothing crosses the network differently; no backend op is added.

## Error handling

- Restoring a tab whose file was deleted / is now binary / too large → skip it silently.
- Corrupt or oversized `localStorage` JSON → ignore and reset that record to defaults.
- Settings values out of range → clamp (font size bounded, unknown theme → `vs-dark`).
- Autosave failure → surfaces through the existing save-error path (no silent data loss).

## Testing

No new backend op, so no engine tests. The editor app has no JS harness (consistent with the v1 editor): the changes are **build-verified** (`cargo build` for the embedded `editor.html`; `swift build` for the embedded string and the native-host changes; `npx tsc --noEmit` for `ProjectDetail.tsx`) plus a **manual smoke test** per surface. The two editor-app copies are kept byte-identical (diff check, as in the editor plans).

## Plan decomposition

Two plans, executed subagent-driven (fresh implementer + spec review + code-quality review), like the rest of the editor:

1. **Editor-app enhancements** — #1 language-worker config, #4 settings menu, #5 autosave, #2 persist/restore tabs+cursor: all in the shared `editor.html`, mirrored byte-identical into `EditorWebApp.swift`. Verified by `cargo build` + `swift build` + the identity diff + manual smoke.
2. **Native-host keep-mounted** — #3 on macOS (`ProjectDetailView`/`EditorTabView`) and Windows (`ProjectDetail.tsx`). Verified by `swift build` + `tsc` + manual smoke.

## Non-goals (Phase A)

- No new backend file-operation (that's Phase B onward).
- No image/binary preview or large-file viewing (Phase B).
- No real semantic/cross-project diagnostics (that's Phase D / LSP) — Phase A deliberately *suppresses* semantic diagnostics to avoid false errors.
- No collaborative editing.
