# Workflow Empty States — Design

The workflow views (`Sources/Helm/Views/Workflow/`) render every empty and
placeholder surface with SwiftUI's stock `ContentUnavailableView` — a gray SF
Symbol over gray text. Against Helm's dark violet theme (`Theme.accent`
`#7866F5`, the card/pill/glow system) this reads as unfinished. This change
replaces those surfaces with one themed, illustrative empty-state component.

Scope is the workflow views only. The rest of the app keeps its stock
`ContentUnavailableView` usages; unifying them app-wide is out of scope.

## The component

A single reusable view, `WorkflowEmptyState`, in
`Sources/Helm/Views/Workflow/WorkflowEmptyState.swift`, replaces all five stock
call sites.

**Anatomy** (vertically centered, transparent background so it sits on the
host's `Theme.sidebar` / `Theme.bg`):

- **Illustration** — a custom `WorkflowGraphGlyph`: a small directed graph (four
  nodes plus connecting edges) drawn with `Canvas`. Nodes fill `Theme.accent`;
  edges stroke `Theme.accent.opacity(0.5)`. A blurred copy behind the shape
  gives the soft violet glow. Roughly 84 pt square.
- **Title** — `.title3.weight(.semibold)`, `Theme.textPrimary`.
- **Message** — `.callout`, `Theme.textSecondary`, centered, up to ~2 lines.
- **Action** (optional) — a `.helmPrimary` button.

**Variants** — a small enum keeps the error case honest rather than dressing it
as an inviting accent glow:

- `.graph` (default) — the node-graph glyph with accent glow. Used for the
  empty-list and "select a run" surfaces.
- `.symbol(name:tint:)` — an SF Symbol in a soft tile, no glow. Used for the
  "run not found" error, tinted `Theme.textTertiary`.

**API:**

```swift
WorkflowEmptyState(
    "No workflow runs yet",
    message: "Chain Claude sessions into a repeatable pipeline.",
    actionTitle: "New run",
    action: { showLaunch = true }
)
```

`message`, `actionTitle`, and `action` are optional. Omitting the action renders
title + message only (the "select a run" case). The variant is a single
`glyph: Glyph = .graph` parameter on the same initializer; the error surface
passes `glyph: .symbol(name: "questionmark.folder", tint: Theme.textTertiary)`.

## Surfaces and copy

The five call sites and their content:

| File | Surface | Variant | Title | Message | Action |
|---|---|---|---|---|---|
| `WorkflowsMissionControlView.swift` | empty run list | `.graph` | No workflow runs yet | Chain Claude sessions into a repeatable pipeline. | New run |
| `WorkflowsMissionControlView.swift` | no run selected | `.graph` | Select a run | Pick a run on the left to see its graph and nodes. | — |
| `WorkflowsTabView.swift` | empty run list | `.graph` | No runs in this project | Run a workflow here to orchestrate multi-session work. | New run |
| `WorkflowsTabView.swift` | no run selected | `.graph` | Select a run | Pick a run on the left to see its graph and nodes. | — |
| `WorkflowRunView.swift` | run not found | `.symbol("questionmark.folder")` | Run not found | It may have been cancelled or deleted. | — |

## Integration

Swap the five `ContentUnavailableView` call sites for `WorkflowEmptyState`. The
"New run" actions reuse each view's existing `showLaunch` state. No changes to
`HelmCore`, to the run/manager logic, or to the empty-vs-populated branching in
either list view — only the leaf placeholder view changes.

## Testing

This is pure presentation with no logic, consistent with the engine spec's note
that the SwiftUI run view is manual/exploratory in Phase 1. Verification is
`swift build` plus a `#Preview` gallery in `WorkflowEmptyState.swift` that
renders every variant (empty list with action, select-a-run without action, and
the symbol error) for visual QA. No unit tests are added.

## File map

- **New** — `Sources/Helm/Views/Workflow/WorkflowEmptyState.swift`
  (`WorkflowEmptyState` + `WorkflowGraphGlyph` + `#Preview` gallery).
- **Edit** — `WorkflowsMissionControlView.swift`, `WorkflowsTabView.swift`,
  `WorkflowRunView.swift` (replace the stock call sites).
