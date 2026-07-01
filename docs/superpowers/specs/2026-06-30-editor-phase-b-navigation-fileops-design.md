# Editor Enhancements — Phase B: Navigation & File Ops — Design

> **Status:** Approved design (brainstorm complete).
>
> **Context:** Second of four editor-enhancement phases (order **A → B → C → D**). Phase A (UX & polish) is done.
> - **B (this spec):** quick-open, project-wide search, format, trash-delete, image/binary preview, large-file read-only — each adds a sandboxed file-op across all four surfaces.
> - **C:** Claude-session-aware (live file-watch sync, inline git gutter, "open in editor" from Source Control).
> - **D:** LSP (real cross-file IntelliSense via language servers).
>
> Platform note: governs the **Helm** apps (macOS `~/Workspace/personal/Helm` + Windows `~/Workspace/personal/helm-windows`). The checked-in Backbase/Android `CLAUDE.md` does not apply.

## Goal

Make the editor usable for navigating and acting on a whole project — fuzzy file open, project-wide search, format, recoverable delete, image preview, and viewing files too large to edit — by adding a set of sandboxed file operations and surfacing them in the shared editor UI.

## Scope & decisions

Six features. Each adds (or modifies) a **file-engine op** (Swift `FileService` + Rust `file_service`), wires it through the **four surfaces** (HTTP routes on both servers + the macOS `WKURLSchemeHandler` + the Tauri custom protocol), and surfaces it in the shared `editor.html` (mirrored byte-identical to the macOS `EditorWebApp.swift`).

Locked decisions:
- **Format:** a "Format Document" command **plus** an opt-in "format on save" toggle.
- **Delete:** move to OS trash where possible; fall back to confirmed hard-delete for WSL-resident files.
- **Search / quick-open backend:** use the best available tool (`git ls-files` / `ripgrep` / `git grep`), falling back to a bounded built-in walk/grep.

---

## The six features

### 1. Quick-open (⌘P)
**Engine `list_all(root, runtime) -> { paths: string[], truncated: bool }`** — a flat list of project-relative file paths. `git ls-files` when the root is a git repo (fast, `.gitignore`-aware); otherwise a bounded recursive walk excluding `.git`, `node_modules`, `target`, `build`, `dist`, `.build`, capped at **20 000** paths (`truncated:true` when hit). Runtime-routed for WSL.
**UI:** ⌘P opens a fuzzy-filter overlay over a once-fetched (cached) path list; Enter/click opens the file. A "showing first 20 000" note when truncated.

### 2. Project-wide search (⌘⇧F)
**Engine `search(root, query, { regex, caseInsensitive }, runtime) -> { matches: [{path, line, text}], truncated: bool }`** — first available of `ripgrep` → `git grep` → bounded built-in grep, skipping binary files, capped at **1000** matches. Default **fixed-strings** (literal); `regex` is an explicit opt-in. The query is passed as a pattern argument (`-e`), never a flag.
**UI:** ⌘⇧F opens a search panel; results grouped by file; clicking a match opens the file and reveals the line. A case-insensitive toggle; a "first 1000 matches" note when truncated.

### 3. Format (command + opt-in on-save)
**Engine `format(root, rel, content, runtime) -> { ok, formatted, stderr }`** — runs the language's formatter on **stdin → stdout** and returns the formatted text. Formatter is chosen from a built-in **extension → formatter allowlist** (e.g. `prettier --stdin-filepath`, `black -`, `rustfmt`, `gofmt`, `clang-format`), availability-checked; runtime-routed. The file **content is read from stdin**, not from disk; where a formatter needs the filename for config/parser inference (e.g. prettier's `--stdin-filepath`), the **sandbox-validated** path is passed as that hint only. `ok:false` (with `stderr`) if no formatter is available or the formatter errors — the caller keeps the original text.
**UI:** a "Format Document" command/button applies the formatted text to the live Monaco model (preserving undo, not touching disk). A settings **"format on save"** toggle runs format before the `write`; a missing formatter lets the save proceed with a one-time notice (never a blocked save); a formatter error keeps the original and shows the error.

### 4. Image/binary preview
**Engine `read_bytes(root, rel, runtime) -> { ok, base64, mime, too_large, stderr }`** — the raw file bytes base64-encoded, with the MIME guessed from the extension, capped at **10 MB** (`too_large:true` over cap). Runtime-routed.
**UI:** when `read` reports a binary file whose extension is an image (`png/jpg/jpeg/gif/webp/svg/bmp/ico`), the editor fetches `read_bytes` and shows `<img src="data:<mime>;base64,…">`; other binaries keep the current "binary file" notice.

