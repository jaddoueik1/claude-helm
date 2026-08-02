import Foundation
import Observation
import AppKit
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
        case workflows
        case space(UUID)
        case project(UUID)
    }

    enum DetailTab: String, CaseIterable, Identifiable {
        case session = "Session"
        case diffs = "Source Control"
        case history = "History"
        case superpowers = "Superpowers"
        case workflows = "Workflows"
        case editor = "Editor"
        case browser = "Browser"
        case emulator = "Emulator"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .session: return "rectangle.split.2x1"
            case .diffs: return "arrow.triangle.branch"
            case .history: return "clock.arrow.circlepath"
            case .superpowers: return "sparkles"
            case .workflows: return "point.3.connected.trianglepath.dotted"
            case .editor: return "pencil.and.outline"
            case .browser: return "globe"
            case .emulator: return "candybarphone"
            }
        }
    }

    let workspace: WorkspaceStore
    let sessions: SessionManager
    /// Owns live terminal views/processes across navigation (keyed by session id).
    let terminals = TerminalController()
    /// Drives declarative multi-step workflow runs; nodes launch as real,
    /// watchable Helm sessions and advance on the Stop hook.
    let workflows: WorkflowManager

    var selection: Selection? = .dashboard
    var detailTab: DetailTab = .session
    /// Per-project in-app browser (owns its WKWebView; kept across tab switches).
    var browsers: [UUID: BrowserModel] = [:]
    /// Per-project Android emulator controller (owns its running process + mirrored frame; kept
    /// across tab switches).
    var emulators: [UUID: EmulatorController] = [:]
    /// Most recently detected localhost dev-server URL per project (drives the banner).
    var detectedServer: [UUID: URL] = [:]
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
    /// Root of the detected Android SDK (e.g. `~/Library/Android/sdk`), if found.
    var androidSDKPath: String?
    /// Derived from `androidSDKPath`; nil if the SDK itself wasn't found.
    var adbPath: String? { androidSDKPath.map { "\($0)/platform-tools/adb" } }
    var emulatorPath: String? { androidSDKPath.map { "\($0)/emulator/emulator" } }
    /// Knowledge-graph status per space.
    var kgStatuses: [UUID: KGStatus] = [:]
    /// Spaces whose knowledge graph is currently building.
    var kgBuilding: Set<UUID> = []
    /// Live build log lines per space.
    var kgLogs: [UUID: [String]] = [:]

    // Remote (phone) access
    var remoteServer: RemoteServer?
    let ngrok = NgrokTunnel()
    var ngrokPath: String?
    var remoteRunning = false
    var remoteURLs: [String] = []
    var ngrokURL: String?
    var remoteToken: String { remoteServer?.token ?? "" }
    var remotePort: UInt16 { remoteServer?.port ?? 8765 }
    /// URL to encode in the QR — opens the web app and auto-pairs via the `#`
    /// fragment (fragments are never sent to the server or logged).
    var remotePairingURL: String? {
        guard let base = ngrokURL, !remoteToken.isEmpty else { return nil }
        return "\(base)/#\(remoteToken)"
    }

    private var watchers: [UUID: TranscriptWatcher] = [:]

    init() {
        let store = WorkspaceStore()
        self.workspace = store
        self.sessions = SessionManager(environment: ShellEnvironment(claudePath: nil, environment: [:], loginShell: "/bin/zsh"))
        let launcher = TerminalSessionLauncher(
            sessions: sessions, terminals: terminals,
            projectForPath: { [store] path in
                store.spaces.flatMap(\.projects).first { $0.path == path }
            })
        // `WorkflowManager` stores its resolver as an immutable closure supplied at init, but
        // the resolver needs to call back into `self` (via `resolveWorkflowDocument`) — which
        // isn't safe to capture yet, since this very assignment is what completes `self`'s
        // initialization (workflows is the last non-defaulted stored property). Route through a
        // local `var` closure: it's captured by reference, so reassigning it below (once `self`
        // is fully initialized, mirroring the `launcher.onLaunched` pattern just after) is
        // visible to the copy already handed to `WorkflowManager`.
        var resolveWorkflow: (String) -> WorkflowDocument? = { _ in nil }
        self.workflows = WorkflowManager(
            launcher: launcher,
            workflowResolver: { resolveWorkflow($0) })
        resolveWorkflow = { [weak self] name in
            guard let self else { return nil }
            // Nested runs share the parent's project root, so resolve the referenced
            // workflow by name the same way a top-level run of that name would
            // (project › space › global), then fall back to built-ins.
            for project in self.workspace.spaces.flatMap(\.projects) {
                if let doc = self.resolveWorkflowDocument(named: name, projectPath: project.path) {
                    return doc
                }
            }
            return BuiltInWorkflows.all[name].flatMap { try? WorkflowParser.parse(yaml: $0) }
        }
        launcher.onLaunched = { [weak self] launch, nodeID in
            self?.recordWorkflowSession(launch: launch, nodeID: nodeID)
        }
        launcher.mcpConfigProvider = { [weak self] sessionID, completionToken in
            guard let self, let server = self.remoteServer else { return nil }
            return HookBridge.writeCompletionMCPConfig(
                sessionID: sessionID, completionToken: completionToken,
                pairingToken: server.token, port: server.port)?.path
        }
        terminals.onProcessTerminated = { [weak self] sessionID, code in
            Task { @MainActor in self?.handleProcessTermination(sessionID: sessionID, exitCode: code) }
        }
        terminals.onOpenLink = { [weak self] projectID, url in
            Task { @MainActor in self?.openLink(url, projectID: projectID) }
        }
        terminals.onDetectServer = { [weak self] projectID, url in
            Task { @MainActor in
                guard let self, self.detectedServer[projectID] != url else { return }
                self.detectedServer[projectID] = url
            }
        }
    }

    // MARK: - Bootstrap

    /// Resolves the shell environment off the main actor, then wires it in.
    func bootstrap() async {
        workspace.backfillPlatformDetection()
        if remoteServer == nil { remoteServer = RemoteServer(app: self) }
        HookBridge.install(token: remoteServer!.token, port: remoteServer!.port)
        // The local listener is load-bearing for workflow completion — the `helm_complete`
        // MCP tool POSTs to /internal/complete here — so it must run even when phone/remote
        // access is off. The remote toggle now governs only EXTERNAL exposure (ngrok),
        // started via enableRemote().
        remoteServer?.start()
        sessions.settingsPath = HookBridge.settingsURL.path
        // Install built-in workflows once the support dir is being set up at launch.
        WorkflowInstaller(globalDir: WorkflowScopes.supportDir()
            .appendingPathComponent("workflows", isDirectory: true)).installIfNeeded()
        let env = await Task.detached(priority: .userInitiated) {
            ShellEnvironment.resolve()
        }.value
        sessions.environment = env
        claudePath = env.claudePath
        environmentResolved = true
        graphifyPath = await Task.detached(priority: .utility) { AppState.resolveGraphify(env: env.environment) }.value
        ngrokPath = await Task.detached(priority: .utility) { AppState.resolveNgrok(env: env.environment) }.value
        androidSDKPath = await Task.detached(priority: .utility) { AppState.resolveAndroidSDK(env: env.environment) }.value
        loadKGStatuses()
        loadPush()
        refreshAllDashboard()
        rehydrateWorkflowRuns()
        if UserDefaults.standard.bool(forKey: "helm.remote.enabled") { enableRemote() }
    }

    // MARK: - Remote (phone) access

    func enableRemote() {
        if remoteServer == nil { remoteServer = RemoteServer(app: self) }
        remoteServer?.start()
        remoteRunning = remoteServer?.isRunning ?? false
        UserDefaults.standard.set(remoteRunning, forKey: "helm.remote.enabled")
        startNgrok()
    }

    func disableRemote() {
        ngrok.stop()
        // Keep the local server running — it serves Claude hook events (workflow
        // completion). Only external exposure (ngrok) is torn down here.
        remoteRunning = false
        remoteURLs = []
        ngrokURL = nil
        UserDefaults.standard.set(false, forKey: "helm.remote.enabled")
    }

    /// Starts an ngrok tunnel exposing the local server to a public HTTPS URL.
    private func startNgrok() {
        guard remoteRunning else { return }
        remoteURLs = ["Starting ngrok tunnel…"]
        ngrok.ngrokPath = ngrokPath
        guard ngrokPath != nil else {
            remoteURLs = ["ngrok not found — install it (brew install ngrok) and run: ngrok config add-authtoken <token>"]
            return
        }
        ngrok.start(port: remotePort, environment: sessions.environment.environment) { [weak self] url in
            guard let self else { return }
            self.ngrokURL = url
            if let url {
                self.remoteURLs = ["\(url)  ✓ public HTTPS — open on your phone from anywhere"]
            } else {
                self.remoteURLs = [self.ngrok.lastError ?? "ngrok tunnel failed to start.",
                                   "Check: ngrok config add-authtoken <token>"]
            }
        }
    }

    nonisolated private static func resolveNgrok(env: [String: String]) -> String? {
        let candidates = ["/opt/homebrew/bin/ngrok", "/usr/local/bin/ngrok"]
        if let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) { return found }
        let shell = env["SHELL"] ?? "/bin/zsh"
        let probe = ProcessRunner.run(executable: shell, arguments: ["-lic", "command -v ngrok"], environment: env)
        let path = probe.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return (probe.succeeded && FileManager.default.isExecutableFile(atPath: path)) ? path : nil
    }

    nonisolated private static func resolveAndroidSDK(env: [String: String], explicitPath: String? = nil) -> String? {
        if let explicitPath, !explicitPath.isEmpty, FileManager.default.fileExists(atPath: explicitPath) {
            return explicitPath
        }
        if let home = env["ANDROID_HOME"], FileManager.default.fileExists(atPath: home) { return home }
        if let root = env["ANDROID_SDK_ROOT"], FileManager.default.fileExists(atPath: root) { return root }
        let defaultPath = "\(FileManager.default.homeDirectoryForCurrentUser.path)/Library/Android/sdk"
        return FileManager.default.fileExists(atPath: defaultPath) ? defaultPath : nil
    }

    // Snapshot of state for the phone.
    func remoteStateJSON() -> Data {
        struct RProject: Codable { let id, name, path: String; let running: Int; let branch: String?; let changes: Int }
        struct RSpace: Codable { let id, name, symbol: String; let kgNodes: Int?; let projects: [RProject] }
        struct RSession: Codable { let id, projectId, projectName, title: String; let running: Bool }
        struct Root: Codable { let spaces: [RSpace]; let sessions: [RSession] }

        let spacesOut = workspace.spaces.map { space in
            RSpace(id: space.id.uuidString, name: space.name, symbol: space.symbol,
                   kgNodes: kgStatuses[space.id]?.isBuilt == true ? kgStatuses[space.id]?.nodes : nil,
                   projects: space.projects.map { p in
                       let running = sessions.runningSessions(forProject: p.id).filter { $0.state == .running }.count
                       let git = gitStatuses[p.id]
                       return RProject(id: p.id.uuidString, name: p.name, path: p.path,
                                       running: running, branch: git?.branch, changes: git?.changeCount ?? 0)
                   })
        }
        let sessOut = sessions.sessions.map { s in
            RSession(id: s.id, projectId: s.projectID.uuidString,
                     projectName: workspace.project(withID: s.projectID)?.name ?? "?",
                     title: s.title, running: s.state == .running)
        }
        return (try? JSONEncoder().encode(Root(spaces: spacesOut, sessions: sessOut))) ?? Data("{}".utf8)
    }

    /// Starts a session from the phone and ensures its PTY exists so the phone
    /// can attach immediately.
    /// Ensures Oscar (the built-in assistant) has a live session for the phone:
    /// reuses a running one if its PTY is hosted, else starts a fresh one.
    func remoteStartAssistant() -> String? {
        if let live = sessions.runningSessions(forProject: Self.assistantID).first(where: { $0.state == .running }),
           terminals.sessionIO(for: live.id) != nil {
            return live.id
        }
        return remoteStartSession(projectID: Self.assistantID)
    }

    func remoteStartSession(projectID: UUID) -> String? {
        let project = (projectID == Self.assistantID) ? assistantProject : workspace.project(withID: projectID)
        guard let project,
              let launch = sessions.makeNewSessionLaunch(
                  project: project, mcpConfigPath: kgMCPConfigPath(forProjectID: projectID))
        else { return nil }
        let tab = TerminalTab(id: launch.sessionID, launch: launch, title: "Session")
        openTerminals[project.id, default: []].append(tab)
        launches[tab.id] = (project.id, tab)
        selectedTerminal[project.id] = tab.id
        sessions.register(launch: launch, title: "Session", isResume: false)
        startWatching(project: project)
        terminals.sessionIO(launch: launch)   // start the PTY now
        return launch.sessionID
    }

    /// Returns the live SessionIO for a session, creating it from the stored
    /// launch if it hasn't been hosted locally yet.
    func ensureSessionIO(sessionID: String) -> SessionIO? {
        if let io = terminals.sessionIO(for: sessionID) { return io }
        if let stored = launches[sessionID] { return terminals.sessionIO(launch: stored.launch.launch) }
        return nil
    }

    func terminalInput(sessionID: String, text: String) {
        terminals.sessionIO(for: sessionID)?.writeRemote(text)
    }

    func resizeSession(sessionID: String, cols: Int, rows: Int) {
        terminals.sessionIO(for: sessionID)?.resize(cols: cols, rows: rows)
    }

    // MARK: - Notifications (attention pings)

    private var vapidPrivate = Data()
    var vapidPublicKeyB64: String { WebPush.vapidPublicKeyB64url(privateKeyRaw: vapidPrivate) ?? "" }
    private(set) var pushSubscriptions: [PushSubscription] = []

    func loadPush() {
        if let d = UserDefaults.standard.data(forKey: "helm.vapid.private") {
            vapidPrivate = d
        } else {
            vapidPrivate = WebPush.generateVAPIDPrivateKey()
            UserDefaults.standard.set(vapidPrivate, forKey: "helm.vapid.private")
        }
        if let d = UserDefaults.standard.data(forKey: "helm.push.subs"),
           let subs = try? JSONDecoder().decode([PushSubscription].self, from: d) {
            pushSubscriptions = subs
        }
    }

    func addPushSubscription(_ sub: PushSubscription) {
        guard !pushSubscriptions.contains(where: { $0.endpoint == sub.endpoint }) else { return }
        pushSubscriptions.append(sub)
        if let d = try? JSONEncoder().encode(pushSubscriptions) {
            UserDefaults.standard.set(d, forKey: "helm.push.subs")
        }
    }

    /// Fires a native notification AND a Web Push to every subscribed phone.
    func deliverAttention(title: String, body: String) {
        Notifier.notify(title: title, body: body)
        guard !pushSubscriptions.isEmpty, !vapidPrivate.isEmpty,
              let payload = try? JSONSerialization.data(withJSONObject: ["title": title, "body": body])
        else { return }
        let subs = pushSubscriptions
        let vapid = vapidPrivate
        Task.detached(priority: .utility) {
            for sub in subs {
                _ = WebPush.send(subscription: sub, payload: payload, vapidPrivateRaw: vapid, subject: "mailto:helm@helm.app")
            }
        }
    }

    // MARK: - Remote workspace management (from the phone)

    @discardableResult
    func remoteCreateSpace(name: String, symbol: String?) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }
        workspace.addSpace(name: trimmed, symbol: (symbol?.isEmpty == false) ? symbol! : "folder")
        return true
    }

    @discardableResult
    func remoteRenameSpace(id: String, name: String) -> Bool {
        guard let uid = UUID(uuidString: id), !name.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        workspace.renameSpace(id: uid, to: name.trimmingCharacters(in: .whitespaces))
        return true
    }

    @discardableResult
    func remoteDeleteSpace(id: String) -> Bool {
        guard let uid = UUID(uuidString: id) else { return false }
        workspace.removeSpace(id: uid)
        return true
    }

    /// Adds a project by absolute path (must exist as a directory on this Mac).
    @discardableResult
    func remoteAddProject(spaceID: String, path: String, name: String?) -> Bool {
        guard let uid = UUID(uuidString: spaceID) else { return false }
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: standardized, isDirectory: &isDir), isDir.boolValue else { return false }
        let added = workspace.addProject(path: standardized, toSpace: uid, name: name)
        if added != nil { refreshAllDashboard() }
        return added != nil
    }

    @discardableResult
    func remoteRemoveProject(id: String) -> Bool {
        guard let uid = UUID(uuidString: id) else { return false }
        workspace.removeProject(id: uid)
        return true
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

    func setAndroidSDKPath(_ path: String?) {
        androidSDKPath = AppState.resolveAndroidSDK(
            env: sessions.environment.environment, explicitPath: path?.isEmpty == true ? nil : path)
    }

    // MARK: - Selection helpers

    /// The built-in assistant "Oscar" — a virtual project at the home directory.
    static let assistantID = UUID(uuidString: "a5515700-0000-4000-8000-000000000001")!
    var assistantProject: Project {
        Project(id: Self.assistantID, name: "Oscar",
                path: FileManager.default.homeDirectoryForCurrentUser.path)
    }

    var selectedProject: Project? {
        if case .project(let id) = selection {
            if id == Self.assistantID { return assistantProject }
            return workspace.project(withID: id)
        }
        return nil
    }

    /// Resolve a project id to a `Project`, including the built-in assistant.
    func project(for id: UUID) -> Project? {
        if id == Self.assistantID { return assistantProject }
        return workspace.project(withID: id)
    }

    /// The lazily-created browser model for a project.
    func browser(for project: Project) -> BrowserModel {
        if let existing = browsers[project.id] { return existing }
        let model = BrowserModel()
        browsers[project.id] = model
        return model
    }

    /// The lazily-created emulator controller for a project.
    func emulator(for project: Project) -> EmulatorController {
        if let existing = emulators[project.id] { return existing }
        let controller = EmulatorController()
        emulators[project.id] = controller
        return controller
    }

    /// Single funnel for every link source. In-app-eligible links load in the
    /// project's Browser tab; everything else (or an explicit override) opens in
    /// the system browser.
    func openLink(_ url: URL, in project: Project, override systemBrowser: Bool = false) {
        guard !systemBrowser, LinkClassifier.isInAppEligible(url) else {
            NSWorkspace.shared.open(url)
            return
        }
        browser(for: project).load(url)
        selection = .project(project.id)
        detailTab = .browser
    }

    /// Convenience used by terminal callbacks that only carry a project id.
    func openLink(_ url: URL, projectID: UUID) {
        guard let project = project(for: projectID) else { return }
        openLink(url, in: project)
    }

    func select(project: Project) {
        selection = .project(project.id)
        startWatching(project: project)
        refreshTranscripts(projectID: project.id)
        refreshGit(project: project)
    }

    /// Selects the built-in Assistant and launches a session in the home folder
    /// if one isn't already running.
    func selectAssistant() {
        let p = assistantProject
        select(project: p)
        let live = sessions.runningSessions(forProject: Self.assistantID).contains { $0.state == .running }
        if !live { startNewSession(project: p) }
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

    // MARK: - Workflows

    /// Called by `RemoteServer` when the helm_complete MCP tool fires for a node.
    /// The token uniquely identifies the running node; advance its workflow run.
    func handleWorkflowComplete(token: String) {
        guard !token.isEmpty else { return }
        workflows.completeByToken(token)
    }

    /// Resolve a workflow by name across scopes, parse it, and start a run in `project`.
    func startWorkflow(named name: String, project: Project, inputs: [String: String]) {
        guard let document = resolveWorkflowDocument(named: name, projectPath: project.path) else { return }
        workflows.startRun(document: document,
                           projectRoot: URL(fileURLWithPath: project.path), inputs: inputs)
    }

    /// Resolve + parse a workflow definition by name for a project (project › space › global).
    private func resolveWorkflowDocument(named name: String, projectPath: String) -> WorkflowDocument? {
        let spaceID = workspace.spaces.first { $0.projects.contains { $0.path == projectPath } }?.id
        let scopes = WorkflowScopes(supportDir: WorkflowScopes.supportDir(),
                                    spaceID: spaceID, projectPath: projectPath)
        let resolver = WorkflowResolver(globalDir: scopes.globalDir,
                                        spaceDir: scopes.spaceDir, projectDir: scopes.projectDir)
        guard let location = resolver.locate(name: name),
              let yaml = try? String(contentsOf: location.url, encoding: .utf8) else { return nil }
        return try? WorkflowParser.parse(yaml: yaml)
    }

    /// After a relaunch, re-register in-flight runs persisted under known projects so a Stop
    /// hook that arrives (or arrived) post-relaunch resumes completing them. `engines`/
    /// `sessionInfo` are in-memory only, so an in-flight run started before a rebuild would
    /// otherwise be stranded in `.running` forever. Each run rehydrates from its persisted
    /// `document.yaml` sidecar (its exact start-time definition), falling back to name-resolution
    /// only for older runs that have no sidecar; a run resolvable by neither is skipped.
    private func rehydrateWorkflowRuns() {
        for project in workspace.spaces.flatMap(\.projects) {
            let runsDir = URL(fileURLWithPath: project.path)
                .appendingPathComponent(".helm/runs", isDirectory: true)
            guard let dirs = try? FileManager.default.contentsOfDirectory(
                at: runsDir, includingPropertiesForKeys: [.isDirectoryKey]) else { continue }
            for dir in dirs {
                guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                      let run = try? RunStore(runDir: dir).load(),
                      run.status == .running || run.status == .paused,
                      let document = RunStore(runDir: dir).loadDocument()
                                     ?? resolveWorkflowDocument(named: run.workflowName,
                                                                projectPath: project.path)
                else { continue }
                workflows.rehydrate(run: run, document: document)
            }
        }
    }

    /// Workflows available to launch from a project's tab: project › space › global.
    func availableWorkflows(forProject project: Project) -> [WorkflowLocation] {
        let spaceID = workspace.spaces.first { $0.projects.contains { $0.id == project.id } }?.id
        let scopes = WorkflowScopes(supportDir: WorkflowScopes.supportDir(),
                                    spaceID: spaceID, projectPath: project.path)
        return WorkflowResolver(globalDir: scopes.globalDir,
                                spaceDir: scopes.spaceDir, projectDir: scopes.projectDir).list()
    }

    /// Workflows available from mission control: global + every space (project-scoped
    /// workflows are launched from their project's tab).
    func availableWorkflowsForMissionControl() -> [WorkflowLocation] {
        let base = WorkflowScopes.supportDir()
        var out = WorkflowResolver(globalDir: base.appendingPathComponent("workflows"),
                                   spaceDir: nil, projectDir: nil).list()
        for space in workspace.spaces {
            let dir = base.appendingPathComponent("spaces/\(space.id.uuidString)/workflows")
            // Pass as spaceDir so the resolver tags these `.space` itself — the
            // WorkflowLocation memberwise init is internal to HelmCore.
            out += WorkflowResolver(globalDir: nil, spaceDir: dir, projectDir: nil).list()
        }
        // No cross-scope/space dedup: a global `x` and a space's `x` (or two
        // different spaces' `x`) are distinct launchables with different target-project
        // sets. The scope pill disambiguates; deduping by name would silently hide some.
        return out.sorted { $0.name < $1.name }
    }

    /// Projects a workflow may run in: project → its own project; space → that
    /// space's projects; global → all projects.
    func eligibleProjects(for location: WorkflowLocation) -> [Project] {
        switch location.scope {
        case .global: return workspace.spaces.flatMap(\.projects)
        case .space:
            let spaceID = location.url.pathComponents.dropLast(2).last.flatMap { UUID(uuidString: $0) }
            return workspace.spaces.first { $0.id == spaceID }?.projects ?? workspace.spaces.flatMap(\.projects)
        case .project:
            // Anchor on the workflows segment so a sibling project whose path is a
            // string prefix (proj vs proj-v2) isn't matched.
            return workspace.spaces.flatMap(\.projects)
                .filter { location.url.path.hasPrefix($0.path + "/.helm/workflows/") }
        }
    }

    /// Run the *selected* workflow file in the chosen project (no re-resolution by name).
    /// No navigation — the sheet is always presented from a workflows surface that
    /// observes `workflows.runs` and shows the new run.
    func startWorkflow(_ location: WorkflowLocation, in project: Project, inputs: [String: String]) {
        guard let yaml = try? String(contentsOf: location.url, encoding: .utf8),
              let document = try? WorkflowParser.parse(yaml: yaml) else { return }
        workflows.startRun(document: document,
                           projectRoot: URL(fileURLWithPath: project.path), inputs: inputs)
    }

    // MARK: - Workflow authoring

    /// Parse a located workflow file back into a document (for editing / duplicating).
    func loadWorkflowDocument(_ location: WorkflowLocation) -> WorkflowDocument? {
        guard let yaml = try? String(contentsOf: location.url, encoding: .utf8) else { return nil }
        return try? WorkflowParser.parse(yaml: yaml)
    }

    /// Whether a location is a shipped built-in (Duplicate-only in the UI).
    func isBuiltIn(_ location: WorkflowLocation) -> Bool {
        location.scope == .global && BuiltInWorkflows.all[location.name] != nil
    }

    /// Scopes whose directory for `scope` is exactly `url`'s own parent workflows dir,
    /// so a `WorkflowWriter` built from them targets `url` itself. Used by edit-save and
    /// delete, which have a file URL rather than a user-picked target.
    private func scopesForFile(_ url: URL, scope: WorkflowScope) -> WorkflowScopes {
        let support = WorkflowScopes.supportDir()
        switch scope {
        case .global:
            return WorkflowScopes(supportDir: support, spaceID: nil, projectPath: nil)
        case .space:
            // <support>/spaces/<id>/workflows/<name>.yaml
            let id = url.deletingLastPathComponent()   // .../workflows
                .deletingLastPathComponent()            // .../<id>
                .lastPathComponent
            return WorkflowScopes(supportDir: support, spaceID: UUID(uuidString: id), projectPath: nil)
        case .project:
            // <project>/.helm/workflows/<name>.yaml
            let projectPath = url.deletingLastPathComponent()   // .../workflows
                .deletingLastPathComponent()                     // .../.helm
                .deletingLastPathComponent()                     // <project>
                .path
            return WorkflowScopes(supportDir: support, spaceID: nil, projectPath: projectPath)
        }
    }

    /// Persist an authored/edited workflow. `project` supplies the project scope path;
    /// `spaceID` the space scope. `overwriting` is set only when editing in place — in
    /// that case the destination is always the edited file's own scope (name and scope
    /// are locked in the UI), not the picked targets, which are irrelevant for it.
    @discardableResult
    func saveWorkflow(_ document: WorkflowDocument,
                      scope: WorkflowScope,
                      project: Project?,
                      spaceID: UUID?,
                      overwriting: URL?) throws -> URL {
        let scopes: WorkflowScopes
        if let editing = overwriting {
            scopes = scopesForFile(editing, scope: scope)   // edit in place -> the original file
        } else {
            scopes = WorkflowScopes(supportDir: WorkflowScopes.supportDir(),
                                    spaceID: spaceID, projectPath: project?.path)
        }
        return try WorkflowWriter(scopes: scopes).save(document, scope: scope, overwriting: overwriting)
    }

    /// Delete an authored workflow. Builds a writer scoped to the file's own scope so
    /// the writer's containment invariant holds (it refuses deletes outside its dirs).
    func deleteWorkflow(_ location: WorkflowLocation) throws {
        try WorkflowWriter(scopes: scopesForFile(location.url, scope: location.scope))
            .delete(at: location.url)
    }

    /// Spaces available as save targets (for the space-scope picker).
    var authoringSpaces: [Space] { workspace.spaces }

    /// All projects (for the project-scope picker when authoring globally).
    var authoringProjects: [Project] { workspace.spaces.flatMap(\.projects) }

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

    /// Make a workflow-launched session openable from the run view without
    /// stealing focus: record a terminal tab, but don't change tab/selection.
    func recordWorkflowSession(launch: SessionLaunch, nodeID: String) {
        guard launches[launch.sessionID] == nil else { return }
        let tab = TerminalTab(id: launch.sessionID, launch: launch, title: "workflow: \(nodeID)")
        openTerminals[launch.projectID, default: []].append(tab)
        launches[tab.id] = (launch.projectID, tab)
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
