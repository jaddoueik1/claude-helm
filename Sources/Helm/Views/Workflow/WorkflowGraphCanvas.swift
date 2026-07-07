import SwiftUI
import HelmCore

/// Read-only layered node graph for a run. Positions come from the pure
/// `WorkflowGraphLayout`; each node is a status-coloured card; edges follow `needs`.
/// A `.workflow` node whose child run/definition are resolvable (via `childRun`/
/// `childNodes`) renders that child graph inline, beneath its card, collapsible.
struct WorkflowGraphCanvas: View {
    let run: WorkflowRun
    let nodes: [NodeDef]                 // definition structure (from manager.document(for:))
    @Binding var selected: String?

    /// Resolve a `.workflow` node's nested run/definition. Default no-ops so existing
    /// callers/previews (and the one-level-deep inner render) keep compiling unchanged.
    var childRun: (UUID) -> WorkflowRun? = { _ in nil }
    var childNodes: (UUID) -> [NodeDef]? = { _ in nil }

    @State private var collapsed: Set<String> = []

    private let cellW: CGFloat = 172
    private let cellH: CGFloat = 84
    private let nestedGap: CGFloat = 14
    private let nestedPadding: CGFloat = 12

    private var positions: [String: GridPosition] { WorkflowGraphLayout.layout(nodes: nodes) }

    private func point(_ p: GridPosition) -> CGPoint {
        CGPoint(x: CGFloat(p.column) * cellW + cellW / 2 + 24,
                y: CGFloat(p.row) * cellH + cellH / 2 + 24)
    }

    /// The child run + its node definitions, if `node` is a `.workflow` node whose
    /// nested run has started and whose definition is resolvable. `nil` otherwise —
    /// including for a `.workflow` node that hasn't launched its child yet.
    private func nestedGraph(for node: NodeDef, _ nr: NodeRun) -> (run: WorkflowRun, nodes: [NodeDef])? {
        guard node.type == .workflow || node.type == .orchestrator,
              let childID = nr.childRunID,
              let cRun = childRun(childID), let cNodes = childNodes(childID), !cNodes.isEmpty
        else { return nil }
        return (cRun, cNodes)
    }

    private func nestedBoxSize(_ childDefs: [NodeDef]) -> CGSize {
        let size = WorkflowGraphLayout.gridSize(nodes: childDefs)
        let w = CGFloat(size.columns) * cellW + nestedPadding * 2
        let h = CGFloat(size.rows) * cellH + nestedPadding * 2
        return CGSize(width: min(w, 640), height: min(h, 420))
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
                        if let graph = nestedGraph(for: node, nr), !collapsed.contains(node.id) {
                            let boxSize = nestedBoxSize(graph.nodes)
                            nestedBox(graph.run, graph.nodes, size: boxSize)
                                .position(x: point(p).x,
                                          y: point(p).y + cellH / 2 + boxSize.height / 2 + nestedGap)
                        }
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
        let width = CGFloat(cols) * cellW + 64
        var height = CGFloat(rows) * cellH + 64
        // Extend to fit any expanded nested box hanging below its node so the
        // scroll content isn't clipped (a dense parent graph may still overlap
        // visually beneath an expanded box — acceptable for this one-level-deep view).
        for node in nodes {
            guard let p = pos[node.id], let nr = run.nodeRun(id: node.id),
                  let graph = nestedGraph(for: node, nr), !collapsed.contains(node.id)
            else { continue }
            let boxSize = nestedBoxSize(graph.nodes)
            let bottom = point(p).y + cellH / 2 + nestedGap + boxSize.height + 24
            height = max(height, bottom)
        }
        return CGSize(width: width, height: height)
    }

