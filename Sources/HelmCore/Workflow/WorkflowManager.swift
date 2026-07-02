import Foundation
import Observation

/// Drives one or more `WorkflowEngine`s against a real (or fake) `SessionLauncher`,
/// persists each run to `run.json`, and exposes run state for the UI. Pure of
/// AppKit — the app injects a concrete launcher and forwards Stop-hook + gate
/// events. Node completion arrives via ``sessionStopped(sessionID:)`` (the Stop
/// hook), never process exit.
@MainActor
@Observable
public final class WorkflowManager {
    /// Every run started this launch, newest last. Observable for the UI (Phase 1C).
    public private(set) var runs: [WorkflowRun] = []

    /// Fired after any run's state is persisted. Handy for notifications and tests.
    public var onRunChanged: ((WorkflowRun) -> Void)?

    private let launcher: SessionLauncher
    private let sessionIDFactory: () -> String
    private let probe: CompletionProbe
    private var engines: [UUID: WorkflowEngine] = [:]
    private var stores: [UUID: RunStore] = [:]
    private var documents: [UUID: WorkflowDocument] = [:]
    private struct SessionInfo { let runID: UUID; let token: String; let projectRoot: URL }
    private var sessionInfo: [String: SessionInfo] = [:]

    public init(launcher: SessionLauncher,
                sessionIDFactory: @escaping () -> String = { UUID().uuidString.lowercased() },
                probe: CompletionProbe = TranscriptCompletionProbe()) {
        self.launcher = launcher
        self.sessionIDFactory = sessionIDFactory
        self.probe = probe
    }

    // MARK: - Launch

    /// Start a new run of `document` rooted at `projectRoot`. Returns the run id.
    @discardableResult
    public func startRun(document: WorkflowDocument, projectRoot: URL,
                         inputs: [String: String], runID: UUID = UUID()) -> UUID {
        let engine = WorkflowEngine(document: document, runID: runID, projectRoot: projectRoot,
                                    inputs: inputs, sessionIDFactory: sessionIDFactory)
        engines[runID] = engine
        documents[runID] = document
        stores[runID] = RunStore(runDir: URL(fileURLWithPath: engine.run.runDir))
        interpret(engine.start(), runID: runID)
        return runID
    }

    /// Re-register a persisted, non-terminal run after an app relaunch so its Stop hooks
    /// resume advancing it. `engines`/`sessionInfo` live only in memory, so without this a
    /// run whose session outlives (or completes across) a relaunch could never finish.
    /// No-op for terminal runs or one already loaded this launch.
    public func rehydrate(run: WorkflowRun, document: WorkflowDocument) {
        guard run.status == .running || run.status == .paused else { return }
        guard !runs.contains(where: { $0.id == run.id }) else { return }
        let projectRoot = Self.projectRoot(forRunDir: run.runDir)
        let engine = WorkflowEngine(resuming: run, document: document, projectRoot: projectRoot,
                                    sessionIDFactory: sessionIDFactory)
        engines[run.id] = engine
        documents[run.id] = document
        stores[run.id] = RunStore(runDir: URL(fileURLWithPath: run.runDir))
        runs.append(run)
        for nodeRun in run.nodeRuns where nodeRun.status == .running {
            guard let sessionID = nodeRun.sessionIDs.last else { continue }
            sessionInfo[sessionID] = SessionInfo(runID: run.id, token: nodeRun.completionToken ?? "",
                                                 projectRoot: projectRoot)
        }
        onRunChanged?(run)
    }

    /// `<projectRoot>/.helm/runs/<runID>` → `<projectRoot>`.
    static func projectRoot(forRunDir runDir: String) -> URL {
        URL(fileURLWithPath: runDir)         // …/.helm/runs/<id>
            .deletingLastPathComponent()     // …/.helm/runs
            .deletingLastPathComponent()     // …/.helm
            .deletingLastPathComponent()     // <projectRoot>
    }

    // MARK: - Events from the host

