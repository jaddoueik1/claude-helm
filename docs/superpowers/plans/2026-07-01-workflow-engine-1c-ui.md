# Workflow Engine — Phase 1C: UI Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add the SwiftUI surfaces for the workflow engine — a shared run view (header + layered node graph + node inspector with gate controls), a per-project Workflows tab, a top-level mission-control surface, and a launch sheet (with a target-project picker for space/global workflows) — all thin over the tested `WorkflowManager`.

**Architecture:** The only new logic that carries behaviour is pure and unit-tested: a DAG **layout** function and a param **provenance** helper in `HelmCore`, plus three thin `WorkflowManager` additions (`document(for:)`, `cancelRun`, `runs(inProject:)`). Everything else is SwiftUI views under `Sources/Helm/Views/Workflow/` that read `app.workflows.runs` (`@Observable`) and call existing manager methods; they are verified by `swift build` + a manual smoke check (there is no snapshot-test infra, mirroring how Phase 1B's app-glue task was gated).

**Tech Stack:** Swift 6 toolchain / language mode v5, macOS 14, SwiftUI + `@Observable`, XCTest for the pure `HelmCore` units. Styling via the existing `Theme` (`Sources/Helm/Theme.swift`).

**Reference (read before starting):**
- Spec: `docs/superpowers/specs/2026-07-01-workflow-engine-1c-ui-design.md`.
- Parent spec §UI: `docs/superpowers/specs/2026-07-01-helm-workflow-engine-design.md`.
- Manager to drive: `Sources/HelmCore/Workflow/WorkflowManager.swift` (`runs`, `run(id:)`, `startRun`, `approveGate`, `rejectGate`, `onRunChanged`).
- Models: `Sources/HelmCore/Workflow/WorkflowModels.swift` (`NodeDef`, `ParamSet`, `WorkflowPermissionMode`, `Recipe`, `WorkflowDocument`), `WorkflowRun.swift` (`WorkflowRun`, `NodeRun`, `RunStatus`, `NodeRunStatus`), `WorkflowResolver.swift` (`WorkflowLocation`, `WorkflowScope`), `WorkflowScopes.swift`, `WorkflowParser.swift`.
- UI patterns to mirror: `Sources/Helm/Views/SuperpowersView.swift` (two-pane `HSplitView` list|detail), `Sources/Helm/Views/ProjectDetailView.swift` (tab bar + content switch), `Sources/Helm/Views/SidebarView.swift` (`navRow`), `Sources/Helm/Views/ContentView.swift` (selection switch), `Sources/Helm/Theme.swift` (`Theme`, `StatusDot`, `.pill`, `.helmPrimary`, `.helmSoft`).
- Wiring anchors: `AppState.swift` — `Selection` (20-24), `DetailTab` (26-44), managers (46-52), `detailTab` (55), `openSession` (692), `TerminalTab` (7), `launches`/`openTerminals` (64-69), `TerminalSessionLauncher.swift`.

---

## File Structure

**New (`Sources/HelmCore/Workflow/`):**
- `WorkflowGraphLayout.swift` — pure `layout(nodes:) -> [String: GridPosition]`.
- `ParamProvenance.swift` — pure `layer(_:node:defaults:) -> ParamLayer`.

**Modified (`Sources/HelmCore/Workflow/`):**
- `WorkflowManager.swift` — retain the run's `WorkflowDocument`; add `document(for:)`, `cancelRun(runID:)`, `runs(inProject:)`.

**New (`Sources/Helm/Views/Workflow/`):**
- `WorkflowStatus.swift` — status/layer → colour, glyph, label (SwiftUI).
- `WorkflowGraphCanvas.swift` — node cards + edges from the layout.
- `NodeInspectorView.swift` — params/badges/bindings/gate/open-session.
- `WorkflowRunView.swift` — header + canvas + inspector composition.
- `WorkflowLaunchSheet.swift` — workflow picker + target-project picker + params.
- `WorkflowsTabView.swift` — per-project two-pane (runs list | run view).
- `WorkflowsMissionControlView.swift` — top-level two-pane (all runs | run view).

**Modified (`Sources/Helm/`):**
- `TerminalSessionLauncher.swift` — an `onLaunched` hook so workflow sessions become openable.
- `AppState.swift` — record workflow sessions; `DetailTab += .workflows`; `Selection += .workflows`; launch/list helpers.
- `Views/ProjectDetailView.swift` — render `WorkflowsTabView` for `.workflows`.
- `Views/SidebarView.swift` — a "Workflows" nav row.
- `Views/ContentView.swift` — render `WorkflowsMissionControlView` for `.workflows`.

**New tests (`Tests/HelmCoreTests/Workflow/`):** `WorkflowGraphLayoutTests`, `ParamProvenanceTests`, and additions to `WorkflowManagerTests`.

---

## Task 1: Graph layout (pure)

**Files:**
- Create: `Sources/HelmCore/Workflow/WorkflowGraphLayout.swift`
- Test: `Tests/HelmCoreTests/Workflow/WorkflowGraphLayoutTests.swift`

- [ ] **Step 1: Write the failing test**

Create `Tests/HelmCoreTests/Workflow/WorkflowGraphLayoutTests.swift`:

```swift
import XCTest
@testable import HelmCore

final class WorkflowGraphLayoutTests: XCTestCase {
    private func node(_ id: String, _ needs: [String] = []) -> NodeDef {
        NodeDef(id: id, needs: needs, recipe: Recipe(promptTemplate: "x"))
    }

    func testLinearChainIsOneNodePerColumn() {
        let pos = WorkflowGraphLayout.layout(nodes: [node("a"), node("b", ["a"]), node("c", ["b"])])
        XCTAssertEqual(pos["a"], GridPosition(column: 0, row: 0))
        XCTAssertEqual(pos["b"], GridPosition(column: 1, row: 0))
        XCTAssertEqual(pos["c"], GridPosition(column: 2, row: 0))
    }

    func testDiamondStacksSiblingsInRows() {
        let pos = WorkflowGraphLayout.layout(nodes: [
            node("a"), node("b", ["a"]), node("c", ["a"]), node("d", ["b", "c"])])
        XCTAssertEqual(pos["a"]?.column, 0)
        XCTAssertEqual(pos["b"], GridPosition(column: 1, row: 0))
        XCTAssertEqual(pos["c"], GridPosition(column: 1, row: 1))
        XCTAssertEqual(pos["d"], GridPosition(column: 2, row: 0))
    }

    func testMultiDepSitsPastDeepestDependency() {
        // c needs a (col0) and b (col1) -> c is col2, not col1.
        let pos = WorkflowGraphLayout.layout(nodes: [node("a"), node("b", ["a"]), node("c", ["a", "b"])])
        XCTAssertEqual(pos["c"]?.column, 2)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter WorkflowGraphLayoutTests`
Expected: FAIL — `cannot find 'WorkflowGraphLayout' in scope`.

- [ ] **Step 3: Write the layout**

Create `Sources/HelmCore/Workflow/WorkflowGraphLayout.swift`:

```swift
import Foundation

/// A node's cell in the layered-DAG grid. Column = dependency depth (roots at 0);
/// row = stable index among nodes sharing a column.
public struct GridPosition: Equatable, Sendable {
    public let column: Int
    public let row: Int
    public init(column: Int, row: Int) { self.column = column; self.row = row }
}

/// Pure left-to-right layered layout for a workflow DAG. No SwiftUI, no I/O —
/// same input always yields the same positions.
public enum WorkflowGraphLayout {
    public static func layout(nodes: [NodeDef]) -> [String: GridPosition] {
        let needsByID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0.needs) })

        // column = 1 + max(column of needs); roots = 0. Memoized; cycle-safe via `visiting`.
        var columnByID: [String: Int] = [:]
        var visiting: Set<String> = []
        func column(_ id: String) -> Int {
            if let c = columnByID[id] { return c }
            if visiting.contains(id) { return 0 }   // defensive: parser already rejects cycles
            visiting.insert(id)
            let deps = needsByID[id] ?? []
            let c = deps.isEmpty ? 0 : (deps.map { column($0) }.max() ?? -1) + 1
            visiting.remove(id)
            columnByID[id] = c
            return c
        }

        // row = order of appearance within a column, following `nodes` order for stability.
        var nextRow: [Int: Int] = [:]
        var result: [String: GridPosition] = [:]
        for node in nodes {
            let col = column(node.id)
            let row = nextRow[col, default: 0]
            nextRow[col] = row + 1
            result[node.id] = GridPosition(column: col, row: row)
        }
        return result
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter WorkflowGraphLayoutTests`
Expected: PASS (3 tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/HelmCore/Workflow/WorkflowGraphLayout.swift Tests/HelmCoreTests/Workflow/WorkflowGraphLayoutTests.swift
git commit -m "feat(workflow): pure layered-DAG layout for the run canvas"
```

---

## Task 2: Param provenance (pure)

**Files:**
- Create: `Sources/HelmCore/Workflow/ParamProvenance.swift`
- Test: `Tests/HelmCoreTests/Workflow/ParamProvenanceTests.swift`

- [ ] **Step 1: Write the failing test**

Create `Tests/HelmCoreTests/Workflow/ParamProvenanceTests.swift`:

```swift
import XCTest
@testable import HelmCore

final class ParamProvenanceTests: XCTestCase {
    func testNodeValueWins() {
        var node = ParamSet(); node.model = "opus"
        var defaults = ParamSet(); defaults.model = "sonnet"
        XCTAssertEqual(ParamProvenance.layer(\.model, node: node, defaults: defaults), .node)
    }

    func testFallsBackToWorkflowDefaults() {
        let node = ParamSet()
        var defaults = ParamSet(); defaults.effort = .high
        XCTAssertEqual(ParamProvenance.layer(\.effort, node: node, defaults: defaults), .workflow)
    }

    func testUnsetEverywhereIsBuiltIn() {
        XCTAssertEqual(ParamProvenance.layer(\.parallelism, node: ParamSet(), defaults: ParamSet()), .builtIn)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter ParamProvenanceTests`
Expected: FAIL — `cannot find 'ParamProvenance' in scope`.

- [ ] **Step 3: Write the helper**

Create `Sources/HelmCore/Workflow/ParamProvenance.swift`:

```swift
import Foundation

/// Which layer of the resolution chain supplied a resolved param value.
public enum ParamLayer: String, Sendable, Equatable {
    case node, workflow, builtIn
}

/// Derives, per param key, whether the resolved value came from the node, the
/// workflow defaults, or a built-in default. (Space/global scope-default and
/// per-launch override layers aren't materialized in Phase 1B, so they don't
/// appear yet.) Pure — drives the inspector's layer badges.
public enum ParamProvenance {
    public static func layer<T>(_ keyPath: KeyPath<ParamSet, T?>,
                                node: ParamSet, defaults: ParamSet) -> ParamLayer {
        if node[keyPath: keyPath] != nil { return .node }
        if defaults[keyPath: keyPath] != nil { return .workflow }
        return .builtIn
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter ParamProvenanceTests`
Expected: PASS (3 tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/HelmCore/Workflow/ParamProvenance.swift Tests/HelmCoreTests/Workflow/ParamProvenanceTests.swift
git commit -m "feat(workflow): pure param-provenance helper for inspector badges"
```

---

## Task 3: WorkflowManager UI support

**Files:**
- Modify: `Sources/HelmCore/Workflow/WorkflowManager.swift`
- Test: `Tests/HelmCoreTests/Workflow/WorkflowManagerTests.swift`

- [ ] **Step 1: Write the failing tests**

Append these methods inside the existing `WorkflowManagerTests` class (reuse its `root`, `doc(specGate:)`, `drainStops`, and `FakeSessionLauncher`):

```swift
    func testDocumentIsRetainedPerRun() {
        let launcher = FakeSessionLauncher(projectRoot: root)
        let manager = WorkflowManager(launcher: launcher)
        let runID = manager.startRun(document: doc(), projectRoot: root, inputs: ["feature": "x"])
        XCTAssertEqual(manager.document(for: runID)?.nodes.map(\.id), ["spec", "plan"])
        XCTAssertNil(manager.document(for: UUID()))
    }

    func testCancelStopsAdvancementAndPersistsCancelled() throws {
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = ["spec": ["spec.md"], "plan": ["plan.md"]]
        let manager = WorkflowManager(launcher: launcher)
        let runID = manager.startRun(document: doc(), projectRoot: root, inputs: ["feature": "x"])

        manager.cancelRun(runID: runID)
        XCTAssertEqual(manager.run(id: runID)?.status, .cancelled)
        XCTAssertEqual(try RunStore(runDir: URL(fileURLWithPath: manager.run(id: runID)!.runDir))
            .load().status, .cancelled)

        // A late Stop for the spec session must be a harmless no-op (no advance to plan).
        manager.sessionStopped(sessionID: launcher.launches[0].sessionID)
        XCTAssertEqual(manager.run(id: runID)?.status, .cancelled)
        XCTAssertFalse(launcher.launches.contains { $0.nodeID == "plan" })
    }

    func testRunsInProjectFiltersByRoot() {
        let other = root.appendingPathComponent("other")
        try? FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let manager = WorkflowManager(launcher: FakeSessionLauncher(projectRoot: root))
        let a = manager.startRun(document: doc(), projectRoot: root, inputs: [:])
        let b = manager.startRun(document: doc(), projectRoot: other, inputs: [:])
        XCTAssertEqual(manager.runs(inProject: root.path).map(\.id).contains(a), true)
        XCTAssertEqual(manager.runs(inProject: other.path).map(\.id), [b])
    }
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter WorkflowManagerTests`
Expected: FAIL — `value of type 'WorkflowManager' has no member 'document'`.

- [ ] **Step 3: Add the members**

In `Sources/HelmCore/Workflow/WorkflowManager.swift`, add a documents store next to the other private dictionaries:

```swift
    private var documents: [UUID: WorkflowDocument] = [:]
```

In `startRun`, retain the document right after creating the engine (before `interpret`):

```swift
        engines[runID] = engine
        documents[runID] = document
        stores[runID] = RunStore(runDir: URL(fileURLWithPath: engine.run.runDir))
```

Add these public methods (e.g. after `run(id:)`):

```swift
    /// The parsed definition backing a run — powers the inspector's bindings + provenance.
    public func document(for runID: UUID) -> WorkflowDocument? { documents[runID] }

    /// Runs whose run dir lives under `projectPath` (the per-project tab's list).
    public func runs(inProject projectPath: String) -> [WorkflowRun] {
        runs.filter { $0.runDir.hasPrefix(projectPath) }
    }

    /// Cancel a running/paused run: mark it `.cancelled`, stop advancing it (later
    /// Stop events for its sessions become no-ops), and persist. The live session
    /// keeps running; the user can close it from the Session tab.
    public func cancelRun(runID: UUID) {
        guard let idx = runs.firstIndex(where: { $0.id == runID }),
              runs[idx].status == .running || runs[idx].status == .paused else { return }
        runs[idx].status = .cancelled
        engines[runID] = nil
        try? stores[runID]?.save(runs[idx])
        onRunChanged?(runs[idx])
    }
```

(Removing the engine is what neutralizes later Stop events: `sessionStopped` early-returns when `engines[runID]` is nil.)

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter WorkflowManagerTests`
Expected: PASS (all `WorkflowManagerTests`, including the 3 new).

- [ ] **Step 5: Commit**

```bash
git add Sources/HelmCore/Workflow/WorkflowManager.swift Tests/HelmCoreTests/Workflow/WorkflowManagerTests.swift
git commit -m "feat(workflow): manager document(for:), cancelRun, runs(inProject:)"
```

---

## Task 4: Status/badge mapping (view helper)

**Files:**
- Create: `Sources/Helm/Views/Workflow/WorkflowStatus.swift`

- [ ] **Step 1: Write the mapping**

Create `Sources/Helm/Views/Workflow/WorkflowStatus.swift`:

```swift
import SwiftUI
import HelmCore

/// Maps engine status enums + provenance to the app's visual language.
enum WorkflowStatus {
    static func color(_ s: NodeRunStatus) -> Color {
        switch s {
        case .succeeded: return Theme.running          // green
        case .running:   return Theme.accent           // violet
        case .awaitingGate: return Theme.warn          // amber
        case .failed:    return Theme.danger           // red
        case .pending, .blocked, .skipped: return Theme.textTertiary
        }
    }

    static func glyph(_ s: NodeRunStatus) -> String {
        switch s {
        case .succeeded: return "checkmark"
        case .running: return "circle.fill"
        case .awaitingGate: return "hand.raised.fill"
        case .failed: return "xmark"
        case .pending, .blocked, .skipped: return "circle"
        }
    }

    static func label(_ s: NodeRunStatus) -> String {
        switch s {
        case .succeeded: return "done"
        case .running: return "running"
        case .awaitingGate: return "awaiting gate"
        case .failed: return "failed"
        case .pending: return "pending"
        case .blocked: return "blocked"
        case .skipped: return "skipped"
        }
    }

    static func runColor(_ s: RunStatus) -> Color {
        switch s {
        case .running: return Theme.accent
        case .paused: return Theme.warn
        case .succeeded: return Theme.running
        case .failed: return Theme.danger
        case .cancelled: return Theme.textTertiary
        }
    }

    static func badge(_ l: ParamLayer) -> String {
        switch l { case .node: return "·node"; case .workflow: return "·wf"; case .builtIn: return "·default" }
    }
}
```

- [ ] **Step 2: Build to verify it compiles**

Run: `swift build`
Expected: build succeeds. (This confirms every `NodeRunStatus`/`RunStatus`/`ParamLayer` case is handled — the switches are exhaustive.)

- [ ] **Step 3: Commit**

```bash
git add Sources/Helm/Views/Workflow/WorkflowStatus.swift
git commit -m "feat(workflow-ui): status/provenance → colour/glyph/label mapping"
```

---

## Task 5: Make workflow sessions openable

Clicking a node (Task 7) must open its real session via `AppState.openSession`, which needs the session recorded in `launches`/`openTerminals`. Phase 1B's launcher didn't record it; add a hook.

**Files:**
- Modify: `Sources/Helm/TerminalSessionLauncher.swift`
- Modify: `Sources/Helm/AppState.swift`

- [ ] **Step 1: Add an `onLaunched` hook to the launcher**

In `Sources/Helm/TerminalSessionLauncher.swift`, add a stored callback and fire it after the PTY starts. Add the property near the other stored properties:

```swift
    /// Called after a node's session launch is built + started, so the host can
    /// make it openable (record a terminal tab). Passes the launch + node id.
    var onLaunched: ((SessionLaunch, String) -> Void)?
```

And in `launch(_:)`, after `terminals.sessionIO(launch: launch)`:

```swift
        sessions.register(launch: launch, title: "workflow: \(nodeLaunch.nodeID)", isResume: false)
        terminals.sessionIO(launch: launch)   // starts the PTY process now
        onLaunched?(launch, nodeLaunch.nodeID)
```

- [ ] **Step 2: Record the session in `AppState` and wire the hook**

In `Sources/Helm/AppState.swift`, add a method (near `openSession`, ~line 692):

```swift
    /// Make a workflow-launched session openable from the run view without
    /// stealing focus: record a terminal tab, but don't change tab/selection.
    func recordWorkflowSession(launch: SessionLaunch, nodeID: String) {
        guard launches[launch.sessionID] == nil else { return }
        let tab = TerminalTab(id: launch.sessionID, launch: launch, title: "workflow: \(nodeID)")
        openTerminals[launch.projectID, default: []].append(tab)
        launches[tab.id] = (launch.projectID, tab)
    }
```

In `AppState.init`, where `launcher` is created (the `TerminalSessionLauncher(...)` block), set its hook immediately after construction (before `self.workflows = WorkflowManager(launcher: launcher)`):

```swift
        launcher.onLaunched = { [weak self] launch, nodeID in
            self?.recordWorkflowSession(launch: launch, nodeID: nodeID)
        }
```

- [ ] **Step 3: Build**

Run: `swift build`
Expected: build succeeds.

- [ ] **Step 4: Commit**

```bash
git add Sources/Helm/TerminalSessionLauncher.swift Sources/Helm/AppState.swift
git commit -m "feat(workflow-ui): record workflow sessions so nodes are openable"
```

---

## Task 6: Graph canvas view

**Files:**
- Create: `Sources/Helm/Views/Workflow/WorkflowGraphCanvas.swift`

- [ ] **Step 1: Write the canvas**

Create `Sources/Helm/Views/Workflow/WorkflowGraphCanvas.swift`:

```swift
import SwiftUI
import HelmCore

/// Read-only layered node graph for a run. Positions come from the pure
/// `WorkflowGraphLayout`; each node is a status-coloured card; edges follow `needs`.
struct WorkflowGraphCanvas: View {
    let run: WorkflowRun
    let nodes: [NodeDef]                 // definition structure (from manager.document(for:))
    @Binding var selected: String?

    private let cellW: CGFloat = 172
    private let cellH: CGFloat = 84

    private var positions: [String: GridPosition] { WorkflowGraphLayout.layout(nodes: nodes) }

    private func point(_ p: GridPosition) -> CGPoint {
        CGPoint(x: CGFloat(p.column) * cellW + cellW / 2 + 24,
                y: CGFloat(p.row) * cellH + cellH / 2 + 24)
    }

    var body: some View {
        let pos = positions
        ScrollView([.horizontal, .vertical]) {
            ZStack(alignment: .topLeading) {
                // edges
                Path { path in
                    for node in nodes {
                        guard let to = pos[node.id] else { continue }
                        for dep in node.needs {
                            guard let from = pos[dep] else { continue }
                            path.move(to: CGPoint(x: point(from).x + cellW / 2 - 12, y: point(from).y))
                            path.addLine(to: CGPoint(x: point(to).x - cellW / 2 + 12, y: point(to).y))
                        }
                    }
                }
                .stroke(Theme.stroke, lineWidth: 1.5)

                ForEach(nodes, id: \.id) { node in
                    if let p = pos[node.id], let nr = run.nodeRun(id: node.id) {
                        nodeCard(node, nr)
                            .position(point(p))
                    }
                }
            }
            .frame(width: canvasSize(pos).width, height: canvasSize(pos).height, alignment: .topLeading)
            .padding(24)
        }
        .background(Theme.bg)
    }

    private func canvasSize(_ pos: [String: GridPosition]) -> CGSize {
        let cols = (pos.values.map(\.column).max() ?? 0) + 1
        let rows = (pos.values.map(\.row).max() ?? 0) + 1
        return CGSize(width: CGFloat(cols) * cellW + 64, height: CGFloat(rows) * cellH + 64)
    }

    @ViewBuilder
    private func nodeCard(_ node: NodeDef, _ nr: NodeRun) -> some View {
        let isSel = selected == node.id
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 7) {
                StatusDot(color: WorkflowStatus.color(nr.status), glow: nr.status == .running)
                Text(node.id).font(.callout.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                Spacer()
                Text(WorkflowStatus.label(nr.status)).font(.caption2).foregroundStyle(Theme.textTertiary)
            }
            Text(node.recipe.skill ?? "prompt").font(.caption).foregroundStyle(Theme.textSecondary)
        }
        .padding(10)
        .frame(width: cellW - 24, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
            .stroke(isSel ? Theme.accent : WorkflowStatus.color(nr.status).opacity(0.5),
                    lineWidth: isSel ? 2 : 1))
        .contentShape(Rectangle())
        .onTapGesture { selected = node.id }
    }
}
```

- [ ] **Step 2: Build**

Run: `swift build`
Expected: build succeeds.

- [ ] **Step 3: Commit**

```bash
git add Sources/Helm/Views/Workflow/WorkflowGraphCanvas.swift
git commit -m "feat(workflow-ui): layered node-graph canvas"
```

---

## Task 7: Node inspector view

**Files:**
- Create: `Sources/Helm/Views/Workflow/NodeInspectorView.swift`

- [ ] **Step 1: Write the inspector**

Create `Sources/Helm/Views/Workflow/NodeInspectorView.swift`:

```swift
import SwiftUI
import HelmCore

/// Right-hand inspector for the selected node: status, resolved params with layer
/// badges, input/output bindings, gate controls, and "Open session".
struct NodeInspectorView: View {
    let run: WorkflowRun
    let document: WorkflowDocument?
    let nodeID: String
    var onApprove: () -> Void
    var onReject: () -> Void
    var onOpenSession: (String) -> Void   // sessionID

    private var nodeDef: NodeDef? { document?.nodes.first { $0.id == nodeID } }
    private var nodeRun: NodeRun? { run.nodeRun(id: nodeID) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let nr = nodeRun {
                    HStack(spacing: 8) {
                        StatusDot(color: WorkflowStatus.color(nr.status), glow: nr.status == .running)
                        Text(nodeID).font(.headline).foregroundStyle(Theme.textPrimary)
                    }
                    Text("\(WorkflowStatus.label(nr.status)) · \(nodeDef?.recipe.skill ?? "prompt")")
                        .font(.caption).foregroundStyle(Theme.textSecondary)

                    params
                    bindings(nr)

                    if nr.status == .awaitingGate { gateBox }

                    if let sid = nr.sessionIDs.last {
                        Button { onOpenSession(sid) } label: {
                            Label("Open session", systemImage: "terminal")
                        }.buttonStyle(.helmSoft)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.sidebar)
    }

    @ViewBuilder private var params: some View {
        if let def = nodeDef, let defaults = document?.defaults {
            VStack(spacing: 0) {
                paramRow("model", def.params.model ?? defaults.model ?? "—",
                         ParamProvenance.layer(\.model, node: def.params, defaults: defaults))
                paramRow("effort", (def.params.effort ?? defaults.effort)?.rawValue ?? "—",
                         ParamProvenance.layer(\.effort, node: def.params, defaults: defaults))
                paramRow("permission", (def.params.permissionMode ?? defaults.permissionMode)?.rawValue ?? "default",
                         ParamProvenance.layer(\.permissionMode, node: def.params, defaults: defaults))
            }
        }
    }

    private func paramRow(_ key: String, _ value: String, _ layer: ParamLayer) -> some View {
        HStack {
            Text(key).font(.caption).foregroundStyle(Theme.textSecondary)
            Spacer()
            Text(value).font(.caption).foregroundStyle(Theme.textPrimary)
            Text(WorkflowStatus.badge(layer)).font(.caption2).pill()
        }
        .padding(.vertical, 5)
        .overlay(Rectangle().fill(Theme.stroke).frame(height: 1), alignment: .bottom)
    }

    @ViewBuilder private func bindings(_ nr: NodeRun) -> some View {
        if let def = nodeDef {
            if !def.inputs.isEmpty {
                Text("Inputs").font(.caption2).foregroundStyle(Theme.textTertiary)
                ForEach(def.inputs.sorted(by: { $0.key < $1.key }), id: \.key) { name, binding in
                    HStack {
                        Text(name).font(.caption).foregroundStyle(Theme.textSecondary)
                        Spacer()
                        Text(binding.from).font(.caption2).foregroundStyle(Theme.textTertiary)
                    }
                }
            }
            if !def.outputs.isEmpty {
                Text("Outputs").font(.caption2).foregroundStyle(Theme.textTertiary).padding(.top, 4)
                ForEach(def.outputs.sorted(by: { $0.key < $1.key }), id: \.key) { name, glob in
                    HStack {
                        Text(name).font(.caption).foregroundStyle(Theme.textSecondary)
                        Spacer()
                        Text(nr.artifacts[name].map { ($0 as NSString).lastPathComponent } ?? glob)
                            .font(.caption2).foregroundStyle(Theme.textTertiary)
                    }
                }
            }
        }
    }

    private var gateBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Manual gate — review before proceeding", systemImage: "hand.raised.fill")
                .font(.caption).foregroundStyle(Theme.warn)
            HStack {
                Button("Approve", action: onApprove).buttonStyle(.helmPrimary)
                Button("Reject", action: onReject).buttonStyle(.helmSoft(Theme.danger))
            }
        }
        .padding(11)
        .background(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
            .fill(Theme.warn.opacity(0.09)))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
            .stroke(Theme.warn.opacity(0.35), lineWidth: 1))
    }
}
```

- [ ] **Step 2: Build**

Run: `swift build`
Expected: build succeeds.

- [ ] **Step 3: Commit**

```bash
git add Sources/Helm/Views/Workflow/NodeInspectorView.swift
git commit -m "feat(workflow-ui): node inspector with params, bindings, gate controls"
```

---

## Task 8: Run view (header + canvas + inspector)

**Files:**
- Create: `Sources/Helm/Views/Workflow/WorkflowRunView.swift`

- [ ] **Step 1: Write the run view**

Create `Sources/Helm/Views/Workflow/WorkflowRunView.swift`:

```swift
import SwiftUI
import HelmCore

/// The shared run view: header + layered graph + node inspector. Used by both the
/// per-project Workflows tab and mission control. Reads live state from AppState.
struct WorkflowRunView: View {
    @Environment(AppState.self) private var app
    let runID: UUID
    @State private var selected: String?

    private var run: WorkflowRun? { app.workflows.run(id: runID) }
    private var document: WorkflowDocument? { app.workflows.document(for: runID) }

    var body: some View {
        if let run {
            VStack(spacing: 0) {
                header(run)
                Divider().overlay(Theme.stroke)
                HStack(spacing: 0) {
                    WorkflowGraphCanvas(run: run, nodes: document?.nodes ?? [], selected: $selected)
                        .frame(maxWidth: .infinity)
                    if let sel = selected ?? document?.nodes.first?.id {
                        Divider().overlay(Theme.stroke)
                        NodeInspectorView(
                            run: run, document: document, nodeID: sel,
                            onApprove: { app.workflows.approveGate(runID: runID, nodeID: sel) },
                            onReject: { app.workflows.rejectGate(runID: runID, nodeID: sel) },
                            onOpenSession: { app.openSession(projectID: projectID(run), sessionID: $0) })
                            .frame(width: 280)
                    }
                }
            }
            .onAppear { if selected == nil { selected = document?.nodes.first?.id } }
        } else {
            ContentUnavailableView("Run not found", systemImage: "questionmark.folder")
        }
    }

    private func projectID(_ run: WorkflowRun) -> UUID {
        app.workspace.spaces.flatMap(\.projects).first { run.runDir.hasPrefix($0.path) }?.id
            ?? AppState.assistantID
    }

    private func header(_ run: WorkflowRun) -> some View {
        let done = run.nodeRuns.filter { $0.status == .succeeded }.count
        return HStack(spacing: 12) {
            Text(run.workflowName).font(.headline).foregroundStyle(Theme.textPrimary)
            Text(String(describing: run.status)).font(.caption).pill(WorkflowStatus.runColor(run.status))
            Text("\(done) / \(run.nodeRuns.count) nodes").font(.caption)
                .foregroundStyle(Theme.textSecondary).monospacedDigit()
            Spacer()
            if run.status == .running || run.status == .paused {
                Button("Cancel") { app.workflows.cancelRun(runID: runID) }
                    .buttonStyle(.helmSoft(Theme.danger))
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(Theme.surface)
    }
}
```

- [ ] **Step 2: Build**

Run: `swift build`
Expected: build succeeds.

- [ ] **Step 3: Commit**

```bash
git add Sources/Helm/Views/Workflow/WorkflowRunView.swift
git commit -m "feat(workflow-ui): run view composing header + canvas + inspector"
```

---

## Task 9: Launch sheet + start entry point

**Files:**
- Create: `Sources/Helm/Views/Workflow/WorkflowLaunchSheet.swift`
- Modify: `Sources/Helm/AppState.swift`

- [ ] **Step 1: Add launch + list helpers to `AppState`**

In `Sources/Helm/AppState.swift`, add (near the Phase 1B `startWorkflow(named:...)`, which this supersedes — you may leave the old one or remove it; nothing else calls it):

```swift
    /// Workflows available to launch from a project's tab: project › space › global.
    func availableWorkflows(forProject project: Project) -> [WorkflowLocation] {
        let spaceID = workspace.spaces.first { $0.projects.contains { $0.id == project.id } }?.id
        let scopes = WorkflowScopes(supportDir: WorkflowScopes.supportDir(),
                                    spaceID: spaceID, projectPath: project.path)
        return WorkflowResolver(globalDir: scopes.globalDir,
                                spaceDir: scopes.spaceDir, projectDir: scopes.projectDir).list()
    }

    /// Workflows available from mission control: global + every space (project-scoped
    /// workflows are launched from their project's tab).
    func availableWorkflowsForMissionControl() -> [WorkflowLocation] {
        let base = WorkflowScopes.supportDir()
        var out = WorkflowResolver(globalDir: base.appendingPathComponent("workflows"),
                                   spaceDir: nil, projectDir: nil).list()
        for space in workspace.spaces {
            let dir = base.appendingPathComponent("spaces/\(space.id.uuidString)/workflows")
            // Pass as spaceDir so the resolver tags these `.space` itself — the
            // WorkflowLocation memberwise init is internal to HelmCore, so we must
            // not construct one here.
            out += WorkflowResolver(globalDir: nil, spaceDir: dir, projectDir: nil).list()
        }
        // De-dup by name, most-specific scope (space) winning over global.
        var byName: [String: WorkflowLocation] = [:]
        for loc in out where byName[loc.name] == nil || loc.scope > byName[loc.name]!.scope {
            byName[loc.name] = loc
        }
        return byName.values.sorted { $0.name < $1.name }
    }

    /// Projects a workflow may run in: project → its own project; space → that
    /// space's projects; global → all projects.
    func eligibleProjects(for location: WorkflowLocation) -> [Project] {
        switch location.scope {
        case .global: return workspace.spaces.flatMap(\.projects)
        case .space:
            // Space workflows live under spaces/<id>/workflows; match the space by path.
            let spaceID = location.url.pathComponents.dropLast(2).last.flatMap { UUID(uuidString: $0) }
            return workspace.spaces.first { $0.id == spaceID }?.projects ?? workspace.spaces.flatMap(\.projects)
        case .project:
            return workspace.spaces.flatMap(\.projects).filter { location.url.path.hasPrefix($0.path) }
        }
    }

    /// Run the *selected* workflow file in the chosen project (no re-resolution by name).
    /// No navigation here — the sheet is always presented from a workflows surface
    /// (tab or mission control) that observes `workflows.runs` and shows the new run.
    func startWorkflow(_ location: WorkflowLocation, in project: Project, inputs: [String: String]) {
        guard let yaml = try? String(contentsOf: location.url, encoding: .utf8),
              let document = try? WorkflowParser.parse(yaml: yaml) else { return }
        workflows.startRun(document: document,
                           projectRoot: URL(fileURLWithPath: project.path), inputs: inputs)
    }
```

- [ ] **Step 2: Write the sheet**

Create `Sources/Helm/Views/Workflow/WorkflowLaunchSheet.swift`:

```swift
import SwiftUI
import HelmCore

/// Pick a workflow (scope-badged), choose a target project for space/global
/// workflows, fill params, and start a run.
struct WorkflowLaunchSheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss

    let locations: [WorkflowLocation]
    /// Pre-selected target (the current project when opened from a project tab).
    let defaultProject: Project?

    @State private var selectedLocation: WorkflowLocation?
    @State private var targetProject: Project?
    @State private var params: [RunInput] = []
    @State private var values: [String: String] = [:]

    private var needsProjectPick: Bool { (selectedLocation?.scope ?? .project) != .project }
    private var eligible: [Project] { selectedLocation.map { app.eligibleProjects(for: $0) } ?? [] }

    private var canStart: Bool {
        guard selectedLocation != nil, resolvedProject != nil else { return false }
        return params.filter(\.required).allSatisfy { !(values[$0.name] ?? "").isEmpty }
    }
    private var resolvedProject: Project? {
        if needsProjectPick { return targetProject }
        return eligible.first ?? defaultProject
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack { Text("Start a workflow").font(.headline); Spacer() }
                .padding(14).background(Theme.surface)
            Divider().overlay(Theme.stroke)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    section("Choose a workflow")
                    ForEach(locations, id: \.url) { loc in workflowRow(loc) }

                    if needsProjectPick {
                        section("Run in project")
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                ForEach(eligible) { proj in projectChip(proj) }
                            }
                        }
                    }

                    if !params.isEmpty {
                        section("Parameters")
                        ForEach(params, id: \.name) { p in
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 6) {
                                    Text(p.name).font(.caption).foregroundStyle(Theme.textSecondary)
                                    if p.required { Text("• required").font(.caption2).foregroundStyle(Theme.warn) }
                                }
                                TextField(p.prompt, text: binding(p.name))
                                    .textFieldStyle(.roundedBorder)
                            }
                        }
                    }
                }
                .padding(15)
            }
            Divider().overlay(Theme.stroke)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.helmSoft)
                Button("Start run") { start() }.buttonStyle(.helmPrimary).disabled(!canStart)
            }.padding(14).background(Theme.surface)
        }
        .frame(width: 540, height: 520)
        .background(Theme.bg)
        .onAppear { if selectedLocation == nil, let first = locations.first { select(first) } }
    }

    private func binding(_ key: String) -> Binding<String> {
        Binding(get: { values[key] ?? "" }, set: { values[key] = $0 })
    }

    private func select(_ loc: WorkflowLocation) {
        selectedLocation = loc
        targetProject = defaultProject.flatMap { d in app.eligibleProjects(for: loc).first { $0.id == d.id } }
            ?? app.eligibleProjects(for: loc).first
        if let yaml = try? String(contentsOf: loc.url, encoding: .utf8),
           let doc = try? WorkflowParser.parse(yaml: yaml) {
            params = doc.params
        } else { params = [] }
    }

    private func start() {
        guard let loc = selectedLocation, let proj = resolvedProject else { return }
        app.startWorkflow(loc, in: proj, inputs: values)
        dismiss()
    }

    private func section(_ t: String) -> some View {
        Text(t.uppercased()).font(.caption2).tracking(0.6).foregroundStyle(Theme.textTertiary)
    }

    private func workflowRow(_ loc: WorkflowLocation) -> some View {
        let isSel = selectedLocation?.url == loc.url
        return HStack(spacing: 10) {
            Image(systemName: "sparkles").foregroundStyle(Theme.accent)
            Text(loc.name).font(.callout.weight(.medium)).foregroundStyle(Theme.textPrimary)
            Text(loc.scope.rawValue).font(.caption2).pill(scopeColor(loc.scope))
            Spacer()
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
            .stroke(isSel ? Theme.accent : Theme.stroke, lineWidth: isSel ? 2 : 1))
        .contentShape(Rectangle())
        .onTapGesture { select(loc) }
    }

    private func projectChip(_ proj: Project) -> some View {
        let isSel = targetProject?.id == proj.id
        return Text(proj.name).font(.caption)
            .padding(.horizontal, 11).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
                .stroke(isSel ? Theme.accent : Theme.stroke, lineWidth: isSel ? 2 : 1))
            .onTapGesture { targetProject = proj }
    }

    private func scopeColor(_ s: WorkflowScope) -> Color {
        switch s { case .global: return Theme.accent; case .space: return Theme.warn; case .project: return Theme.running }
    }
}
```

- [ ] **Step 3: Build**

Run: `swift build`
Expected: build succeeds. (If `WorkflowScope` isn't `Comparable`/`rawValue`-backed as used, check `WorkflowResolver.swift` and adjust `scopeColor`/dedup to the actual API — `WorkflowScope` is `enum WorkflowScope: String … Comparable`.)

- [ ] **Step 4: Commit**

```bash
git add Sources/Helm/Views/Workflow/WorkflowLaunchSheet.swift Sources/Helm/AppState.swift
git commit -m "feat(workflow-ui): launch sheet with target-project picker + start entry point"
```

---

## Task 10: Per-project Workflows tab

**Files:**
- Create: `Sources/Helm/Views/Workflow/WorkflowsTabView.swift`
- Modify: `Sources/Helm/AppState.swift` (DetailTab)
- Modify: `Sources/Helm/Views/ProjectDetailView.swift`

- [ ] **Step 1: Add the `.workflows` tab to `DetailTab`**

In `Sources/Helm/AppState.swift`, in the `DetailTab` enum, add the case (after `.superpowers`, before `.editor`):

```swift
        case superpowers = "Superpowers"
        case workflows = "Workflows"
        case editor = "Editor"
