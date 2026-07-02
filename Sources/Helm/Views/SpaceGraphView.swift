import SwiftUI
import HelmCore

/// Selecting a space in the sidebar shows its knowledge graph, visualized and
/// interactive (zoom, pan, drag) — how everything across the space links together.
struct SpaceGraphView: View {
    @Environment(AppState.self) private var app
    let space: Space

    @State private var html: String?
    @State private var rendering = false
    @State private var loadError: String?
    @State private var showKG = false
    @State private var showEditSpace = false

    private var status: KGStatus? { app.kgStatuses[space.id] }
    private var building: Bool { app.isBuildingKG(space: space) }
    private var graphExists: Bool {
        FileManager.default.fileExists(atPath: KnowledgeGraphService.graphPath(spaceID: space.id).path)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.stroke)
            content
        }
        .background(Theme.bg)
        .navigationTitle(space.name)
        .sheet(isPresented: $showKG) { KnowledgeGraphSheet(space: space) }
        .sheet(isPresented: $showEditSpace) {
            EditEntitySheet(title: "Edit Space", name: space.name, description: space.description) { name, description in
                app.workspace.updateSpace(id: space.id, name: name, description: description)
            }
        }
        .task(id: reloadToken) { await render() }
    }

    private var reloadToken: String {
        "\(space.id)|\(status?.builtAt?.timeIntervalSince1970 ?? 0)|building=\(building)"
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: space.symbol).font(.title3).foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(space.name).font(.title2.bold()).foregroundStyle(Theme.textPrimary)
                    Button { showEditSpace = true } label: {
                        Image(systemName: "pencil")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.textTertiary)
                    .help("Edit space")
                }
                if let description = space.description, !description.isEmpty {
                    Text(description)
                        .font(.callout).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let status, status.isBuilt {
                Text("\(status.nodes) nodes · \(status.edges) edges")
                    .font(.caption).foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            Button { showKG = true } label: { Label("Build log", systemImage: "text.alignleft").font(.caption) }
                .buttonStyle(.helmSoft)
            Button { app.buildKnowledgeGraph(space: space) } label: {
                Label(graphExists ? "Rebuild" : "Build graph", systemImage: "hammer").font(.caption.weight(.semibold))
            }
            .buttonStyle(.helmPrimary)
            .disabled(building || space.projects.isEmpty || app.graphifyPath == nil)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    @ViewBuilder
    private var content: some View {
        if building {
            buildingState
        } else if rendering {
            ProgressView("Rendering graph…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let html {
            GraphWebView(html: html)
        } else if let loadError {
            ContentUnavailableView("Couldn't show graph", systemImage: "exclamationmark.triangle",
                                   description: Text(loadError))
        } else {
            notBuiltState
        }
    }

    private var buildingState: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Building knowledge graph…").font(.headline)
            if let last = app.kgLogs[space.id]?.last {
                Text(last).font(.caption.monospaced()).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Button("View build log") { showKG = true }.controlSize(.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var notBuiltState: some View {
        VStack(spacing: 14) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.system(size: 44)).foregroundStyle(.secondary)
            Text("No knowledge graph yet").font(.title2.bold())
            if app.graphifyPath == nil {
                Text("graphify not found — install it to build per-space graphs.")
                    .foregroundStyle(.secondary)
            } else if space.projects.isEmpty {
                Text("Add project folders to this space first.").foregroundStyle(.secondary)
            } else {
                Text("Index this space's projects into a graph you can explore here.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button { app.buildKnowledgeGraph(space: space) } label: {
                    Label("Build knowledge graph", systemImage: "hammer")
                }
                .controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding()
    }

    private func render() async {
        guard graphExists else { html = nil; loadError = nil; return }
        rendering = true
        defer { rendering = false }
        let spaceID = space.id
        let graphPath = KnowledgeGraphService.graphPath(spaceID: spaceID)
        let cachePath = KnowledgeGraphService.vizHTMLPath(spaceID: spaceID)

        let result: (html: String?, error: String?) = await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            // Fast path: cached HTML newer than the graph.
            let graphMtime = (try? graphPath.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            let cacheMtime = (try? cachePath.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let cacheMtime, let graphMtime, cacheMtime >= graphMtime,
               let cached = try? String(contentsOf: cachePath, encoding: .utf8) {
                return (cached, nil)
            }
            // Slow path: render (parse + cap), then cache.
            guard let lib = KnowledgeGraphService.ensureVisNetworkLibrary() else {
                return (nil, "Couldn't load the graph library (check your connection for the first load).")
            }
            guard let page = KnowledgeGraphService.visualizationHTML(graphPath: graphPath, libraryJS: lib) else {
                return (nil, "Couldn't read the space graph.")
            }
            try? page.write(to: cachePath, atomically: true, encoding: .utf8)
            _ = fm // silence unused in case
            return (page, nil)
        }.value

        if Task.isCancelled { return }
        html = result.html
        loadError = result.error
    }
}