### 5. Large-file read-only
**Engine `read` extended** — files between the 2 MiB edit cap and a **10 MB** view cap return their content with `read_only:true`; over 10 MB still `too_large:true`. (New field `read_only` on `FileReadResult`, default false.)
**UI:** a `read_only` file opens in a Monaco model marked read-only (view/scroll/find work; edit/save are disabled, with a "read-only (file exceeds edit limit)" tab hint).

### 6. Trash delete
**Engine `delete` modified** — move the target to the OS trash where possible: macOS `FileManager.trashItem`; Windows native via the `trash` Rust crate (Recycle Bin). WSL-resident files fall back to the existing hard `rm -rf` (no recycle bin in WSL). The path sandbox is unchanged.
**UI:** the confirm copy adjusts — "Move *name* to Trash?" on the trash path, "Delete *name* permanently? This cannot be undone." on the WSL hard-delete path. (The UI learns which from a `trashed` flag on the op result.)

---

## Architecture & data flow

Each op is a pure function on the shared engine (path-sandboxed, runtime-routed), exposed identically on all four transports: the HTTP `/api/file/*` routes (both servers, token-gated, `stderr`-sanitized), the macOS scheme handler, and the Tauri protocol — a mechanical mirror of the existing file ops. The editor calls them through its existing `api()`/`fileOp()` helpers and renders the results. No new persistent state beyond the existing settings record (which gains `formatOnSave`).

## Security

These ops are reachable over the network when Remote is enabled, so:
- **Query injection:** the search query is passed via `-e <query>` (a leading `-` can't become a flag) with `--` before the path, fixed-strings by default (no regex/ReDoS unless opted in).
- **No shell, argv-validated:** every external tool runs via an argv array with `--` terminators; all path args go through the existing path sandbox (contained to the project root) + `is_safe_arg`; WSL routing reuses the `git()` pattern.
- **Formatter allowlist:** only known formatter binaries are run, chosen from the built-in extension map; project config never names the binary. Format feeds the buffer via **stdin** (the formatter doesn't read the file from disk); any filename hint (e.g. `--stdin-filepath`) is the sandbox-validated path.
- **Caps surfaced:** `list_all` (20k), `search` (1000), `read_bytes`/large-file (10 MB) are bounded and truncation is reported to the UI — never a silent "complete".
- Trash uses OS APIs (no shell). Token gating + `stderr` sanitization on the routes are unchanged.

## Error handling

- Missing `rg`/`git` → automatic fallback to the built-in path; never an error.
- Format: no formatter → notice, file unchanged; formatter error → keep original + show error; format-on-save with no formatter → save proceeds with a one-time notice.
- `read_bytes` / large file over cap → refuse with a clear message.
- Trash failure → fall back to a confirmed hard-delete.
- Empty results / empty file list → clean empty states with the cap note.

## Testing

Testable engine paths get **TDD** (Swift + Rust): the built-in `list_all` walk (excludes + cap), the built-in `search` grep, `read`'s large-file/read-only boundary, `read_bytes` size/guard, and the unchanged path sandbox. Environment-dependent paths (`ripgrep`/`git`/formatters/`trash`/WSL) are **build-verified by analogy + manual smoke** (consistent with the existing WSL routing). Routes/handler/protocol: build-verified. Editor UI: build + manual smoke. The two editor-app copies stay byte-identical (diff check).

## Plan decomposition

Four plans, subagent-driven (fresh implementer + spec review + code-quality review):
1. **Engine ops** — `list_all`, `search`, `format`, `read_bytes`, `read`→read-only boundary, `delete`→trash (Swift + Rust; TDD on the testable paths).
2. **Backend wiring** — the new ops through both HTTP servers' routes + the macOS scheme handler + the Tauri protocol (mechanical mirror; argv-safety + sandbox at the boundary).
3. **Editor UI — navigation** — quick-open ⌘P + project-wide search ⌘⇧F (shared `editor.html`).
4. **Editor UI — files** — format (command + on-save toggle) + image preview + large-file read-only + the trash confirm copy (shared `editor.html`).

## Non-goals (Phase B)

- No real semantic/type analysis (that's Phase D/LSP); search is text, not symbol-aware.
- No multi-root / workspace search beyond the single project root.
- No formatter configuration UI (the formatter and its project config are auto-detected; format honors the project's own config files where the formatter reads them).
- No incremental/streaming search results (one capped batch).
- No live file-watch (that's Phase C).
