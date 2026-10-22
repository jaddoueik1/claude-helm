# Helm — Design System & Screen Inventory

> Source of truth for a fresh visual design of **Helm** in Stitch.
> Product: a developer control center for running and reviewing **Claude Code**
> sessions across many projects. Desktop-first (macOS + Windows), with a mobile
> companion for remote/phone control.

---

## 1. Product concept & mental model

Helm launches real `claude` processes in an embedded terminal and *observes* the
transcript files Claude writes — powering a live conversation view, a cross-project
dashboard, session history, git tooling, and usage analytics.

Three-level hierarchy the whole UI is built around:

```
Space  (e.g. "Freelance", "Personal")
└── Project  (a folder on disk)
    └── Session  (one live or past Claude run)
```

- **Space** — a named, icon-tagged group of projects (user-created).
- **Project** — a directory belonging to exactly one space.
- **Session** — a single `claude` run inside a project (live or historical).

Design tone: **calm, dense, developer-grade**. Dark, focused, low-chrome. Status is
always legible at a glance (running / idle / waiting). Information-rich without feeling
noisy. Think "pro IDE meets mission control," not consumer dashboard.

---

## 2. Design principles

1. **Status-first.** Live vs idle vs error must read instantly — colored dots, glow on
   live, quiet neutrals for idle.
2. **Dense but breathable.** Lists and grids pack information; generous line-height and
   subtle dividers keep it scannable.
3. **Monospace where it matters.** Paths, code, diffs, terminal, token counts use a mono
   face and tabular numerals.
4. **Low chrome, high signal.** Hairline `white/10` borders instead of heavy cards;
   accent color reserved for selection and primary actions only.
5. **Every empty state teaches.** Each list/grid/pane has an icon + one-line guidance on
   what to do next.
6. **Non-destructive by default.** Discard / delete / drop actions are red and always
   confirm.

---

## 3. Color palette

Dark theme. Purple accent. Semantic colors for status.

| Token            | Hex / value        | Use |
|------------------|--------------------|-----|
| `bg`             | `#14121a`          | App background (near-black, warm purple) |
| `surface`        | `#1c1925`          | Cards, sheets, modals, panels |
| `surface-hover`  | `#232030`          | Hover elevation on interactive cards |
| `sidebar`        | `#17151f`          | Sidebar background |
| `stroke`         | `rgba(255,255,255,0.10)` | Hairline borders & dividers |
| `text-primary`   | `#e8e6ef`          | Primary text |
| `text-secondary` | `rgba(255,255,255,0.60)` | Secondary text, labels |
| `text-tertiary`  | `rgba(255,255,255,0.40)` | Metadata, captions, muted |
| `accent`         | `#a78bfa`          | Accent text, selected state, links |
| `accent-strong`  | `#7c5cff`          | Primary button fill, active fill |
| `accent-soft`    | `rgba(124,92,255,0.15)` | Selected row / active tab background |
| `running`        | `#4ade80` (green-300) | Live session, success, "available" |
| `running-soft`   | `rgba(34,197,94,0.20)` | Running badge background |
| `warn`           | `#fcd34d` (amber-300) | Warnings, uncommitted-changes hint |
| `danger`         | `#fca5a5` (red-300) | Destructive actions, errors, "not found" |
| `danger-soft`    | `rgba(239,68,68,0.15)` | Error block background |
| `diff-add`       | `#86efac` (green-300) | Added diff lines |
| `diff-del`       | `#fca5a5` (red-300) | Removed diff lines |
| `diff-hunk`      | `#67e8f9` (cyan-300) | Diff hunk headers (`@@`) |

**Stitch seed:** custom/primary color `#7c5cff`, color mode **DARK**, neutral background
`#14121a`.

---

## 4. Typography

- **Headline font:** Space Grotesk — screen titles, section headers, wordmark.
- **Body/label font:** Inter — everything else (rows, labels, buttons, body).
- **Mono font:** JetBrains Mono — paths, code, diffs, terminal, token counts, SHAs.

| Level        | Size / weight            | Use |
|--------------|--------------------------|-----|
| `title`      | 22px / 700               | Screen titles (Dashboard, project name) |
| `title-sm`   | 18px / 650               | Section headers, modal titles |
| `headline`   | 15px / 600               | Group headers, card names |
| `body`       | 14px / 400               | Default body, rows |
| `label`      | 13px / 500               | Buttons, tab labels |
| `caption`    | 12px / 500               | Secondary labels, badges |
| `caption-2`  | 11px / 400 uppercase +tracking | Kind labels, metadata |
| `micro`      | 10px / 400               | Timestamps, file sizes |
| `mono`       | 13px / 400 (tabular)     | Code, paths, terminal, diffs, counts |

