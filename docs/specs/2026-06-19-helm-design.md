# Helm — Design Spec

**Date:** 2026-06-19
**Platform:** macOS (SwiftUI, Swift 6) · non-sandboxed developer tool

## Purpose

A native macOS app to manage all of the user's projects from one place: organize
project directories into **spaces**, launch and auto-create **Claude Code sessions**
per project in an embedded terminal, and **review everything** — live conversation
and tool calls, git diffs, a cross-project dashboard, and session history with resume.

## Core decisions

- **Stack:** Native SwiftUI + AppKit. SwiftPM executable target plus a bundling
  script that produces `Helm.app`. SwiftTerm (1.13.0) provides the embedded PTY
  terminal. Builds and runs entirely from the command line.
- **Session model:** Each session is a real interactive `claude` process in an
  embedded terminal (SwiftTerm `LocalProcessTerminalView`).
- **Observer architecture:** The app never intercepts Claude's protocol. It observes
  the artifacts Claude already writes — the per-session JSONL transcripts under
  `~/.claude/projects/<encoded-path>/` (path `/`→`-` encoded) — to render the
  structured conversation view, dashboard status, and history. Git diffs come from
  shelling out to `git`.
- **Session identity:** When launching, the app generates a UUID and passes
  `claude --session-id <uuid>`, so it knows the transcript file immediately and can
  correlate the terminal with its transcript.
- **Non-sandboxed:** required to spawn `claude`/`git` and read arbitrary project
  directories plus `~/.claude`.

## Hierarchy

```
Space (e.g. "Freelance", "Personal")
└── Project (a directory, e.g. ~/Workspace/freelance/medryx)
    └── Session(s) (claude processes / transcripts)
```

- A **Space** is a named, ordered group of projects. Spaces are user-created.
- A **Project** is an added directory belonging to exactly one space.
- A **Session** is one `claude` run inside a project directory (live or historical).

## Modules (each independently testable)

| Module | Responsibility |
|---|---|
| `TranscriptPath` | Pure: project dir → `~/.claude/projects/<encoded>` folder. |
| `Space` / `Project` / model types | Codable domain model. |
| `WorkspaceStore` | Loads/saves spaces+projects to `~/Library/Application Support/Helm/workspace.json`. Add/remove/reorder spaces and projects. Flags missing dirs. |
| `ShellEnvironment` | Resolves the `claude` binary path + a usable PATH/env via a login shell (GUI apps don't inherit the shell PATH). Cached; overridable in Settings. |
| `SessionManager` | Builds launch commands (`--session-id`, `--model`, `--permission-mode`, optional prompt; `--resume <id>`). Tracks session records + alive/exited status. |
| `TranscriptParser` | Decodes JSONL lines into typed events (user/assistant/tool_use/tool_result/summary). Tolerant of unknown fields and partial trailing lines. |
| `TranscriptWatcher` | FSEvents-watches a project's transcript folder; emits updates for live conversation, history, and dashboard status. |
| `GitService` | Shells out to `git` (status/diff/branch/ahead-behind); parses into a diff model. |
| `AppState` | `@Observable` top-level state wiring the stores/services to the UI. |

### UI components
`SidebarView` (spaces → projects), `DashboardView` (all projects + status),
`ProjectDetailView` (tabs: Terminal · Conversation · Diffs · History),
`TerminalPane` (SwiftTerm), `ConversationView`, `DiffView`, `HistoryView`,
`NewSessionSheet`, `SettingsView`.

## Data flow

1. Add Space → Add Project (folder picker) into a space → persisted by `WorkspaceStore`.
2. New Session (optional initial prompt + model/permission-mode) → `SessionManager`
   generates UUID, `ShellEnvironment` provides binary+env → `TerminalPane` starts
   `claude --session-id … [prompt]` in a PTY at cwd = project dir.
3. Claude appends `<uuid>.jsonl` → `TranscriptWatcher` tails it → `ConversationView`
   and dashboard status update live.
4. Diffs tab → `GitService` runs `git diff` → `DiffView`.
5. History tab lists all transcripts for the project → select → read-only
   `ConversationView`; **Resume** spawns `claude --resume <id>` in a new terminal tab.
6. Tracked process exits → status flips to Exited → desktop notification.

## Dashboard status (kept honest)

`No session` / `Running` (process alive) / `Exited`, plus last-activity time
(transcript mtime) and an uncommitted-changes badge (git). "Waiting for input" is a
best-effort heuristic (process alive + last transcript event is an assistant
message), clearly labeled as a hint, not a guarantee.

## Error handling

- `claude` not found → guided Settings prompt to set the path.
- Project dir missing/moved → marked in UI; offer relocate or remove.
- Non-git directory → Diffs tab shows "not a git repository"; sessions still work.
- Malformed/partial JSONL → parser skips the bad/partial line and re-reads on the
  next change.
- Large transcripts → incremental parse + virtualized list.

## Testing

TDD on pure logic: `TranscriptParser` (against real recorded JSONL fixtures),
`TranscriptPath` encoding, `GitService` diff parsing, `WorkspaceStore` persistence.
SwiftUI/SwiftTerm views verified by building and launching the bundled app.

## Build sequence

1. Package + bundling script (✓ toolchain verified: SwiftUI + SwiftTerm compile).
2. Domain model + `WorkspaceStore` (spaces/projects) + tests.
3. `TranscriptPath` + `TranscriptParser` + `TranscriptWatcher` + tests.
4. `ShellEnvironment` + `SessionManager`.
5. `GitService` + tests.
6. UI: sidebar, dashboard, project detail, terminal, conversation, diffs, history,
   new-session sheet, settings.
7. Notifications + polish.
8. Bundle `Helm.app`, launch smoke test.
