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
    var secondaryTitle: String?
    var secondaryAction: (() -> Void)?

    init(_ title: String,
         message: String? = nil,
         glyph: WorkflowEmptyGlyph = .graph,
         actionTitle: String? = nil,
         action: (() -> Void)? = nil,
         secondaryTitle: String? = nil,
         secondaryAction: (() -> Void)? = nil) {
        self.title = title
        self.message = message
        self.glyph = glyph
        self.actionTitle = actionTitle
        self.action = action
        self.secondaryTitle = secondaryTitle
        self.secondaryAction = secondaryAction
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
            if let secondaryTitle, let secondaryAction {
                Button(secondaryTitle, action: secondaryAction)
                    .buttonStyle(.helmSoft)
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
