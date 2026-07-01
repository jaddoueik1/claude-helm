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