---

## 5. Shape, spacing & elevation

- **Roundness:** 8px default (cards, buttons, tabs, badges → pill/capsule). Modals 12px.
  Stitch roundness token: **ROUND_EIGHT**.
- **Spacing scale:** 4 / 8 / 12 / 16 / 20 / 24 px.
- **Borders over shadows:** components are separated by 1px `stroke`, not drop shadows.
  Modals use a `rgba(0,0,0,0.5)` scrim over the app.
- **Split panes:** draggable dividers; each pane scrolls independently; min-widths keep
  columns usable.

---

## 6. Core components

- **Status dot** — 8–14px circle. Running = green with soft glow; idle = gray; no session
  = hollow outline; missing = red warning glyph.
- **Status badge (pill)** — capsule with tinted bg + colored text: Running (green-soft),
  Idle (white/10), error/"not found" (red-soft).
- **Primary button** — `accent-strong` fill, white text, 8px radius. Disabled = 50% opacity.
- **Soft button** — `white/10` fill, primary text; used for secondary actions.
- **Ghost/text button** — no fill, `text-secondary`, brightens on hover.
- **Destructive button/action** — red text; always followed by a confirm dialog.
- **Tab (pill)** — inactive = `text-secondary` on transparent; active = accent text on
  `accent-soft`.
- **List row** — hairline-separated; selected = `accent-soft` bg + left accent line.
- **Card** — `surface` + `stroke`, 8px radius; hover raises to `surface-hover` /
  `accent/60` border.
- **Input / textarea / picker** — `white/5`–`white/10` fill, no visible outline, subtle
  focus ring in accent.
- **Progress bar** — 2px track (`white/10`) + accent fill; red/amber when a limit is high.
- **Disclosure block** — collapsible section (used for Thinking / Tool call / Tool result)
  with a leading icon and a caret.
- **Modal sheet** — centered `surface` card on a dark scrim; header, body, right-aligned
  action row (Cancel + primary).
- **Empty state** — centered icon + headline + one line of guidance (+ optional CTA).
- **Diff line** — mono row, green/red tinted background for +/- lines, cyan hunk headers.

---

## 7. Global layout / navigation shell

Two-pane app: **sidebar** (≈220–360px, resizable) + **main content**.

**Sidebar**
- Helm wordmark (gradient icon tile + "Helm").
- Nav rows: **Dashboard**, **Chat with Oscar** (built-in AI assistant).
- One collapsible section per **Space**:
  - Space header: icon, name (uppercase, tracked), knowledge-graph badge "◇ N nodes",
    **+ Project** and **Graph** buttons. Context menu: View Knowledge Graph, Add Project,
    Remove Space.
  - Project rows: status dot, name, live-session count badge, optional **WSL** tag
    (Windows). Context menu: New Session, Reveal in Finder, Remove.
- Footer: **+ New Space**, **Settings**, and a "`claude` not found" warning banner when
  the CLI is missing.

**Main content** swaps between Dashboard (no selection) and Project Detail (project
selected).

---

## 8. Screen inventory

Each entry is one Stitch screen. Format: purpose · key elements · states.

### 8.1 Dashboard
Cross-project overview grouped by space.
- **Active-session cards** — expandable inline into a Terminal + Usage split.
- **Project cards grid** (2-col adaptive): name, path, status badge, last-activity time,
  git branch, uncommitted-change count, **Open** + **New Session** buttons.
- **Per-space knowledge-graph control**: Build / Rebuild / "Graph · N nodes".
- **Empty:** "No projects yet — create a space, then add folders."

### 8.2 Project Detail (shell)
Header: project name, path, git-branch badge, **New Session** + **New Session with
Prompt…**. Pill tab bar switches the pane (§8.3–8.10). "New Session" pinned right.

### 8.3 Terminal / Session tab
- Live embedded terminal (multiple tabs per project); on desktop shown split with a Usage
  pane.
- Terminal tab bar (status dot + title + close per tab).
- **Dev-server-detected banner** with "Open preview".
- **Not running:** offers **Resume** or **Start a session** (+ "claude not found" note).

### 8.4 Conversation tab
Structured live transcript.
- Message rows: **You** (blue dot) / **Claude** (purple dot) with timestamps.
- Collapsible blocks: **Thinking** (italic/muted), **Tool call** (⚙ name + JSON input),
  **Tool result** (success / error tinted).
- Auto-scrolls to latest. **Empty:** "Waiting for messages…".

### 8.5 Source Control tab
Two columns.
- **Left:** branch selector; Fetch / Pull / Push / Stash / New-branch / Delete-branch;
  ahead/behind indicator ("↑2 ↓1"); **Staged** and **Changes** file lists (stage /
  unstage / discard per file, with status glyph); commit-message box + **Commit**;
  **Recent commits** and **Stashes** lists (Pop / Drop). Live-session warning banner.
