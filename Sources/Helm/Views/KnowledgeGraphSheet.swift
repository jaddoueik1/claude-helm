import SwiftUI
import HelmCore

/// Per-space knowledge graph: lists the project folders that get scanned, builds
/// the graph, and streams the build log live.
struct KnowledgeGraphSheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    let space: Space

    private var building: Bool { app.isBuildingKG(space: space) }
    private var status: KGStatus? { app.kgStatuses[space.id] }
    private var logLines: [String] { app.kgLogs[space.id] ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Label("Knowledge Graph", systemImage: "point.3.connected.trianglepath.dotted")
                    .font(.title2.bold())
                Text(space.name).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }
            }

            statusLine

            VStack(alignment: .leading, spacing: 4) {
                Text("Folders scanned — the projects added to this space")
                    .font(.caption.bold()).foregroundStyle(.secondary)
                if space.projects.isEmpty {
                    Text("No projects in this space yet. Add project folders in the sidebar.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(space.projects) { project in
                        Label(project.path, systemImage: project.exists ? "folder" : "folder.badge.questionmark")
                            .font(.caption.monospaced())
                            .foregroundStyle(project.exists ? Color.primary : Color.red)
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
            }

            HStack(spacing: 10) {
                Button {
                    app.buildKnowledgeGraph(space: space)
                } label: {
                    Label(status?.isBuilt == true ? "Rebuild graph" : "Build graph", systemImage: "hammer")
                }
                .disabled(building || space.projects.isEmpty || app.graphifyPath == nil)
                if building { ProgressView().controlSize(.small) }
                Spacer()
            }

            Text("Build log").font(.caption.bold()).foregroundStyle(.secondary)
            logView
        }
        .padding(20)
        .frame(width: 700, height: 580)
        .background(Theme.bg)
    }

    @ViewBuilder
    private var statusLine: some View {
        if let status, status.isBuilt {
            HStack(spacing: 12) {
                Label("\(status.nodes) nodes", systemImage: "circle.grid.cross")
                Label("\(status.edges) edges", systemImage: "arrow.triangle.swap")
                Label("\(status.projectCount) projects", systemImage: "folder")
                if let builtAt = status.builtAt {
                    Text("built \(builtAt.formatted(date: .abbreviated, time: .shortened))")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption)
        } else {
            Text("Not built yet — attached to sessions in this space once built.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var logView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(logLines.enumerated()), id: \.offset) { index, line in
                        Text(line.isEmpty ? " " : line)
                            .font(.system(.caption2, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .id(index)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(8)
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.bg))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.stroke))
            .onChange(of: logLines.count) { _, _ in
                withAnimation { proxy.scrollTo("end", anchor: .bottom) }
            }
            .overlay {
                if logLines.isEmpty {
                    Text("No build yet. Click “Build graph”.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}
