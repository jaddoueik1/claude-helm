import SwiftUI
import HelmCore

/// Per-project Workflows tab: runs list (left) | run view (right), plus New run.
struct WorkflowsTabView: View {
    @Environment(AppState.self) private var app
    let project: Project
    @State private var selectedRun: UUID?
    @State private var showLaunch = false
    @State private var showLibrary = false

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
            ToolbarItem {
                Menu {
                    Button { showLaunch = true } label: { Label("New run", systemImage: "play") }
                    Button { showLibrary = true } label: { Label("Manage workflows…", systemImage: "square.and.pencil") }
                } label: { Label("Workflows", systemImage: "plus") }
            }
        }
        .sheet(isPresented: $showLaunch) {
            WorkflowLaunchSheet(locations: app.availableWorkflows(forProject: project), defaultProject: project)
        }
        .sheet(isPresented: $showLibrary) {
            WorkflowLibrarySheet(locations: app.availableWorkflows(forProject: project), project: project)
        }
        .onAppear { if selectedRun == nil { selectedRun = runs.first?.id } }
    }

    @ViewBuilder private var runList: some View {
        if runs.isEmpty {
            VStack(spacing: 8) {
                WorkflowEmptyState(
                    "No runs in this project",
                    message: "Run a workflow here to orchestrate multi-session work.",
                    actionTitle: "New run", action: { showLaunch = true }
                )
                Button("or create a workflow") { showLibrary = true }
                    .buttonStyle(.helmSoft)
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
            WorkflowEmptyState(
                "Select a run",
                message: "Pick a run on the left to see its graph and nodes."
            )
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
