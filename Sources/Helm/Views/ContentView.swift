import SwiftUI
import HelmCore

struct ContentView: View {
    @Environment(AppState.self) private var app
    @State private var showNewSpace = false

    var body: some View {
        @Bindable var app = app
        NavigationSplitView {
            SidebarView(showNewSpace: $showNewSpace)
                .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 360)
        } detail: {
            Group {
                switch app.selection {
                case .dashboard, .none:
                    DashboardView()
                case .workflows:
                    WorkflowsMissionControlView()
                case .space(let id):
                    if let space = app.workspace.spaces.first(where: { $0.id == id }) {
                        SpaceGraphView(space: space).id(space.id)
                    } else {
                        ContentUnavailableView("Space not found", systemImage: "questionmark.folder")
                    }
                case .project(let id):
                    if id == AppState.assistantID {
                        ProjectDetailView(project: app.assistantProject)
                            .id(id)
                    } else if let project = app.workspace.project(withID: id) {
                        ProjectDetailView(project: project)
                            .id(project.id)
                    } else {
                        ContentUnavailableView("Project not found", systemImage: "questionmark.folder")
                    }
                }
            }
        }
        .sheet(isPresented: $showNewSpace) {
            NewSpaceSheet()
        }
        .onReceive(NotificationCenter.default.publisher(for: .helmNewSpace)) { _ in
            showNewSpace = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .helmNewSession)) { _ in
            if let project = app.selectedProject {
                app.startNewSession(project: project)
            }
        }
    }
}
