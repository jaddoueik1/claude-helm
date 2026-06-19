# Helm

A native macOS app to manage all your projects from one place: organize project
directories into **spaces**, launch **Claude Code sessions** per project in an
embedded terminal, and **review everything** — live conversation and tool calls,
git diffs, a cross-project dashboard, and full session history with one-click resume.

Built with SwiftUI + [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm).

## What it does

- **Spaces → Projects.** Group project directories into named spaces (e.g.
  "Freelance", "Personal"). Add any folder as a project.
- **Auto-launch Claude sessions.** One click starts a real interactive `claude`
  session in the project directory — no manual terminal, PATH, or `cd`. Optionally
  seed it with an initial prompt, model, and permission mode.
- **Review everything in one window:**
  - **Terminal** — the live interactive session (multiple tabs per project).
  - **Conversation** — a structured, live-tailing view of messages, thinking,
    tool calls, and results, parsed from the session transcript.
  - **Diffs** — git changes for the project, file-by-file, with syntax-style
    coloring.
  - **History** — every past session, with **Resume** to pick any back up.
- **Dashboard** — every project across all spaces with live/idle status, last
  activity, branch, and uncommitted-change counts.
- **Notifications** when a session ends.

## How it works

Helm never intercepts Claude's protocol. It runs a normal `claude` process in an
embedded PTY and *observes the artifacts Claude already writes* — the per-session
JSONL transcripts under `~/.claude/projects/<encoded-path>/` — to power the
conversation view, history, and dashboard. Git diffs come from shelling out to
`git`. When launching, Helm assigns each session a UUID via `--session-id` so it
knows which transcript to watch immediately.

## Build & run

Requires macOS 14+, Xcode/Swift 6 toolchain.

```bash
# Build a runnable app bundle and launch it
./scripts/bundle.sh release
open Helm.app

# Or, during development
swift run

# Run the test suite
swift test
```

### Configuration

Helm auto-detects the `claude` binary from your login shell's `PATH`. If it can't
find it, open **Settings** (⌘,) and set the path manually.

Your spaces and projects are stored at
`~/Library/Application Support/Helm/workspace.json`.

## Architecture

| Layer | Pieces |
|---|---|
| `HelmCore` (pure, tested) | `WorkspaceStore`, `TranscriptPath`, `TranscriptParser`, `TranscriptWatcher`, `ShellEnvironment`, `SessionManager`, `GitService`, domain models |
| `Helm` (SwiftUI app) | `AppState`, `TerminalPane` (SwiftTerm), sidebar, dashboard, project detail (Terminal/Conversation/Diffs/History), sheets, settings |

Design spec: [`docs/specs/2026-06-19-helm-design.md`](docs/specs/2026-06-19-helm-design.md).

## Notes & limitations

- Non-sandboxed by design (a developer tool): it spawns `claude`/`git` and reads
  arbitrary project directories plus `~/.claude`.
- The dashboard's "running" status reflects processes Helm launched this run.
  Sessions started outside Helm appear under History but not as "running".
- "Waiting for input" is a best-effort hint, not a guarantee.