```

and its symbol in the `symbol` switch:

```swift
            case .superpowers: return "sparkles"
            case .workflows: return "point.3.connected.trianglepath.dotted"
            case .editor: return "pencil.and.outline"
```

- [ ] **Step 2: Write the tab view**

Create `Sources/Helm/Views/Workflow/WorkflowsTabView.swift`:

```swift
import SwiftUI
import HelmCore

/// Per-project Workflows tab: runs list (left) | run view (right), plus New run.
struct WorkflowsTabView: View {
    @Environment(AppState.self) private var app
    let project: Project
    @State private var selectedRun: UUID?
    @State private var showLaunch = false

    private var runs: [WorkflowRun] {
        app.workflows.runs(inProject: project.path).sorted { $0.startedAt > $1.startedAt }
    }

    var body: some View {
        HSplitView {
            runList.frame(minWidth: 240, idealWidth: 300, maxWidth: 420)
            detail.frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.bg)
        .toolbar {
            ToolbarItem { Button { showLaunch = true } label: { Label("New run", systemImage: "plus") } }
        }
        .sheet(isPresented: $showLaunch) {
            WorkflowLaunchSheet(locations: app.availableWorkflows(forProject: project), defaultProject: project)
        }
        .onAppear { if selectedRun == nil { selectedRun = runs.first?.id } }
    }

