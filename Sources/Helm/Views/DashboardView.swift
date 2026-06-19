import SwiftUI
import HelmCore

struct DashboardView: View {
    @Environment(AppState.self) private var app

    private let columns = [GridItem(.adaptive(minimum: 270, maximum: 460), spacing: 14)]

    var body: some View {
        ScrollView {
            if app.workspace.allProjects.isEmpty {
                emptyState
            } else {
                VStack(alignment: .leading, spacing: 26) {
                    ForEach(app.workspace.spaces) { space in
                        if !space.projects.isEmpty {
                            SpaceSection(space: space, columns: columns)
                        }
                    }
                }
                .padding(22)
            }
        }
        .background(Theme.bg)
        .navigationTitle("Dashboard")
        .toolbar {
            ToolbarItem {
                Button { app.refreshAllDashboard() } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
            }
        }
        .task { app.refreshAllDashboard() }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "square.grid.2x2")
                .font(.system(size: 46)).foregroundStyle(Theme.accent.opacity(0.8))
            Text("No projects yet").font(.title2.bold()).foregroundStyle(Theme.textPrimary)
            Text("Create a space in the sidebar, then add project directories to it.")
                .foregroundStyle(Theme.textSecondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 420)
        .padding()
    }
}

/// One space's block: its active sessions, then its project cards.
private struct SpaceSection: View {
    @Environment(AppState.self) private var app
    let space: Space
    let columns: [GridItem]
    @State private var showKG = false

    private var active: [(project: Project, session: RunningSession)] {
        app.activeSessions(inSpace: space)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            if !active.isEmpty {
                VStack(spacing: 8) {
                    ForEach(active, id: \.session.id) { item in
                        let expanded = app.dashboardSessionID == item.session.id
                        VStack(spacing: 0) {
                            ActiveSessionCard(project: item.project, session: item.session, isSelected: expanded) {
                                app.dashboardSessionID = expanded ? nil : item.session.id
                            }
                            if expanded, let launch = app.sessionLaunch(for: item.session.id) {
                                InlineSessionPanel(project: item.project, sessionID: item.session.id, launch: launch) {
                                    app.dashboardSessionID = nil
                                }
                                .frame(height: 470)
                                .padding(.top, 8)
                            }
                        }
                    }
                }
            }

            LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                ForEach(space.projects) { project in
                    ProjectCard(project: project)
                }
            }
        }
        .sheet(isPresented: $showKG) { KnowledgeGraphSheet(space: space) }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: space.symbol).font(.title3).foregroundStyle(Theme.accent)
            Text(space.name).font(.title3.bold()).foregroundStyle(Theme.textPrimary)
            if !active.isEmpty {
                Text("\(active.count) active").font(.caption2.bold()).pill(Theme.running)
            }
            Spacer()
            kgControls
        }
    }

    @ViewBuilder
    private var kgControls: some View {
        let symbol = "point.3.connected.trianglepath.dotted"
        if app.graphifyPath == nil {
            Label("graphify not found", systemImage: symbol)
                .font(.caption2).foregroundStyle(Theme.textTertiary)
        } else if app.isBuildingKG(space: space) {
            Button { showKG = true } label: {
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Building…") }.font(.caption)
            }
            .buttonStyle(.helmSoft)
        } else if let kg = app.kgStatuses[space.id], kg.isBuilt {
            Button { app.selection = .space(space.id) } label: {
                Label("Graph · \(kg.nodes) nodes", systemImage: symbol).font(.caption.weight(.medium))
            }
            .buttonStyle(.helmSoft)
            .contextMenu { Button("Rebuild / Log…") { showKG = true } }
        } else {
            Button { showKG = true } label: {
                Label("Build graph", systemImage: symbol).font(.caption.weight(.medium))
            }
            .buttonStyle(.helmSoft)
            .disabled(space.projects.isEmpty)
        }
    }
}

/// Inline terminal + usage for an active session, shown on the Dashboard itself.
private struct InlineSessionPanel: View {
    @Environment(AppState.self) private var app
    let project: Project
    let sessionID: String
    let launch: SessionLaunch
    var onClose: () -> Void