- **Right:** syntax-colored **diff viewer** (add/del/hunk/meta coloring).
- **Not a repo:** "This project is not a git repository → Initialize repository."

### 8.6 History tab
- **Left:** list of past sessions — title / first prompt / message count / model / date,
  with **Open** + **Resume**; live sessions show a green dot.
- **Right:** read-only transcript of the selected session (same rendering as Conversation).
- **Empty:** "No past sessions."

### 8.7 Usage tab
- Current-session stats grid: Turns, Input, Output, Cache read, Cache write, Last context.
- **Usage-limit gauges**: label, % (red ≥90 / amber ≥70 / accent), progress bar, reset time.
- "What's contributing" breakdown sections.
- Auto-refreshes; **Refresh** button. Fallback raw text if unstructured.

### 8.8 Superpowers tab
Two-column markdown viewer for `docs/superpowers/specs` and `/plans`.
- **Left:** grouped doc list (Specs (N) / Plans (N)) with title, date, size; selected =
  accent left-border.
- **Right:** rendered markdown (headings, code, tables, lists) with syntax highlighting.
- **Empty:** "No specs or plans found."

### 8.9 Editor tab
Embedded Monaco-style code editor scoped to the project. Read-only when no session is
live; editable during a live session. Fills the pane.

### 8.10 Browser tab (desktop)
Embedded web browser: back / forward / reload-stop, address bar, "open in system browser",
loading progress bar. **Empty:** "Type a URL above, or open a link from the terminal."
**Error:** "Couldn't load this page → Retry."

### 8.11 Knowledge Graph
Interactive node-edge visualization (zoom / pan / drag nodes), colored by group.
- Header: node/edge counts + **Build / Rebuild**.
- **Building:** spinner + streaming build log; last log line surfaced.
- Also available as an 80vw modal with a "folders scanned" list.
- **Empty:** "No knowledge graph yet — click Build."

### 8.12 New Session (modal)
Optional initial prompt (textarea) · model picker (Default / Opus / Sonnet / Haiku) ·
permission-mode picker (default / acceptEdits / plan / bypassPermissions) · **Start** /
**Cancel**.

### 8.13 New Space (modal)
Name field + SF-symbol-style **icon picker grid** (folder, briefcase, house, flask, hammer,
building, star, bolt, person, globe) · **Create** / **Cancel**.

### 8.14 Settings (modal)
- **Claude CLI:** status (Found ✓ / Not found ⚠) + path override (auto-detect / Browse / Apply).
- **Remote (phone control):** on/off toggle → pairing code, connection URL, **QR code**,
  and an **Expose publicly (ngrok)** toggle.
- **Runtimes** (Windows): Native + WSL detection cards with availability badges.
- **Storage:** workspace file + transcripts paths.

### 8.15 Mobile companion (remote / phone control)
Responsive web view reached by scanning the Settings QR or opening the public URL.
- **Pairing:** enter pairing code (or auto-paired via QR link).
- **Project picker** + **create session**; "Chat with Oscar".
- Optimized for one-hand phone use: large tap targets, single-column, sticky action bar.
- Push notifications when a session ends.

---

## 9. Cross-cutting features

- **Remote / phone control** — local server + QR pairing, optional public HTTPS via ngrok,
  web-push notifications.
- **Multi-runtime (Windows)** — Native + WSL detection; per-project runtime; WSL badge.
- **Session-ended notifications** (desktop + push).
- **Live status everywhere** — glowing dots, ahead/behind counts, best-effort
  "waiting for input" hint (clearly labeled as a hint).

---

## 10. Platform notes

Same product, two builds: macOS (SwiftUI) and Windows (Tauri/React), sharing the feature
set. **Desktop-first** design. Differences to keep in mind:
- **macOS only (today):** in-app **Browser** tab.
- **Windows only:** **WSL** runtime support and editor-host wiring.
- **Mobile:** only the remote companion surface (§8.15), not the full desktop UI.

---

## 11. Screens to generate in Stitch

Desktop (primary):
1. Dashboard
2. Navigation shell / sidebar
3. Project Detail — Terminal / Session
4. Project Detail — Conversation
5. Project Detail — Source Control
6. Project Detail — History
7. Project Detail — Usage
8. Project Detail — Superpowers
9. Project Detail — Editor
10. Project Detail — Browser
11. Knowledge Graph
12. New Session modal
13. New Space modal
14. Settings (CLI + Remote/QR + Runtimes)

Mobile (companion):
15. Pairing / connect
16. Project picker
17. Session / chat view