    @ViewBuilder private var runList: some View {
        if runs.isEmpty {
            ContentUnavailableView {
                Label("No runs yet", systemImage: "point.3.connected.trianglepath.dotted")
            } description: { Text("Start one with New run.") } actions: {
                Button("New run") { showLaunch = true }.buttonStyle(.helmPrimary)
            }
            .background(Theme.sidebar)
        } else {
            List(selection: $selectedRun) {
                ForEach(runs) { run in RunRow(run: run).tag(run.id) }
            }
            .listStyle(.sidebar).background(Theme.sidebar)
        }
    }

    @ViewBuilder private var detail: some View {
        if let id = selectedRun ?? runs.first?.id {
            WorkflowRunView(runID: id)
        } else {
            ContentUnavailableView("Select a run", systemImage: "point.3.connected.trianglepath.dotted")
        }
    }
}

/// A row in a runs list — reused by the tab and mission control.
struct RunRow: View {
    let run: WorkflowRun
    var body: some View {
        HStack(spacing: 8) {
            StatusDot(color: WorkflowStatus.runColor(run.status), glow: run.status == .running)
            VStack(alignment: .leading, spacing: 2) {
                Text(run.workflowName).font(.callout.weight(.medium)).foregroundStyle(Theme.textPrimary)
                Text("\(run.nodeRuns.filter { $0.status == .succeeded }.count)/\(run.nodeRuns.count) · \(String(describing: run.status))")
                    .font(.caption2).foregroundStyle(Theme.textSecondary)
            }
        }
    }
}
```

- [ ] **Step 3: Render it in `ProjectDetailView`**

In `Sources/Helm/Views/ProjectDetailView.swift`, in the `content` switch, add a case (after `.superpowers`):

```swift
            case .superpowers:
                SuperpowersView(project: project)
            case .workflows:
                WorkflowsTabView(project: project)
            case .editor:
                Color.clear
