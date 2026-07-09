import SwiftUI
import HelmCore

/// The shared run view: header + layered graph + node inspector. Used by both the
/// per-project Workflows tab and mission control. Reads live state from AppState.
struct WorkflowRunView: View {
    @Environment(AppState.self) private var app
    let runID: UUID
    @State private var selected: String?
    @State private var subtreeTokens = 0
    private let tokenTimer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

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
                            onRevise: { app.workflows.reviseGate(runID: runID, nodeID: sel, feedback: $0) },
                            onOpenSession: { app.openSession(projectID: projectID(run), sessionID: $0) },
                            teamProjection: app.workflows.teamAgentProjection(runID: runID, nodeID: sel))
                            .id(sel)   // reset per-node inspector @State (e.g. Revise feedback) on selection change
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
        project(run)?.id ?? AppState.assistantID
    }

    private func project(_ run: WorkflowRun) -> Project? {
        app.workspace.spaces.flatMap(\.projects)
            .first { run.runDir.hasPrefix($0.path + "/.helm/runs/") }
    }

    /// Sum tokens across every session in the run's subtree (transcripts are named by session id).
    private func computeSubtreeTokens(_ run: WorkflowRun) -> Int {
        guard let project = project(run) else { return 0 }
        let dir = project.transcriptDirectory
        let sessionIDs = app.workflows.subtreeRunIDs(run.id)
            .compactMap { app.workflows.run(id: $0) }
            .flatMap(\.nodeRuns).flatMap(\.sessionIDs)
        return WorkflowBudgetUsage.subtreeTokens(sessionIDs: sessionIDs) {
            dir.appendingPathComponent("\($0).jsonl")
        }
    }

    private func fmt(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 1_000 { return String(format: "%.0fK", Double(n) / 1_000) }
        return "\(n)"
    }

    private func agentColor(_ used: Int, _ cap: Int) -> Color {
        let r = cap > 0 ? Double(used) / Double(cap) : 0
        return r >= 0.9 ? Theme.danger : (r >= 0.7 ? Theme.warn : Theme.accent)
    }

    private func header(_ run: WorkflowRun) -> some View {
        let done = run.nodeRuns.filter { $0.status == .succeeded }.count
        let usage = app.workflows.agentUsage(run.id)
        let tokenCap = document?.defaults.budget?.tokens
        return HStack(spacing: 12) {
            Text(run.workflowName).font(.headline).foregroundStyle(Theme.textPrimary)
            Text(WorkflowStatus.runLabel(run.status)).font(.caption).pill(WorkflowStatus.runColor(run.status))
            Text("\(done) / \(run.nodeRuns.count) nodes").font(.caption)
                .foregroundStyle(Theme.textSecondary).monospacedDigit()

            if let cap = usage.cap {
                Text("● \(usage.used) / \(cap) agents").font(.caption).monospacedDigit()
                    .foregroundStyle(agentColor(usage.used, cap))
            }
            if subtreeTokens > 0 || tokenCap != nil {
                Text(tokenCap.map { "\(fmt(subtreeTokens)) / \(fmt($0)) tok" } ?? "\(fmt(subtreeTokens)) tok")
                    .font(.caption).monospacedDigit().foregroundStyle(Theme.textSecondary)
            }
            if let err = run.error {
                Text(err).font(.caption).foregroundStyle(Theme.danger).lineLimit(1)
            }

            Spacer()
            if run.status == .running || run.status == .paused {
                Button("Cancel") { app.workflows.cancelRun(runID: runID) }
                    .buttonStyle(.helmSoft(Theme.danger))
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(Theme.surface)
        .onReceive(tokenTimer) { _ in
            if run.status == .running || run.status == .paused {
                subtreeTokens = computeSubtreeTokens(run)
            }
        }
        .onAppear { subtreeTokens = computeSubtreeTokens(run) }
    }
}
