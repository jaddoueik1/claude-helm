import SwiftUI
import AppKit
import HelmCore

struct SidebarView: View {
    @Environment(AppState.self) private var app
    @Binding var showNewSpace: Bool

    @State private var editingSpace: Space?
    @State private var editingProject: Project?

    var body: some View {
        VStack(spacing: 0) {
            wordmark
            Divider().overlay(Theme.stroke)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    navRow(title: "Dashboard", systemImage: "square.grid.2x2",
                           selected: app.selection == .dashboard || app.selection == nil) {
                        app.selection = .dashboard
                    }

                    navRow(title: "Chat with Oscar", systemImage: "bubble.left.and.bubble.right.fill",
                           selected: app.selection == .project(AppState.assistantID)) {
                        app.selectAssistant()
                    }

                    navRow(title: "Workflows", systemImage: "point.3.connected.trianglepath.dotted",
                           selected: app.selection == .workflows) {
                        app.selection = .workflows
                    }

                    ForEach(app.workspace.spaces) { space in
                        sectionLabel(space)
                        ForEach(space.projects) { project in
                            projectRow(project)
                        }
                    }
                }
                .padding(8)
            }

            if app.environmentResolved && app.claudePath == nil { claudeMissingBanner }
            footer
        }
        .background(Theme.sidebar)
        .sheet(item: $editingSpace) { space in
            EditEntitySheet(title: "Edit Space", name: space.name, description: space.description) { name, description in
                app.workspace.updateSpace(id: space.id, name: name, description: description)
            }
        }
        .sheet(item: $editingProject) { project in
            EditEntitySheet(title: "Edit Project", name: project.name, description: project.description) { name, description in
                app.workspace.updateProject(id: project.id, name: name, description: description)
            }
        }
    }

    // MARK: - Header

    private var wordmark: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(LinearGradient(colors: [Theme.accent, Theme.accent.opacity(0.6)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 22, height: 22)
                .overlay(Image(systemName: "helm").font(.system(size: 12, weight: .bold)).foregroundStyle(.white))
            Text("Helm").font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.textPrimary)
            Spacer()
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
    }

    // MARK: - Rows

    private func navRow(title: String, systemImage: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage).frame(width: 18)
                Text(title)
                Spacer()
            }
            .font(.callout.weight(.medium))
            .foregroundStyle(selected ? Theme.accent : Theme.textPrimary)
            .padding(.horizontal, 9).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(rowBackground(selected))
        }
        .buttonStyle(.plain)
    }

    private func sectionLabel(_ space: Space) -> some View {
        let selected = app.selection == .space(space.id)
        return Button {
            app.selection = .space(space.id)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: space.symbol).font(.caption).frame(width: 16)
                Text(space.name.uppercased())
                    .font(.system(size: 11, weight: .bold)).tracking(0.5)
                    .lineLimit(1)
                if let kg = app.kgStatuses[space.id], kg.isBuilt {
                    Text("◇ \(compact(kg.nodes))").font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                }
                Spacer(minLength: 4)
                Button { addProject(to: space) } label: {
                    Image(systemName: "plus").font(.system(size: 10, weight: .bold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.textTertiary)
                .help("Add a project to \(space.name)")
            }
            .foregroundStyle(selected ? Theme.accent : Theme.textSecondary)
            .padding(.horizontal, 9).padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(rowBackground(selected))
        }
        .buttonStyle(.plain)
        .padding(.top, 8)
        .contextMenu {
            Button("View Knowledge Graph") { app.selection = .space(space.id) }
            Button("Add Project…") { addProject(to: space) }
            Button("Edit…") { editingSpace = space }
            Divider()
            Button("Remove Space", role: .destructive) { app.workspace.removeSpace(id: space.id) }
        }
    }

    private func projectRow(_ project: Project) -> some View {
        let selected = app.selection == .project(project.id)
        let live = app.sessions.runningSessions(forProject: project.id).filter { $0.state == .running }.count
        return Button {
            app.select(project: project)
        } label: {
            HStack(spacing: 8) {
                statusDot(project).frame(width: 14)
                Text(project.name).lineLimit(1)
                    .foregroundStyle(project.exists ? Theme.textPrimary : Theme.danger)
                if let platforms = project.detectedPlatforms, !platforms.isEmpty {
                    HStack(spacing: 3) {
                        ForEach(platforms.sorted(by: { $0.rawValue < $1.rawValue }), id: \.self) { platform in
                            Image(systemName: platform.symbolName)
                                .font(.system(size: 9))
                                .foregroundStyle(Theme.textTertiary)
                        }
                    }
                }
                Spacer(minLength: 4)
                if live > 0 {
                    Text("\(live)").font(.caption2.monospacedDigit().bold())
                        .pill(Theme.running)
                }
            }
            .font(.callout)
            .foregroundStyle(selected ? Theme.accent : Theme.textPrimary)
            .padding(.leading, 18).padding(.trailing, 9).padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(rowBackground(selected))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("New Session") { app.startNewSession(project: project) }
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: project.path)])
            }
            Button("Edit…") { editingProject = project }
            Divider()
            Button("Remove from Space", role: .destructive) { app.workspace.removeProject(id: project.id) }
        }
    }

    private func rowBackground(_ selected: Bool) -> some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(selected ? Theme.accentSoft : Color.clear)
            .overlay(alignment: .leading) {
                if selected {
                    RoundedRectangle(cornerRadius: 2).fill(Theme.accent)
                        .frame(width: 3).padding(.vertical, 4)
                }
            }
    }

    @ViewBuilder
    private func statusDot(_ project: Project) -> some View {
        switch app.activity(for: project) {
        case .running: StatusDot(color: Theme.running, glow: true, size: 7)
        case .idle: StatusDot(color: Theme.textTertiary, size: 6)
        case .noSession: Circle().strokeBorder(Theme.textTertiary, lineWidth: 1).frame(width: 6, height: 6)
        case .missing: Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9)).foregroundStyle(Theme.danger)
        }
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(spacing: 0) {
            Divider().overlay(Theme.stroke)
            HStack {
                Button { showNewSpace = true } label: {
                    Label("New Space", systemImage: "plus")
                        .font(.callout.weight(.medium))
                }
                .buttonStyle(.helmSoft)
                Spacer()
            }
            .padding(8)
        }
    }

    private var claudeMissingBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warn)
            Text("`claude` not found — set its path in Settings.")
                .font(.caption).foregroundStyle(Theme.textSecondary)
            Spacer()
        }
        .padding(8)
        .background(Theme.warn.opacity(0.12))
    }

    // MARK: - Helpers

    private func compact(_ n: Int) -> String {
        n >= 1000 ? String(format: "%.0fk", Double(n) / 1000) : "\(n)"
    }

    private func addProject(to space: Space) {
        guard let path = SidebarView.pickDirectory() else { return }
        if app.workspace.addProject(path: path, toSpace: space.id) != nil {
            app.refreshAllDashboard()
        }
    }

    static func pickDirectory() -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add Project"
        panel.message = "Choose a project directory"
        return panel.runModal() == .OK ? panel.url?.path : nil
    }
}
