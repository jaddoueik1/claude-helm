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
            .listStyle(.sidebar).scrollContentBackground(.hidden).background(Theme.sidebar)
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