    /// The Stop hook fired for `sessionID`. A Stop fires every turn, so advance the run
    /// only once the model has emitted its completion sentinel into the transcript.
    public func sessionStopped(sessionID: String) {
        guard let info = sessionInfo[sessionID], let engine = engines[info.runID] else { return }
        guard probe.sawCompletion(sessionID: sessionID, token: info.token, projectRoot: info.projectRoot)
        else { return }   // just a turn boundary — keep waiting
        interpret(engine.handle(.sessionCompleted(sessionID: sessionID)), runID: info.runID)
    }

    /// The workflow completion MCP tool fired for a node, identified by its unique
    /// completion token (delivered via `POST /internal/complete`). Advance the owning
    /// run. A call for an unknown/stale token — already-completed node, cancelled run,
    /// or a duplicate — is a harmless no-op (the engine ignores completions for a node
    /// that is not `.running`).
    public func completeByToken(_ token: String) {
        guard let entry = sessionInfo.first(where: { $0.value.token == token }),
              let engine = engines[entry.value.runID] else { return }
        interpret(engine.handle(.sessionCompleted(sessionID: entry.key)), runID: entry.value.runID)
    }

    public func approveGate(runID: UUID, nodeID: String) {
        guard let engine = engines[runID] else { return }
        interpret(engine.handle(.gateApproved(nodeID: nodeID)), runID: runID)
    }

    public func rejectGate(runID: UUID, nodeID: String) {
        guard let engine = engines[runID] else { return }
        interpret(engine.handle(.gateRejected(nodeID: nodeID)), runID: runID)
    }

    public func run(id: UUID) -> WorkflowRun? { runs.first { $0.id == id } }

    /// The parsed definition backing a run — powers the inspector's bindings + provenance.
    public func document(for runID: UUID) -> WorkflowDocument? { documents[runID] }

    /// Runs whose run dir lives under `projectPath` (the per-project tab's list).
    /// Anchors on the `.helm/runs/` segment so a sibling project whose path is a
    /// string prefix (e.g. `proj` vs `proj-v2`) doesn't leak in.
    public func runs(inProject projectPath: String) -> [WorkflowRun] {
        let base = projectPath.hasSuffix("/") ? String(projectPath.dropLast()) : projectPath
        let prefix = base + "/.helm/runs/"
        return runs.filter { $0.runDir.hasPrefix(prefix) }
    }

    /// Cancel a running/paused run: mark it `.cancelled`, stop advancing it (later
    /// Stop events for its sessions become no-ops), and persist. The live session
    /// keeps running; the user can close it from the Session tab.
    public func cancelRun(runID: UUID) {
        guard let idx = runs.firstIndex(where: { $0.id == runID }),
              runs[idx].status == .running || runs[idx].status == .paused else { return }
        runs[idx].status = .cancelled
        engines[runID] = nil
        try? stores[runID]?.save(runs[idx])
        onRunChanged?(runs[idx])
    }

    // MARK: - Effect interpretation

    private func interpret(_ effects: [EngineEffect], runID: UUID) {
        for effect in effects {
            switch effect {
            case .launch(let nodeLaunch):
                sessionInfo[nodeLaunch.sessionID] = SessionInfo(
                    runID: runID, token: nodeLaunch.completionToken,
                    projectRoot: URL(fileURLWithPath: nodeLaunch.workingDirectory))
                launcher.launch(nodeLaunch)
            case .awaitGate, .nodeFailed, .finished:
                break   // reflected in engine.run, mirrored by sync() below
            }
        }
        sync(runID: runID)
    }

    private func sync(runID: UUID) {
        guard let engine = engines[runID] else { return }
        let run = engine.run
        if let idx = runs.firstIndex(where: { $0.id == runID }) {
            guard runs[idx] != run else { return }   // no-op event (e.g. a duplicate Stop hook)
            runs[idx] = run
        } else {
            runs.append(run)
        }
        try? stores[runID]?.save(run)
        onRunChanged?(run)
    }
}
