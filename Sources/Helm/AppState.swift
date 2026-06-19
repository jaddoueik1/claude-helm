import Foundation
import Observation
import HelmCore

/// An open terminal tab for a live `claude` session within a project.
struct TerminalTab: Identifiable, Hashable {
    let id: String          // session UUID
    let launch: SessionLaunch
    var title: String

    static func == (lhs: TerminalTab, rhs: TerminalTab) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Top-level coordinator wiring the stores/services to the SwiftUI views.
@MainActor
@Observable
final class AppState {
    enum Selection: Hashable {
        case dashboard
        case space(UUID)
        case project(UUID)
    }

    enum DetailTab: String, CaseIterable, Identifiable {
        case session = "Session"
        case diffs = "Diffs"
        case history = "History"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .session: return "rectangle.split.2x1"
            case .diffs: return "plusminus"
            case .history: return "clock.arrow.circlepath"
            }
        }
    }

    let workspace: WorkspaceStore
    let sessions: SessionManager
    /// Owns live terminal views/processes across navigation (keyed by session id).
    let terminals = TerminalController()

    var selection: Selection? = .dashboard
    var detailTab: DetailTab = .session
    /// The active session expanded inline on the Dashboard (terminal + usage).
    var dashboardSessionID: String?

    /// Open terminal tabs per project.
    var openTerminals: [UUID: [TerminalTab]] = [:]
    /// Currently selected terminal tab id per project.
    var selectedTerminal: [UUID: String] = [:]
    /// Launch spec per session id, so a terminal tab can be re-created on demand
    /// (e.g. opening an active session from the dashboard whose tab was closed).
    private var launches: [String: (projectID: UUID, launch: TerminalTab)] = [:]

    /// Cached transcript summaries per project (newest first).
    var transcripts: [UUID: [TranscriptSession]] = [:]
    /// Cached git status per project.
    var gitStatuses: [UUID: GitStatus] = [:]

    /// Whether a usable `claude` binary was found at startup.
    var environmentResolved = false
    var claudePath: String?

    /// Path to the `graphify` binary (for per-space knowledge graphs), if found.
    var graphifyPath: String?
    /// Knowledge-graph status per space.
    var kgStatuses: [UUID: KGStatus] = [:]
    /// Spaces whose knowledge graph is currently building.
    var kgBuilding: Set<UUID> = []
    /// Live build log lines per space.
    var kgLogs: [UUID: [String]] = [:]

    private var watchers: [UUID: TranscriptWatcher] = [:]

    init() {
        let store = WorkspaceStore()
        self.workspace = store
        self.sessions = SessionManager(environment: ShellEnvironment(claudePath: nil, environment: [:], loginShell: "/bin/zsh"))
        terminals.onProcessTerminated = { [weak self] sessionID, code in
            Task { @MainActor in self?.handleProcessTermination(sessionID: sessionID, exitCode: code) }
        }
    }

    // MARK: - Bootstrap

    /// Resolves the shell environment off the main actor, then wires it in.
    func bootstrap() async {
        HookBridge.install()
        sessions.settingsPath = HookBridge.settingsURL.path
        let env = await Task.detached(priority: .userInitiated) {
            ShellEnvironment.resolve()
        }.value
        sessions.environment = env
        claudePath = env.claudePath
        environmentResolved = true
        graphifyPath = await Task.detached(priority: .utility) { AppState.resolveGraphify(env: env.environment) }.value
        loadKGStatuses()
        refreshAllDashboard()
    }

    nonisolated private static func resolveGraphify(env: [String: String]) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = ["\(home)/.local/bin/graphify", "/opt/homebrew/bin/graphify", "/usr/local/bin/graphify"]
        if let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) { return found }
        let shell = env["SHELL"] ?? "/bin/zsh"
        let probe = ProcessRunner.run(executable: shell, arguments: ["-lic", "command -v graphify"], environment: env)
        let path = probe.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return (probe.succeeded && FileManager.default.isExecutableFile(atPath: path)) ? path : nil
    }

    // MARK: - Knowledge graph

    func space(forProjectID id: UUID) -> Space? {
        workspace.spaces.first { $0.projects.contains { $0.id == id } }
    }

    /// MCP config path for a project's space graph, if it's been built.
    func kgMCPConfigPath(forProjectID id: UUID) -> String? {
        guard let space = space(forProjectID: id) else { return nil }
        return KnowledgeGraphService.mcpConfigPathIfBuilt(spaceID: space.id)
    }

    /// Loads existing per-space graph status from disk at startup.
    private func loadKGStatuses() {
        for space in workspace.spaces {
            let graph = KnowledgeGraphService.graphPath(spaceID: space.id)
            guard FileManager.default.fileExists(atPath: graph.path),
                  let counts = KnowledgeGraphService.readGraphCounts(graphPath: graph) else { continue }
            let builtAt = (try? graph.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            kgStatuses[space.id] = KGStatus(nodes: counts.nodes, edges: counts.edges,
                                            projectCount: space.projects.count, builtAt: builtAt)
        }
    }

    func isBuildingKG(space: Space) -> Bool { kgBuilding.contains(space.id) }

    private func appendKGLog(_ spaceID: UUID, _ line: String) {
        var lines = kgLogs[spaceID] ?? []
        lines.append(line)
        if lines.count > 2000 { lines.removeFirst(lines.count - 2000) }
        kgLogs[spaceID] = lines
    }

    /// Builds (or refreshes) a space's knowledge graph from its projects,
    /// streaming progress into `kgLogs`.
    func buildKnowledgeGraph(space: Space) {
        guard let graphify = graphifyPath, !kgBuilding.contains(space.id) else { return }
        kgBuilding.insert(space.id)
        kgLogs[space.id] = ["Starting knowledge-graph build for “\(space.name)”…"]
        let env = sessions.environment.environment
        let spaceID = space.id
        let projectPaths = space.projects.map { $0.path }

        let log: @Sendable (String) -> Void = { [weak self] line in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.appendKGLog(spaceID, line) } }
        }

        Task.detached(priority: .userInitiated) {
            if let python = KnowledgeGraphService.resolvePython(graphifyPath: graphify) {
                log("Ensuring graphify MCP dependency…")
                KnowledgeGraphService.ensureMCPInstalled(python: python, environment: env)
            }
            let result = KnowledgeGraphService.build(
                graphifyPath: graphify, environment: env, spaceID: spaceID,
                projectPaths: projectPaths, log: log
            )
            await MainActor.run {
                self.kgBuilding.remove(spaceID)
                if result.success { self.kgStatuses[spaceID] = result.status }
            }
        }
    }

    func setClaudePath(_ path: String?) {
        let env = ShellEnvironment.resolve(explicitClaudePath: path?.isEmpty == true ? nil : path)
        sessions.environment = env
        claudePath = env.claudePath
    }

    // MARK: - Selection helpers

    var selectedProject: Project? {
        if case .project(let id) = selection { return workspace.project(withID: id) }
        return nil
    }

    func select(project: Project) {
        selection = .project(project.id)
        startWatching(project: project)
        refreshTranscripts(projectID: project.id)
        refreshGit(project: project)
    }

    // MARK: - Sessions

    /// Starts a new session immediately with the given options and opens a
    /// terminal tab for it.
    @discardableResult
    func startNewSession(
        project: Project,
        prompt: String? = nil,
        model: String? = nil,
        permissionMode: PermissionMode = .default
    ) -> Bool {
        guard let launch = sessions.makeNewSessionLaunch(
            project: project, prompt: prompt, model: model, permissionMode: permissionMode,
            mcpConfigPath: kgMCPConfigPath(forProjectID: project.id)
        ) else { return false }

        Diagnostics.log("""
        startNewSession id=\(launch.sessionID)
          cwd=\(launch.workingDirectory)
          envPWD=\(launch.environment["PWD"] ?? "unset")
          transcriptDir=\(project.transcriptDirectory.path)
        """)

        let title = (prompt?.isEmpty == false) ? String(prompt!.prefix(24)) : "Session"
        let tab = TerminalTab(id: launch.sessionID, launch: launch, title: title)
        openTerminals[project.id, default: []].append(tab)
        launches[tab.id] = (project.id, tab)
        selectedTerminal[project.id] = tab.id
        sessions.register(launch: launch, title: title, isResume: false)
        startWatching(project: project)
        detailTab = .session
        return true
    }

    /// Resumes an existing session by id in a new terminal tab.
    @discardableResult
    func resumeSession(project: Project, sessionID: String, title: String) -> Bool {
        guard let launch = sessions.makeResumeLaunch(
            project: project, sessionID: sessionID,
            mcpConfigPath: kgMCPConfigPath(forProjectID: project.id)
        ) else { return false }
        if openTerminals[project.id]?.contains(where: { $0.id == sessionID }) == true {
            selectedTerminal[project.id] = sessionID
            detailTab = .session
            return true
        }
        let tab = TerminalTab(id: sessionID, launch: launch, title: title)
        openTerminals[project.id, default: []].append(tab)
        launches[tab.id] = (project.id, tab)
        selectedTerminal[project.id] = sessionID
        sessions.register(launch: launch, title: title, isResume: true)
        startWatching(project: project)
        detailTab = .session
        return true
    }

    func closeTerminal(projectID: UUID, sessionID: String) {
        terminals.terminate(sessionID: sessionID)
        openTerminals[projectID]?.removeAll { $0.id == sessionID }
        launches[sessionID] = nil
        if selectedTerminal[projectID] == sessionID {
            selectedTerminal[projectID] = openTerminals[projectID]?.last?.id
        }
        sessions.remove(sessionID: sessionID)
        if let project = workspace.project(withID: projectID) {
            refreshTranscripts(projectID: project.id)
        }
    }

    func handleProcessTermination(sessionID: String, exitCode: Int32) {
        sessions.updateState(sessionID: sessionID, to: .exited(exitCode))
        if let project = projectForSession(sessionID) {
            refreshTranscripts(projectID: project.id)
            refreshGit(project: project)
        }
        Notifier.notifySessionEnded(sessionID: sessionID, exitCode: exitCode)
    }

    private func projectForSession(_ sessionID: String) -> Project? {
        for (projectID, tabs) in openTerminals where tabs.contains(where: { $0.id == sessionID }) {
            return workspace.project(withID: projectID)
        }
        return nil
    }

    // MARK: - Transcript + git refresh

    func startWatching(project: Project) {
        guard watchers[project.id] == nil else { return }
        let dir = project.transcriptDirectory
        let projectID = project.id
        let watcher = TranscriptWatcher(directory: dir) { [weak self] in
            Task { @MainActor in
                self?.refreshTranscripts(projectID: projectID)
            }
        }
        watcher.start()
        watchers[project.id] = watcher
    }

    func refreshTranscripts(projectID: UUID) {
        guard let project = workspace.project(withID: projectID) else { return }
        let dir = project.transcriptDirectory
        Task.detached(priority: .utility) {
            let summaries = TranscriptParser.summarizeDirectory(dir)
            await MainActor.run { self.transcripts[projectID] = summaries }
        }
    }

    func refreshGit(project: Project) {
        let projectID = project.id
        let path = project.path
        Task {
            let status = await GitService.status(at: path)
            gitStatuses[projectID] = status
        }
    }

    func refreshAllDashboard() {
        for project in workspace.allProjects {
            refreshTranscripts(projectID: project.id)
            refreshGit(project: project)
        }
    }

    // MARK: - Dashboard status

    enum ProjectActivity {
        case noSession
        case running(Int)      // count of live sessions
        case idle              // has transcripts, nothing live
        case missing           // directory gone
    }

    /// All live (running) sessions belonging to projects in a space, paired with
    /// their project, ordered by most recently started first.
    func activeSessions(inSpace space: Space) -> [(project: Project, session: RunningSession)] {
        let projectsByID = Dictionary(uniqueKeysWithValues: space.projects.map { ($0.id, $0) })
        return sessions.sessions
            .filter { $0.state == .running && projectsByID[$0.projectID] != nil }
            .sorted { $0.startedAt > $1.startedAt }
            .compactMap { rs in
                guard let project = projectsByID[rs.projectID] else { return nil }
                return (project, rs)
            }
    }

    /// The launch spec for a session (for hosting its live terminal inline).
    func sessionLaunch(for sessionID: String) -> SessionLaunch? {
        launches[sessionID]?.launch.launch
    }

    /// The project a (launched) session belongs to.
    func project(forSession sessionID: String) -> Project? {
        if let projectID = launches[sessionID]?.projectID {
            return workspace.project(withID: projectID)
        }
        if let running = sessions.sessions.first(where: { $0.id == sessionID }) {
            return workspace.project(withID: running.projectID)
        }
        return nil
    }

    /// Navigates to a specific session's live terminal so you can watch what
    /// Claude is doing. Guarantees the terminal tab exists (re-creating it from
    /// the stored launch if it was closed), selects it, and shows the Terminal tab.
    func openSession(projectID: UUID, sessionID: String) {
        guard let project = workspace.project(withID: projectID) else { return }

        // Ensure a terminal tab exists for this session.
        let hasTab = openTerminals[projectID]?.contains { $0.id == sessionID } ?? false
        if !hasTab, let stored = launches[sessionID] {
            openTerminals[projectID, default: []].append(stored.launch)
        }

        // Show the Terminal tab with this session selected, then navigate.
        selectedTerminal[projectID] = sessionID
        detailTab = .session
        selection = .project(projectID)
        startWatching(project: project)
        refreshTranscripts(projectID: projectID)
        refreshGit(project: project)
    }

    func activity(for project: Project) -> ProjectActivity {
        if !project.exists { return .missing }
        let live = sessions.runningSessions(forProject: project.id).filter { $0.state == .running }
        if !live.isEmpty { return .running(live.count) }
        if (transcripts[project.id]?.isEmpty == false) { return .idle }
        return .noSession
    }
}