```

- [ ] **Step 4: Build**

Run: `swift build`
Expected: build succeeds (the `DetailTab` switch stays exhaustive).

- [ ] **Step 5: Commit**

```bash
git add Sources/Helm/Views/Workflow/WorkflowsTabView.swift Sources/Helm/AppState.swift Sources/Helm/Views/ProjectDetailView.swift
git commit -m "feat(workflow-ui): per-project Workflows tab"
```

---

## Task 11: Top-level mission control

**Files:**
- Create: `Sources/Helm/Views/Workflow/WorkflowsMissionControlView.swift`
- Modify: `Sources/Helm/AppState.swift` (Selection)
- Modify: `Sources/Helm/Views/SidebarView.swift`
- Modify: `Sources/Helm/Views/ContentView.swift`

- [ ] **Step 1: Add the `.workflows` selection case**

In `Sources/Helm/AppState.swift`, in the `Selection` enum:

```swift
    enum Selection: Hashable {
        case dashboard
        case workflows
        case space(UUID)
        case project(UUID)
    }
```

- [ ] **Step 2: Write mission control**

Create `Sources/Helm/Views/Workflow/WorkflowsMissionControlView.swift`:

```swift
import SwiftUI
import HelmCore

/// Top-level mission control: every run across all projects/spaces | run view.
struct WorkflowsMissionControlView: View {
    @Environment(AppState.self) private var app
    @State private var selectedRun: UUID?
    @State private var showLaunch = false

