# Workflow Empty States Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the stock `ContentUnavailableView` empty/placeholder surfaces in the workflow views with one themed, illustrative `WorkflowEmptyState` component.

**Architecture:** Add a single reusable SwiftUI view (`WorkflowEmptyState`) plus a custom `Canvas`-drawn `WorkflowGraphGlyph` illustration to `Sources/Helm/Views/Workflow/`, then swap the five stock call sites across three existing views. No `HelmCore` or logic changes — presentation only.

**Tech Stack:** Swift, SwiftUI, SPM (`swift build`). Existing design system in `Sources/Helm/Theme.swift` (`Theme.accent`, `.helmPrimary`, radii, surfaces).

**Note on TDD:** This change is pure presentation with no logic, matching the spec's decision to skip unit tests (the engine spec treats the SwiftUI run view as manual/exploratory in Phase 1). Verification per task is a clean `swift build`; a `#Preview` gallery in the new file provides visual QA in Xcode.

---

### Task 1: The `WorkflowEmptyState` component

**Files:**
- Create: `Sources/Helm/Views/Workflow/WorkflowEmptyState.swift`

- [ ] **Step 1: Create the component file**

Create `Sources/Helm/Views/Workflow/WorkflowEmptyState.swift` with exactly this content:

```swift
import SwiftUI
import HelmCore

/// The illustration shown in a workflow empty state.
enum WorkflowEmptyGlyph {
    /// A soft-glowing mini node-graph — the workflow motif.
    case graph
    /// An SF Symbol in a soft tile — for error / not-found surfaces.
    case symbol(name: String, tint: Color)
}

/// A themed, illustrative empty state for the workflow views. Replaces the stock
/// `ContentUnavailableView` so empty and placeholder surfaces match Helm's violet
/// dark theme. Transparent background — sits on the host's `Theme.sidebar`/`bg`.
struct WorkflowEmptyState: View {
    let title: String
    var message: String?
    var glyph: WorkflowEmptyGlyph
    var actionTitle: String?
    var action: (() -> Void)?

    init(_ title: String,
         message: String? = nil,
         glyph: WorkflowEmptyGlyph = .graph,
         actionTitle: String? = nil,
         action: (() -> Void)? = nil) {
        self.title = title
        self.message = message
        self.glyph = glyph
        self.actionTitle = actionTitle
        self.action = action
    }

    var body: some View {
        VStack(spacing: 14) {
            illustration
            VStack(spacing: 6) {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Theme.textPrimary)
                if let message {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(Theme.textSecondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 260)
                }
            }
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.helmPrimary)
                    .padding(.top, 2)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var illustration: some View {
        switch glyph {
        case .graph:
            WorkflowGraphGlyph().frame(width: 84, height: 84)
        case let .symbol(name, tint):
            Image(systemName: name)
                .font(.system(size: 34, weight: .regular))
                .foregroundStyle(tint)
                .frame(width: 84, height: 84)
                .background(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                    .fill(Theme.surface))
                .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous)
                    .stroke(Theme.stroke, lineWidth: 1))
        }
    }
}

/// A small directed graph drawn as the workflow motif: four nodes connected by
/// edges, filled in the accent colour with a soft glow behind.
struct WorkflowGraphGlyph: View {
    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            // Node centres in unit space (0...1): a small fan-out / fan-in DAG.
            let nodes: [CGPoint] = [
                CGPoint(x: 0.5,  y: 0.12),   // top
                CGPoint(x: 0.18, y: 0.5),    // left
                CGPoint(x: 0.82, y: 0.5),    // right
                CGPoint(x: 0.5,  y: 0.88),   // bottom
            ]
            let edges = [(0, 1), (0, 2), (1, 3), (2, 3)]
            func pt(_ n: CGPoint) -> CGPoint { CGPoint(x: n.x * w, y: n.y * h) }
            let r: CGFloat = 7

            var path = Path()
            for (a, b) in edges {
                path.move(to: pt(nodes[a]))
                path.addLine(to: pt(nodes[b]))
            }
            context.stroke(path, with: .color(Theme.accent.opacity(0.5)), lineWidth: 2)

            for n in nodes {
                let c = pt(n)
                let rect = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
                context.fill(Path(ellipseIn: rect), with: .color(Theme.accent))
            }
        }
        .background(
            Circle().fill(Theme.accent.opacity(0.22)).blur(radius: 22).padding(8)
        )
    }
}

#Preview("Workflow empty states") {
    HStack(spacing: 0) {
        WorkflowEmptyState(
            "No workflow runs yet",
            message: "Chain Claude sessions into a repeatable pipeline.",
            actionTitle: "New run", action: {}
        )
        Divider()
        WorkflowEmptyState(
            "Select a run",
            message: "Pick a run on the left to see its graph and nodes."
        )
        Divider()
        WorkflowEmptyState(
            "Run not found",
            message: "It may have been cancelled or deleted.",
            glyph: .symbol(name: "questionmark.folder", tint: Theme.textTertiary)
        )
    }
    .frame(width: 900, height: 360)
    .background(Theme.sidebar)
}
```

