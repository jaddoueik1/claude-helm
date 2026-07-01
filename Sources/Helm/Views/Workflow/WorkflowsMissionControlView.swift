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
            WorkflowEmptyState(
                "No workflow runs yet",
                message: "Chain Claude sessions into a repeatable pipeline.",
                actionTitle: "New run", action: { showLaunch = true }
            )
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
            WorkflowEmptyState(
                "Select a run",
                message: "Pick a run on the left to see its graph and nodes."
            )
        }
    }
}
