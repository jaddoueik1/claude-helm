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
                    WorkflowGraphCanvas(
                        run: run, nodes: document?.nodes ?? [], selected: $selected,
                        childRun: { app.workflows.run(id: $0) },
                        childNodes: { app.workflows.document(for: $0)?.nodes }
                    )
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
            WorkflowEmptyState(
                "Run not found",
                message: "It may have been cancelled or deleted.",
                glyph: .symbol(name: "questionmark.folder", tint: Theme.textTertiary)
            )
        }
    }

    private func projectID(_ run: WorkflowRun) -> UUID {
        app.workspace.spaces.flatMap(\.projects)
            .first { run.runDir.hasPrefix($0.path + "/.helm/runs/") }?.id
            ?? AppState.assistantID
    }

    private func header(_ run: WorkflowRun) -> some View {
        let done = run.nodeRuns.filter { $0.status == .succeeded }.count
        return HStack(spacing: 12) {
            Text(run.workflowName).font(.headline).foregroundStyle(Theme.textPrimary)
            Text(WorkflowStatus.runLabel(run.status)).font(.caption).pill(WorkflowStatus.runColor(run.status))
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