    private var title: String { app.sessions.sessions.first { $0.id == sessionID }?.title ?? "Session" }
    private var isRunning: Bool { app.sessions.isRunning(sessionID: sessionID) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                StatusDot(color: isRunning ? Theme.running : Theme.textTertiary, glow: isRunning)
                Text(title).font(.callout.bold()).foregroundStyle(Theme.textPrimary).lineLimit(1)
                Text(project.name).font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(1)
                Spacer()
                Button { app.openSession(projectID: project.id, sessionID: sessionID) } label: {
                    Label("Open in project", systemImage: "arrow.up.forward.square").font(.caption)
                }
                .buttonStyle(.helmSoft)
                Button(action: onClose) { Image(systemName: "xmark").font(.caption) }
                    .buttonStyle(.plain).foregroundStyle(Theme.textSecondary)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            Divider().overlay(Theme.stroke)

            HSplitView {
                paneColumn("Terminal", "terminal") { TerminalPane(launch: launch) }.frame(minWidth: 360)
                paneColumn("Usage", "gauge.with.dots.needle.bottom.50percent") { UsageView(project: project) }.frame(minWidth: 280)
            }
        }
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: Theme.radius))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).stroke(Theme.running.opacity(0.45), lineWidth: 1.5))
    }

    private func paneColumn<C: View>(_ title: String, _ symbol: String, @ViewBuilder content: () -> C) -> some View {
        VStack(spacing: 0) {
            HStack {
                Label(title, systemImage: symbol).font(.caption.bold()).foregroundStyle(Theme.textSecondary)
                Spacer()
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Theme.bg.opacity(0.5))
            Divider().overlay(Theme.stroke)
            content().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct ActiveSessionCard: View {
    let project: Project
    let session: RunningSession
    var isSelected: Bool = false
    var onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 10) {
                StatusDot(color: Theme.running, glow: true, size: 9)
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.title.isEmpty ? "Session" : session.title)
                        .font(.callout.bold()).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    HStack(spacing: 5) {
                        Image(systemName: "folder")
                        Text(project.name).lineLimit(1)
                        if session.isResume { Text("· resumed") }
                    }
                    .font(.caption).foregroundStyle(Theme.textSecondary)
                }
                Spacer(minLength: 4)
                Text(startedText).font(.caption2).foregroundStyle(Theme.textTertiary)
                Image(systemName: isSelected ? "chevron.up" : "chevron.down")
                    .font(.caption2).foregroundStyle(Theme.textSecondary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.running.opacity(isSelected ? 0.16 : 0.09)))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius)
                .stroke(Theme.running.opacity(isSelected ? 0.7 : 0.30), lineWidth: isSelected ? 1.5 : 1))
        }
        .buttonStyle(.plain)
    }

    private var startedText: String {
        let f = RelativeDateTimeFormatter(); f.unitsStyle = .abbreviated
        return f.localizedString(for: session.startedAt, relativeTo: Date())
    }
}

private struct ProjectCard: View {
    @Environment(AppState.self) private var app
    let project: Project
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                statusBadge
                Text(project.name).font(.headline).foregroundStyle(Theme.textPrimary).lineLimit(1)
                Spacer()
            }
            Text(project.path)
                .font(.caption).foregroundStyle(Theme.textTertiary)
                .lineLimit(1).truncationMode(.middle)

            HStack(spacing: 12) {
                metric("clock", lastActivityText)
                if let git = app.gitStatuses[project.id], git.isRepository {
                    metric("arrow.triangle.branch", git.branch ?? "—")
                    if git.changeCount > 0 { metric("plusminus.circle", "\(git.changeCount)", Theme.warn) }
                }
            }

            HStack(spacing: 8) {
                Button { app.select(project: project) } label: { Text("Open").font(.caption.weight(.medium)) }
                    .buttonStyle(.helmSoft)
                Button {
                    app.select(project: project); app.startNewSession(project: project)
                } label: { Label("Session", systemImage: "play.fill").font(.caption.weight(.semibold)) }
                    .buttonStyle(.helmPrimary)
                    .disabled(app.claudePath == nil || !project.exists)
                Spacer()
            }
            .padding(.top, 2)
        }
        .padding(14)
        .card(hover: hovering)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { app.select(project: project) }
    }

    private func metric(_ icon: String, _ text: String, _ color: Color = Theme.textSecondary) -> some View {
        Label(text, systemImage: icon).font(.caption).foregroundStyle(color)
    }

    private var lastActivityText: String {
        guard let last = app.transcripts[project.id]?.first?.lastActivity else { return "no sessions" }
        let f = RelativeDateTimeFormatter(); f.unitsStyle = .abbreviated
        return f.localizedString(for: last, relativeTo: Date())
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch app.activity(for: project) {
        case .running: StatusDot(color: Theme.running, glow: true, size: 8)
        case .idle: StatusDot(color: Theme.textTertiary, size: 7)
        case .noSession: Circle().strokeBorder(Theme.textTertiary, lineWidth: 1).frame(width: 7, height: 7)
        case .missing: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger).font(.caption2)
        }
    }
}
