import SwiftUI
import AppKit
import HelmCore

struct ProjectDetailView: View {
    @Environment(AppState.self) private var app
    let project: Project

    @State private var showNewSession = false
    @State private var editorOpened = false
    @State private var showEditProject = false

    var body: some View {
        @Bindable var app = app
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.stroke)
            tabBar
            Divider().overlay(Theme.stroke)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.bg)
        .navigationTitle(project.name)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    app.startNewSession(project: project)
                } label: {
                    Label("New Session", systemImage: "play.fill")
                }
                .disabled(app.claudePath == nil || !project.exists)
                .help(app.claudePath == nil ? "Set the claude path in Settings" : "Start a new Claude session")
            }
            ToolbarItem {
                Button {
                    showNewSession = true
                } label: {
                    Label("New Session with Prompt…", systemImage: "text.badge.plus")
                }
                .disabled(app.claudePath == nil || !project.exists)
            }
        }
        .sheet(isPresented: $showNewSession) {
            NewSessionSheet(project: project)
        }
        .sheet(isPresented: $showEditProject) {
            EditEntitySheet(title: "Edit Project", name: project.name, description: project.description) { name, description in
                app.workspace.updateProject(id: project.id, name: name, description: description)
            }
        }
        .onChange(of: app.detailTab) { _, tab in
            if tab == .diffs { app.refreshGit(project: project) }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(project.name).font(.title2.bold()).foregroundStyle(Theme.textPrimary)
                    Button { showEditProject = true } label: {
                        Image(systemName: "pencil")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.textTertiary)
                    .help("Edit project")
                    Button { app.workspace.rescanPlatform(id: project.id) } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.textTertiary)
                    .help("Rescan Android/iOS platform detection")
                }
                if let description = project.description, !description.isEmpty {
                    Text(description)
                        .font(.callout).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(project.path)
                    .font(.caption).foregroundStyle(Theme.textTertiary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if let platforms = project.detectedPlatforms, !platforms.isEmpty {
                HStack(spacing: 6) {
                    ForEach(platforms.sorted(by: { $0.rawValue < $1.rawValue }), id: \.self) { platform in
                        Label(platform.displayName, systemImage: platform.symbolName)
                            .font(.caption.weight(.medium)).foregroundStyle(Theme.textSecondary)
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(Capsule().fill(Theme.surfaceHover))
                            .overlay(Capsule().stroke(Theme.stroke))
                    }
                }
            }
            if let git = app.gitStatuses[project.id], git.isRepository {
                Label(git.branch ?? "—", systemImage: "arrow.triangle.branch")
                    .font(.caption.weight(.medium)).foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Capsule().fill(Theme.surfaceHover))
                    .overlay(Capsule().stroke(Theme.stroke))
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    // MARK: - Tab bar

    private var isAndroidProject: Bool {
        project.detectedPlatforms?.contains(.android) == true
    }

    private var visibleTabs: [AppState.DetailTab] {
        AppState.DetailTab.allCases.filter { tab in
            tab != .emulator || isAndroidProject
        }
    }

    @ViewBuilder
    private var tabBar: some View {
        @Bindable var app = app
        HStack(spacing: 6) {
            ForEach(visibleTabs) { tab in
                let selected = app.detailTab == tab
                Button { app.detailTab = tab } label: {
                    Label(tab.rawValue, systemImage: tab.symbol)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(selected ? Theme.accent : Theme.textSecondary)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
                            .fill(selected ? Theme.accentSoft : .clear))
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        ZStack {
            // Non-editor tabs switch normally; the editor draws in the overlay below.
            switch app.detailTab {
            case .session:
                SessionSplitView(project: project)
            case .diffs:
                SourceControlView(project: project)
            case .history:
                HistoryView(project: project) { sessionID in
                    app.openSession(projectID: project.id, sessionID: sessionID)
                }
            case .superpowers:
                SuperpowersView(project: project)
            case .workflows:
                WorkflowsTabView(project: project)
            case .editor:
                Color.clear
            case .browser:
                BrowserPane(project: project)
            case .emulator:
                if isAndroidProject {
                    EmulatorPane(project: project)
                } else {
                    Color.clear
                }
            }
            // The editor is created the first time its tab is opened, then kept mounted
            // (hidden when another tab is active) so switching away never reloads Monaco.
            if editorOpened || app.detailTab == .editor {
                EditorTabView(project: project, isLive: !app.sessions.runningSessions(forProject: project.id).filter { $0.state == .running }.isEmpty)
                    .id(project.id)
                    .opacity(app.detailTab == .editor ? 1 : 0)
                    .allowsHitTesting(app.detailTab == .editor)
            }
        }
        .onChange(of: app.detailTab) { _, t in if t == .editor { editorOpened = true } }
        .onChange(of: project.id) { _, _ in editorOpened = false }
        .onChange(of: isAndroidProject) { _, isAndroid in
            if !isAndroid, let controller = app.emulators[project.id] {
                controller.stop()
            }
        }
    }
}

/// The Session tab: a live terminal and the structured conversation, side by side
/// (an adjustable split) for the currently focused session.
private struct SessionSplitView: View {
    @Environment(AppState.self) private var app
    let project: Project

    private var tabs: [TerminalTab] { app.openTerminals[project.id] ?? [] }
    private var selectedID: String? { app.selectedTerminal[project.id] }
    private var hasLiveTerminal: Bool {
        guard let selectedID else { return false }
        return tabs.contains { $0.id == selectedID }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let url = app.detectedServer[project.id] {
                devServerBanner(url)
                Divider().overlay(Theme.stroke)
            }
            if !tabs.isEmpty {
                terminalTabBar(tabs)
                Divider()
            }
            HSplitView {
                paneColumn(title: "Terminal", systemImage: "terminal") {
                    terminalSide
                }
                .frame(minWidth: 340)

                paneColumn(title: "Usage", systemImage: "gauge.with.dots.needle.bottom.50percent") {
                    UsageView(project: project)
                }
                .frame(minWidth: 300)
            }
        }
    }

    // MARK: - Side scaffolding

    private func paneColumn<Content: View>(title: String, systemImage: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Label(title, systemImage: systemImage)
                    .font(.caption.bold())
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Theme.sidebar)
            Divider().overlay(Theme.stroke)
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Terminal side

    @ViewBuilder
    private var terminalSide: some View {
        if hasLiveTerminal {
            ZStack {
                ForEach(tabs) { tab in
                    TerminalPane(launch: tab.launch)
                        .opacity(selectedID == tab.id ? 1 : 0)
                        .allowsHitTesting(selectedID == tab.id)
                        .id(tab.id)
                }
            }
        } else {
            notRunningState
        }
    }

    @ViewBuilder
    private var notRunningState: some View {
        VStack(spacing: 14) {
            Image(systemName: "terminal").font(.system(size: 38)).foregroundStyle(Theme.textTertiary)
            if let selectedID, let session = app.transcripts[project.id]?.first(where: { $0.id == selectedID }) {
                Text("This session isn't running").font(.headline).foregroundStyle(Theme.textPrimary)
                Button {
                    app.resumeSession(project: project, sessionID: selectedID, title: session.displayTitle)
                } label: {
                    Label("Resume session", systemImage: "play.fill")
                }
                .buttonStyle(.helmPrimary)
                .disabled(app.claudePath == nil || !project.exists)
            } else {
                Text("No active session").font(.headline).foregroundStyle(Theme.textPrimary)
                if app.claudePath == nil {
                    Text("`claude` not found — set its path in Settings.")
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                } else {
                    Button {
                        app.startNewSession(project: project)
                    } label: {
                        Label("Start a Claude session", systemImage: "play.fill")
                    }
                    .buttonStyle(.helmPrimary)
                    .disabled(!project.exists)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg)
    }

    // MARK: - Dev server banner

    private func devServerBanner(_ url: URL) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "globe").foregroundStyle(Theme.accent)
            Text("Dev server detected: \(url.absoluteString)")
                .font(.caption).foregroundStyle(Theme.textPrimary).lineLimit(1).truncationMode(.middle)
            Spacer()
            Button("Open preview") { app.openLink(url, in: project) }
                .buttonStyle(.plain).font(.caption.weight(.medium)).foregroundStyle(Theme.accent)
            Button { app.detectedServer[project.id] = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).font(.system(size: 9)).foregroundStyle(Theme.textTertiary)
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(Theme.surfaceHover)
    }

    // MARK: - Terminal sub-tab bar

    private func terminalTabBar(_ tabs: [TerminalTab]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(tabs) { tab in
                    let isSelected = selectedID == tab.id
                    let isRunning = app.sessions.isRunning(sessionID: tab.id)
                    HStack(spacing: 6) {
                        StatusDot(color: isRunning ? Theme.running : Theme.textTertiary, glow: isRunning, size: 6)
                        Text(tab.title).font(.caption).lineLimit(1)
                            .foregroundStyle(isSelected ? Theme.accent : Theme.textSecondary)
                        Button {
                            app.closeTerminal(projectID: project.id, sessionID: tab.id)
                        } label: {
                            Image(systemName: "xmark").font(.system(size: 8))
                        }
                        .buttonStyle(.plain).foregroundStyle(Theme.textTertiary)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isSelected ? Theme.accentSoft : Color.clear))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(isSelected ? Theme.accentBorder : Theme.stroke, lineWidth: 1))
                    .onTapGesture { app.selectedTerminal[project.id] = tab.id }
                }
            }
            .padding(8)
        }
        .background(Theme.sidebar)
    }
}