    @ViewBuilder
    private func nodeCard(_ node: NodeDef, _ nr: NodeRun) -> some View {
        let isSel = selected == node.id
        let expandable = nestedGraph(for: node, nr) != nil
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 7) {
                StatusDot(color: WorkflowStatus.color(nr.status), glow: nr.status == .running)
                Text(node.id).font(.callout.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                if expandable {
                    Button {
                        if collapsed.contains(node.id) { collapsed.remove(node.id) }
                        else { collapsed.insert(node.id) }
                    } label: {
                        Image(systemName: collapsed.contains(node.id) ? "chevron.right" : "chevron.down")
                            .font(.caption2.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.textTertiary)
                }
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

    @ViewBuilder
    private func nestedBox(_ cRun: WorkflowRun, _ cNodes: [NodeDef], size: CGSize) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.turn.down.right").font(.caption2).foregroundStyle(Theme.textTertiary)
                Text(cRun.workflowName).font(.caption.weight(.medium)).foregroundStyle(Theme.textSecondary)
                Spacer()
                Text(WorkflowStatus.runLabel(cRun.status)).font(.caption2).foregroundStyle(Theme.textTertiary)
            }
            // Nested-node selection is LOCAL to the box for now: the shared NodeInspectorView resolves
            // ids against the parent run only, and child/parent node ids can collide. Full nested drill-in
            // (open the child node's session / inspect it) needs selection scoped to (runID, nodeID) —
            // tracked as a follow-up.
            WorkflowGraphCanvasInner(run: cRun, nodes: cNodes)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(nestedPadding)
        .frame(width: size.width, height: size.height)
        .background(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
            .fill(Theme.surface.opacity(0.6)))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
            .stroke(Theme.stroke, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous))
    }
}

/// Plain one-level-deep graph renderer (edges + status cards), with no nested-box or
/// collapse logic — used by `WorkflowGraphCanvas` to draw a `.workflow` node's child
/// graph inline. A nested `.workflow` node *inside* this inner view renders as a plain
/// card; deeper inlining is out of scope.
private struct WorkflowGraphCanvasInner: View {
    let run: WorkflowRun
    let nodes: [NodeDef]
    /// Local highlight only — deliberately NOT bound to the parent canvas's `selected`.
    /// The shared NodeInspectorView resolves ids against the parent run, and child/parent
    /// node ids can collide, so a nested tap must never write the parent's selection.
    @State private var selected: String?

    private let cellW: CGFloat = 152
    private let cellH: CGFloat = 72

    private var positions: [String: GridPosition] { WorkflowGraphLayout.layout(nodes: nodes) }

    private func point(_ p: GridPosition) -> CGPoint {
        CGPoint(x: CGFloat(p.column) * cellW + cellW / 2 + 12,
                y: CGFloat(p.row) * cellH + cellH / 2 + 12)
    }

    var body: some View {
        let pos = positions
        ScrollView([.horizontal, .vertical]) {
            ZStack(alignment: .topLeading) {
                Path { path in
                    for node in nodes {
                        guard let to = pos[node.id] else { continue }
                        for dep in node.needs {
                            guard let from = pos[dep] else { continue }
                            path.move(to: CGPoint(x: point(from).x + cellW / 2 - 10, y: point(from).y))
                            path.addLine(to: CGPoint(x: point(to).x - cellW / 2 + 10, y: point(to).y))
                        }
                    }
                }
                .stroke(Theme.stroke, lineWidth: 1.25)

                ForEach(nodes, id: \.id) { node in
                    if let p = pos[node.id], let nr = run.nodeRun(id: node.id) {
                        card(node, nr).position(point(p))
                    }
                }
            }
            .frame(width: size(pos).width, height: size(pos).height, alignment: .topLeading)
        }
    }

    private func size(_ pos: [String: GridPosition]) -> CGSize {
        let cols = (pos.values.map(\.column).max() ?? 0) + 1
        let rows = (pos.values.map(\.row).max() ?? 0) + 1
        return CGSize(width: CGFloat(cols) * cellW + 24, height: CGFloat(rows) * cellH + 24)
    }

    @ViewBuilder
    private func card(_ node: NodeDef, _ nr: NodeRun) -> some View {
        let isSel = selected == node.id
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                StatusDot(color: WorkflowStatus.color(nr.status), glow: nr.status == .running, size: 6)
                Text(node.id).font(.caption.weight(.semibold)).foregroundStyle(Theme.textPrimary)
                Spacer()
            }
            Text(WorkflowStatus.label(nr.status)).font(.caption2).foregroundStyle(Theme.textTertiary)
        }
        .padding(8)
        .frame(width: cellW - 16, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous).fill(Theme.surfaceHover))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
            .stroke(isSel ? Theme.accent : WorkflowStatus.color(nr.status).opacity(0.5),
                    lineWidth: isSel ? 2 : 1))
        .contentShape(Rectangle())
        .onTapGesture { selected = node.id }
    }
}