    private var runs: [WorkflowRun] { app.workflows.runs.sorted { $0.startedAt > $1.startedAt } }

    var body: some View {
        HSplitView {
            runList.frame(minWidth: 260, idealWidth: 320, maxWidth: 440)
            detail.frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.bg)
        .toolbar {
            ToolbarItem { Button { showLaunch = true } label: { Label("New run", systemImage: "plus") } }
        }
        .sheet(isPresented: $showLaunch) {
            WorkflowLaunchSheet(locations: app.availableWorkflowsForMissionControl(), defaultProject: nil)
        }
        .onAppear { if selectedRun == nil { selectedRun = runs.first?.id } }
    }

    @ViewBuilder private var runList: some View {
        if runs.isEmpty {
            ContentUnavailableView {
                Label("No workflow runs", systemImage: "point.3.connected.trianglepath.dotted")
            } description: { Text("Start one with New run.") } actions: {
                Button("New run") { showLaunch = true }.buttonStyle(.helmPrimary)
            }
            .background(Theme.sidebar)
        } else {
            List(selection: $selectedRun) {
                ForEach(runs) { run in RunRow(run: run).tag(run.id) }
            }
            .listStyle(.sidebar).background(Theme.sidebar)
        }
    }

    @ViewBuilder private var detail: some View {
        if let id = selectedRun ?? runs.first?.id {
            WorkflowRunView(runID: id)
        } else {
            ContentUnavailableView("Select a run", systemImage: "point.3.connected.trianglepath.dotted")
        }
    }
}
```

- [ ] **Step 3: Add the sidebar nav row**

In `Sources/Helm/Views/SidebarView.swift`, after the "Chat with Oscar" `navRow` (before the `ForEach(app.workspace.spaces)`):

```swift
                    navRow(title: "Workflows", systemImage: "point.3.connected.trianglepath.dotted",
                           selected: app.selection == .workflows) {
                        app.selection = .workflows
                    }