- [ ] **Step 2: Build to verify it compiles**

Run: `swift build`
Expected: `Build complete!` with no errors. The new file is picked up automatically (SPM globs the `Helm` target sources).

- [ ] **Step 3: Commit**

```bash
git add Sources/Helm/Views/Workflow/WorkflowEmptyState.swift
git commit -m "feat(workflow-ui): themed WorkflowEmptyState + node-graph glyph"
```

---

### Task 2: Wire the five call sites

**Files:**
- Modify: `Sources/Helm/Views/Workflow/WorkflowsMissionControlView.swift` (2 sites)
- Modify: `Sources/Helm/Views/Workflow/WorkflowsTabView.swift` (2 sites)
- Modify: `Sources/Helm/Views/Workflow/WorkflowRunView.swift` (1 site)

- [ ] **Step 1: Mission Control — empty run list**

In `WorkflowsMissionControlView.swift`, in `runList`, replace this block:

```swift
            ContentUnavailableView {
                Label("No workflow runs", systemImage: "point.3.connected.trianglepath.dotted")
            } description: { Text("Start one with New run.") } actions: {
                Button("New run") { showLaunch = true }.buttonStyle(.helmPrimary)
            }
            .background(Theme.sidebar)
```

with:

```swift
            WorkflowEmptyState(
                "No workflow runs yet",
                message: "Chain Claude sessions into a repeatable pipeline.",
                actionTitle: "New run", action: { showLaunch = true }
            )
            .background(Theme.sidebar)
```

- [ ] **Step 2: Mission Control — no run selected**

In the same file, in `detail`, replace:

```swift
            ContentUnavailableView("Select a run", systemImage: "point.3.connected.trianglepath.dotted")
```

with:

```swift
            WorkflowEmptyState(
                "Select a run",
                message: "Pick a run on the left to see its graph and nodes."
            )
```

- [ ] **Step 3: Project tab — empty run list**

In `WorkflowsTabView.swift`, in `runList`, replace this block:

```swift
            ContentUnavailableView {
                Label("No runs yet", systemImage: "point.3.connected.trianglepath.dotted")
            } description: { Text("Start one with New run.") } actions: {
                Button("New run") { showLaunch = true }.buttonStyle(.helmPrimary)
            }
            .background(Theme.sidebar)
```

with:

```swift
            WorkflowEmptyState(
                "No runs in this project",
                message: "Run a workflow here to orchestrate multi-session work.",
                actionTitle: "New run", action: { showLaunch = true }
            )
            .background(Theme.sidebar)
```

- [ ] **Step 4: Project tab — no run selected**

In the same file, in `detail`, replace:

```swift
            ContentUnavailableView("Select a run", systemImage: "point.3.connected.trianglepath.dotted")
```

with:

```swift
            WorkflowEmptyState(
                "Select a run",
                message: "Pick a run on the left to see its graph and nodes."
            )
```

- [ ] **Step 5: Run view — run not found**

In `WorkflowRunView.swift`, in the `else` branch of `body`, replace:

```swift
            ContentUnavailableView("Run not found", systemImage: "questionmark.folder")
```

with:

```swift
            WorkflowEmptyState(
                "Run not found",
                message: "It may have been cancelled or deleted.",
                glyph: .symbol(name: "questionmark.folder", tint: Theme.textTertiary)
            )
```

- [ ] **Step 6: Build to verify all sites compile**

Run: `swift build`
Expected: `Build complete!` with no errors. Confirm no `ContentUnavailableView` remains in the workflow views:

Run: `grep -rn "ContentUnavailableView" Sources/Helm/Views/Workflow/`
Expected: no output.

- [ ] **Step 7: Commit**

```bash
git add Sources/Helm/Views/Workflow/WorkflowsMissionControlView.swift \
        Sources/Helm/Views/Workflow/WorkflowsTabView.swift \
        Sources/Helm/Views/Workflow/WorkflowRunView.swift
git commit -m "feat(workflow-ui): adopt WorkflowEmptyState across empty/placeholder surfaces"
```

---

## Verification (whole plan)

- [ ] `swift build` succeeds.
- [ ] `grep -rn "ContentUnavailableView" Sources/Helm/Views/Workflow/` returns nothing.
- [ ] Open `WorkflowEmptyState.swift` in Xcode and confirm the `#Preview` renders three variants: empty-list with a violet **New run** button, "Select a run" without a button, and the "Run not found" symbol tile — all with the node-graph glyph / tile on `Theme.sidebar`.