```

- [ ] **Step 4: Render it in `ContentView`**

In `Sources/Helm/Views/ContentView.swift`, in the `switch app.selection`, add a case (after `.dashboard`):

```swift
                case .dashboard, .none:
                    DashboardView()
                case .workflows:
                    WorkflowsMissionControlView()
                case .space(let id):
```

- [ ] **Step 5: Build + full test suite**

Run: `swift build && swift test 2>&1 | tail -3`
Expected: build succeeds; all tests pass (the new HelmCore units + existing suite, ~156 tests).

- [ ] **Step 6: Manual smoke check (documented)**

With a debug build: open a project → **Workflows** tab → **New run** → pick `new-feature`, fill `feature`, Start. Confirm a run appears, the `spec` node shows `running`, its session is openable, and on the Stop hook the run advances to the `plan` gate where **Approve** launches `plan`. Then open the top-level **Workflows** sidebar entry and confirm the same run is listed. (This exercises the whole 1A→1C stack; there is no snapshot-test harness.)

- [ ] **Step 7: Commit**

```bash
git add Sources/Helm/Views/Workflow/WorkflowsMissionControlView.swift Sources/Helm/AppState.swift Sources/Helm/Views/SidebarView.swift Sources/Helm/Views/ContentView.swift
git commit -m "feat(workflow-ui): top-level mission-control surface"
```

---

## Self-Review

**Spec coverage:**
- Run view (header/canvas/inspector) → Tasks 6-8 ✓
- Layered graph (pick A), pure + tested → Task 1 ✓
- Param provenance badges, pure + tested → Task 2 ✓
- Gate approve/reject in inspector → Task 7 (calls `approveGate`/`rejectGate`) ✓
- Node → session via existing `openSession` → Tasks 5 (openable) + 7/8 (wire) ✓
- Cancel → Tasks 3 (`cancelRun`) + 8 (header button) ✓
- Launch sheet + target-project picker (project→own, space→space's projects, global→all; mission control always requires target; runs the selected file, no re-resolution) → Task 9 ✓
- Per-project Workflows tab → Task 10 ✓
- Top-level mission control → Task 11 ✓
- Live updates via `@Observable runs` → every view reads `app.workflows.*` ✓
- Manager support (`document(for:)`, `cancelRun`, `runs(inProject:)`) → Task 3 ✓
- Deferred (budget meter, Pause, `⚙ proposed`, editing) → not built ✓

**Placeholder scan:** none — every step has complete code + an exact command. App/SwiftUI tasks are gated by `swift build` + a documented manual check (no snapshot infra), consistent with Phase 1B's app-glue task.

**Type consistency:** `GridPosition`/`WorkflowGraphLayout.layout` (T1) used by the canvas (T6). `ParamLayer`/`ParamProvenance.layer` (T2) used by `WorkflowStatus.badge` (T4) + inspector (T7). `WorkflowManager.document(for:)`/`cancelRun`/`runs(inProject:)` (T3) used by T8/T10/T11. `WorkflowStatus` (T4) used by T6/T7/T8/T10/T11. `recordWorkflowSession`/`onLaunched` (T5) enable `openSession` in T8. `AppState.startWorkflow(_:in:inputs:)`/`availableWorkflows*`/`eligibleProjects` (T9) used by T10/T11 sheets. `DetailTab.workflows` (T10) + `Selection.workflows` (T11) match their switches. `WorkflowLocation`/`WorkflowScope`/`RunInput`/`NodeDef`/`WorkflowRun`/`NodeRun` are the Phase 1A/1B types, used as defined.

**Note for the implementer:** verify `WorkflowScope` and `WorkflowLocation` against `Sources/HelmCore/Workflow/WorkflowResolver.swift` before Task 9 — the plan assumes `WorkflowScope: String, Comparable` with `.global/.space/.project` and `WorkflowLocation(name:scope:url:)`. If the initializer/enum differs, adjust the `availableWorkflowsForMissionControl` dedup and `scopeColor` accordingly (mechanical).

---

## Execution Handoff

After Plan 1C is green and manually smoke-checked, the workflow engine's Phase 1 is complete (declarative workflows, real sessions, gates, file hand-off, run UI + mission control). Remaining roadmap: **Phase 2** — the dynamic orchestrator (`.orchestrator`/`.workflow` node types, sub-graph materialization, budget projection/enforcement, worktree-isolated parallel agents), plus the tracked engine follow-up (a launch-failure `EngineEvent` so a node can't wedge in `.running`). **Phase 3** — the visual graph editor.
