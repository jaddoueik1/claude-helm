import Foundation
import Observation

/// A pre-approval estimate of a proposed team's agent cost vs. the subtree budget (slice C).
/// `adds` counts nodes that launch a session directly (`.session` + `.orchestrator`); `hasNested` is
/// true when the team also contains subtree-spawning nodes (`.workflow`/`.orchestrator`), so `adds` is
/// then a lower bound.
public struct TeamProjection: Sendable, Equatable {
    public let adds: Int
    public let hasNested: Bool
    public let used: Int
    public let cap: Int?
    public var overBudget: Bool { cap.map { used + adds > $0 } ?? false }
}

/// Drives one or more `WorkflowEngine`s against a real (or fake) `SessionLauncher`,
/// persists each run to `run.json`, and exposes run state for the UI. Pure of
/// AppKit — the app injects a concrete launcher and forwards gate events. Node
/// completion arrives via ``completeByToken(_:)`` (the `helm_complete` MCP tool),
/// never process exit.
@MainActor
@Observable
public final class WorkflowManager {
    /// Every run started this launch, newest last. Observable for the UI (Phase 1C).
    public private(set) var runs: [WorkflowRun] = []

    /// Fired after any run's state is persisted. Handy for notifications and tests.
    public var onRunChanged: ((WorkflowRun) -> Void)?

    private let launcher: SessionLauncher
    private let sessionIDFactory: () -> String
    private var engines: [UUID: WorkflowEngine] = [:]
    private var stores: [UUID: RunStore] = [:]
    private var documents: [UUID: WorkflowDocument] = [:]
    private struct SessionInfo { let runID: UUID; let token: String; let projectRoot: URL }
    private var sessionInfo: [String: SessionInfo] = [:]
    private let workflowResolver: (String) -> WorkflowDocument?
    private struct SubRunLink { let parentRunID: UUID; let parentNodeID: String }
    private var subRunParent: [UUID: SubRunLink] = [:]
    private var agentCap: [UUID: Int] = [:]         // root run id → maxAgents cap
    private var agentsLaunched: [UUID: Int] = [:]   // root run id → sessions launched in the subtree

    public init(launcher: SessionLauncher,
                workflowResolver: @escaping (String) -> WorkflowDocument? = { _ in nil },
                sessionIDFactory: @escaping () -> String = { UUID().uuidString.lowercased() }) {
        self.launcher = launcher
        self.workflowResolver = workflowResolver
        self.sessionIDFactory = sessionIDFactory
    }

    // MARK: - Launch

    /// Start a new run of `document` rooted at `projectRoot`. Returns the run id.
    @discardableResult
    public func startRun(document: WorkflowDocument, projectRoot: URL,
                         inputs: [String: String], runID: UUID = UUID(),
                         depth: Int = 0, chain: [String] = []) -> UUID {
        let engine = WorkflowEngine(document: document, runID: runID, projectRoot: projectRoot,
                                    inputs: inputs, sessionIDFactory: sessionIDFactory,
                                    depth: depth, chain: chain)
        engines[runID] = engine
        documents[runID] = document
        stores[runID] = RunStore(runDir: URL(fileURLWithPath: engine.run.runDir))
        try? stores[runID]?.saveDocument(document)   // sidecar: rehydrate from this exact doc, not a mutable named source
        if depth == 0 {
            agentCap[runID] = document.defaults.budget?.maxAgents
            agentsLaunched[runID] = 0
        }
        interpret(engine.start(), runID: runID)
        return runID
    }

    /// Re-register a persisted, non-terminal run after an app relaunch so its completion calls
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
        relinkSubRuns()
        rematerializeProposals()
        recomputeAgentBudgets()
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

    /// The workflow completion MCP tool fired for a node, identified by its unique
    /// completion token (delivered via `POST /internal/complete`). Advance the owning
    /// run. A call for an unknown/stale token — already-completed node, cancelled run,
    /// or a duplicate — is a harmless no-op (the engine ignores completions for a node
    /// that is not `.running`).
    public func completeByToken(_ token: String) {
        guard !token.isEmpty else { return }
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
        let nr = run(id: runID)?.nodeRun(id: nodeID)
        let isOrchestrator = documents[runID]?.nodes.first { $0.id == nodeID }?.type == .orchestrator
        if isOrchestrator {
            // Discard only an unapproved PREVIEW (childRunID at the gate is a preview; once approved it
            // points at the live running team, which must not be torn out by a stale/mis-timed call).
            if nr?.status == .awaitingGate, let childID = nr?.childRunID { discardProposal(childID) }
            interpret(engine.handle(.rejectTeam(nodeID: nodeID)), runID: runID)   // routes through onFailure
        } else {
            interpret(engine.handle(.gateRejected(nodeID: nodeID)), runID: runID)   // plain manual gate: hard fail
        }
    }

    /// Revise an orchestrator's proposed team: drop the rejected preview and re-run the orchestrator
    /// session with the user's feedback (threaded into its prompt), which proposes a revised team.
    public func reviseGate(runID: UUID, nodeID: String, feedback: String) {
        guard let engine = engines[runID] else { return }
        let nr = run(id: runID)?.nodeRun(id: nodeID)
        if nr?.status == .awaitingGate, let childID = nr?.childRunID { discardProposal(childID) }
        interpret(engine.handle(.reviseTeam(nodeID: nodeID, feedback: feedback)), runID: runID)
    }

    public func run(id: UUID) -> WorkflowRun? { runs.first { $0.id == id } }

    /// The root of `runID`'s subtree (walk `subRunParent` up). Enforcement calls this only for a run
    /// whose engine is still live (see the guard in `interpret`), so its ancestor chain is intact.
    private func rootRunID(_ runID: UUID) -> UUID {
        var r = runID
        while let p = subRunParent[r]?.parentRunID { r = p }
        return r
    }

    /// A root run plus every descendant. Walks BOTH the live `subRunParent` links (accurate during an
    /// active launch, before the parent's `childRunID` has been synced into `runs[]`) AND each run's
    /// persisted `NodeRun.childRunID` (survives completion — includes finished nested runs for the meter).
    public func subtreeRunIDs(_ rootID: UUID) -> [UUID] {
        var result = [rootID]
        var frontier = [rootID]
        while let rid = frontier.popLast() {
            var kids = subRunParent.filter { $0.value.parentRunID == rid }.map(\.key)
            if let r = run(id: rid) { kids += r.nodeRuns.compactMap(\.childRunID) }
            for child in Set(kids) where run(id: child) != nil && !result.contains(child) {
                result.append(child); frontier.append(child)
            }
        }
        return result
    }

    /// Live agent usage for a root run's subtree: sessions launched vs the cap (`nil` = no cap).
    public func agentUsage(_ rootID: UUID) -> (used: Int, cap: Int?) {
        (agentsLaunched[rootID] ?? 0, agentCap[rootID])
    }

    /// Pre-approval agent-budget projection for an orchestrator node's *proposed* team, or `nil` when
    /// the node is not an orchestrator awaiting its gate with a parsed proposal.
    public func teamAgentProjection(runID: UUID, nodeID: String) -> TeamProjection? {
        guard documents[runID]?.nodes.first(where: { $0.id == nodeID })?.type == .orchestrator,
              let nr = run(id: runID)?.nodeRun(id: nodeID), nr.status == .awaitingGate,
              let childID = nr.childRunID, let team = documents[childID] else { return nil }
        let adds = team.nodes.filter { $0.type == .session || $0.type == .orchestrator }.count
        let hasNested = team.nodes.contains { $0.type == .workflow || $0.type == .orchestrator }
        let usage = agentUsage(rootRunID(runID))
        return TeamProjection(adds: adds, hasNested: hasNested, used: usage.used, cap: usage.cap)
    }

    /// Budget breach: tear down the whole subtree. The breaching node + the root run get `reason`;
    /// other in-flight descendants are cancelled. Bypasses `onFailure` (unconditional stop).
    private func haltSubtreeForBudget(root: UUID, breachRunID: UUID, nodeID: String, reason: String) {
        // Capture current engine state into runs[] for the breaching run AND every ancestor up to
        // the root. For a nested breach, the root (and any intermediate parent) is still mid-way
        // through its OWN `interpret()` call further up the stack — it hasn't reached its own
        // `sync()` yet, so it may not be in `runs[]` at all. Without this, the loop below can't find
        // it to mark it `.failed`.
        var rid = breachRunID
        sync(runID: rid)
        while rid != root, let parent = subRunParent[rid]?.parentRunID {
            rid = parent
            sync(runID: rid)
        }
        let subtree = subtreeRunIDs(root)
        for rid in subtree { engines[rid] = nil }
        if let i = runs.firstIndex(where: { $0.id == breachRunID }),
           let j = runs[i].nodeRuns.firstIndex(where: { $0.nodeID == nodeID }) {
            runs[i].nodeRuns[j].status = .failed
            runs[i].nodeRuns[j].error = reason
            runs[i].nodeRuns[j].endedAt = Date()
        }
        for rid in subtree {
            guard let i = runs.firstIndex(where: { $0.id == rid }) else { continue }
            let before = runs[i].status
            let terminal: [RunStatus] = [.succeeded, .failed, .cancelled, .completedWithSkips]
            if rid == root || rid == breachRunID { runs[i].status = .failed; runs[i].error = reason }
            else if !terminal.contains(runs[i].status) { runs[i].status = .cancelled }
            subRunParent[rid] = nil
            if runs[i].status != before {
                try? stores[rid]?.save(runs[i]); onRunChanged?(runs[i])
            }
        }
    }

    /// After rehydration, re-derive each root's cap + launched-count from persisted state.
    private func recomputeAgentBudgets() {
        for run in runs where !isSubRun(run.id) {
            agentCap[run.id] = documents[run.id]?.defaults.budget?.maxAgents
            var visited = Set<UUID>()
            agentsLaunched[run.id] = countSubtreeSessions(
                run.id, projectRoot: Self.projectRoot(forRunDir: run.runDir), visited: &visited)
        }
    }

    /// Total sessions across a subtree, reading `run.json` for `childRunID`-referenced runs not held
    /// in memory (a nested run that finished before relaunch isn't loaded but its agents still count).
    private func countSubtreeSessions(_ rid: UUID, projectRoot: URL, visited: inout Set<UUID>) -> Int {
        guard visited.insert(rid).inserted else { return 0 }
        let r = run(id: rid)
            ?? (try? RunStore(runDir: projectRoot.appendingPathComponent(".helm/runs/\(rid.uuidString)")).load())
        guard let r else { return 0 }
        var total = r.nodeRuns.reduce(0) { $0 + $1.sessionIDs.count }
        for child in r.nodeRuns.compactMap(\.childRunID) {
            total += countSubtreeSessions(child, projectRoot: projectRoot, visited: &visited)
        }
        return total
    }

    /// True when `runID` is a nested run (has a live parent link, or — after relaunch —
    /// some parent node references it via `childRunID`). Used to keep sub-runs out of the
    /// top-level run lists; they appear only inline under their parent.
    public func isSubRun(_ runID: UUID) -> Bool {
        if subRunParent[runID] != nil { return true }
        return runs.contains { $0.nodeRuns.contains { $0.childRunID == runID } }
    }

    /// The parsed definition backing a run — powers the inspector's bindings + provenance.
    public func document(for runID: UUID) -> WorkflowDocument? { documents[runID] }

    /// Runs whose run dir lives under `projectPath` (the per-project tab's list).
    /// Anchors on the `.helm/runs/` segment so a sibling project whose path is a
    /// string prefix (e.g. `proj` vs `proj-v2`) doesn't leak in.
    public func runs(inProject projectPath: String) -> [WorkflowRun] {
        let base = projectPath.hasSuffix("/") ? String(projectPath.dropLast()) : projectPath
        let prefix = base + "/.helm/runs/"
        return runs.filter { $0.runDir.hasPrefix(prefix) && !isSubRun($0.id) }
    }

    /// Cancel a running/paused run: mark it `.cancelled`, stop advancing it (later
    /// completion calls for its sessions become no-ops), and persist. The live session
    /// keeps running; the user can close it from the Session tab.
    public func cancelRun(runID: UUID) {
        guard let idx = runs.firstIndex(where: { $0.id == runID }),
              runs[idx].status == .running || runs[idx].status == .paused else { return }
        runs[idx].status = .cancelled
        engines[runID] = nil
        try? stores[runID]?.save(runs[idx])
        onRunChanged?(runs[idx])

        // Cascade DOWN to in-flight children (drop each link before recursing so the
        // child's own direct-cancel path below doesn't misattribute it to this parent).
        let childIDs = subRunParent.filter { $0.value.parentRunID == runID }.map(\.key)
        for childID in childIDs { subRunParent[childID] = nil; cancelRun(runID: childID) }

        // If this run is itself a nested child being cancelled DIRECTLY (its link survived
        // the cascade above), tell its parent's engine the child failed so the parent's
        // .workflow node isn't stranded .running. During a downward cascade this is a no-op
        // (the caller already cleared this run's link before recursing).
        if let parent = subRunParent[runID] {
            subRunParent[runID] = nil
            if let parentEngine = engines[parent.parentRunID] {
                interpret(parentEngine.handle(.subRunFinished(childRunID: runID, success: false)),
                          runID: parent.parentRunID)
            }
        }
    }

    /// After rehydration, restore `subRunParent` links for any running `.workflow` node
    /// whose child run is present and still in flight — so a child completing post-relaunch
    /// advances its parent. Idempotent; safe to call after each rehydrate regardless of order.
    private func relinkSubRuns() {
        for parent in runs {
            for nodeRun in parent.nodeRuns where nodeRun.status == .running {
                guard let childID = nodeRun.childRunID, let child = run(id: childID),
                      child.status == .running || child.status == .paused else { continue }
                subRunParent[childID] = SubRunLink(parentRunID: parent.id, parentNodeID: nodeRun.nodeID)
            }
        }
    }

    // MARK: - Effect interpretation

    private func interpret(_ effects: [EngineEffect], runID: UUID) {
        for effect in effects {
            // A nested budget breach can tear this run's subtree down mid-batch (dropping our engine).
            // Stop then — a later sibling effect would mis-resolve its root and slip past the cap.
            guard engines[runID] != nil else { return }
            switch effect {
            case .launch(let nodeLaunch):
                let root = rootRunID(runID)
                if let cap = agentCap[root], (agentsLaunched[root] ?? 0) >= cap {
                    haltSubtreeForBudget(root: root, breachRunID: runID,
                                         nodeID: nodeLaunch.nodeID,
                                         reason: "budget exceeded: maxAgents \(cap)")
                    return   // subtree torn down; stop processing this batch
                }
                agentsLaunched[root, default: 0] += 1
                sessionInfo[nodeLaunch.sessionID] = SessionInfo(
                    runID: runID, token: nodeLaunch.completionToken,
                    projectRoot: URL(fileURLWithPath: nodeLaunch.workingDirectory))
                launcher.launch(nodeLaunch)
            case .startSubRun(let launch):
                startSubRun(launch, parentRunID: runID)
            case .proposeTeam(let nodeID, let path, let depth, let chain):
                proposeTeam(runID: runID, nodeID: nodeID, path: path, depth: depth, chain: chain)
            case .startProposedRun(_, let childRunID, let depth, let chain):
                startProposedRun(runID: runID, childRunID: childRunID, depth: depth, chain: chain)
            case .awaitGate, .nodeFailed, .finished:
                break   // reflected in engine.run, mirrored by sync() below
            }
        }
        sync(runID: runID)
        notifyParentIfTerminal(runID: runID)
    }

    /// Turn a `.startSubRun` effect into a real nested run. Failure to resolve or a
    /// missing required child param fails the parent node immediately (no doomed run).
    private func startSubRun(_ launch: SubRunLaunch, parentRunID: UUID) {
        func failParent() {
            guard let engine = engines[parentRunID] else { return }
            interpret(engine.handle(.subRunFinished(childRunID: launch.childRunID, success: false)),
                      runID: parentRunID)
        }
        guard let childDoc = workflowResolver(launch.workflowRef) else { return failParent() }
        let missing = childDoc.params.filter { $0.required && launch.inputs[$0.name] == nil }
        guard missing.isEmpty else { return failParent() }
        subRunParent[launch.childRunID] = SubRunLink(parentRunID: parentRunID, parentNodeID: launch.parentNodeID)
        startRun(document: childDoc, projectRoot: URL(fileURLWithPath: launch.workingDirectory),
                 inputs: launch.inputs, runID: launch.childRunID,
                 depth: launch.depth, chain: launch.chain)
    }

    /// An orchestrator session finished: parse its team file and materialize a `.proposed` preview
    /// child, then gate it (`.teamProposed`). A parse error or a cycle routes back through `onFailure`.
    private func proposeTeam(runID: UUID, nodeID: String, path: String, depth: Int, chain: [String]) {
        guard let engine = engines[runID] else { return }
        let yaml: String
        do {
            yaml = try String(contentsOf: URL(fileURLWithPath: path), encoding: .utf8)
        } catch {
            interpret(engine.handle(.teamInvalid(nodeID: nodeID, reason: "team file not found at \(path)")), runID: runID)
            return
        }
        let childDoc: WorkflowDocument
        do {
            childDoc = try WorkflowParser.parse(yaml: yaml)
        } catch {
            interpret(engine.handle(.teamInvalid(nodeID: nodeID, reason: "invalid team: \(error)")), runID: runID)
            return
        }
        if chain.contains(childDoc.name) {
            interpret(engine.handle(.teamInvalid(nodeID: nodeID,
                reason: "team '\(childDoc.name)' would recurse (cycle)")), runID: runID)
            return
        }
        let childRunID = UUID()
        materializePreview(childRunID: childRunID, childDoc: childDoc,
                           parentRunID: runID, parentNodeID: nodeID)
        interpret(engine.handle(.teamProposed(nodeID: nodeID, childRunID: childRunID)), runID: runID)
    }

    /// Build an in-memory `.proposed` preview run for a parsed team (NOT persisted — it is
    /// reconstructable from the team file on rehydrate). Linked under its parent so the subtree
    /// budget + root-resolution treat it as part of the run.
    private func materializePreview(childRunID: UUID, childDoc: WorkflowDocument,
                                    parentRunID: UUID, parentNodeID: String) {
        guard let parentDir = run(id: parentRunID)?.runDir else { return }
        let projectRoot = Self.projectRoot(forRunDir: parentDir)
        documents[childRunID] = childDoc
        let preview = WorkflowRun(
            id: childRunID, workflowName: childDoc.name, workflowVersion: childDoc.version,
            runDir: projectRoot.appendingPathComponent(".helm/runs/\(childRunID.uuidString)").path,
            inputs: [:], status: .paused,
            nodeRuns: childDoc.nodes.map { NodeRun(nodeID: $0.id, status: .proposed) })
        if let idx = runs.firstIndex(where: { $0.id == childRunID }) { runs[idx] = preview }
        else { runs.append(preview) }
        subRunParent[childRunID] = SubRunLink(parentRunID: parentRunID, parentNodeID: parentNodeID)
        onRunChanged?(preview)
    }

    /// An approved team starts as a nested run at the same `childRunID` (replacing the preview),
    /// bounded by the parent's depth/chain so it inherits budget + recursion guards.
    private func startProposedRun(runID: UUID, childRunID: UUID, depth: Int, chain: [String]) {
        guard let childDoc = documents[childRunID], let parentDir = run(id: runID)?.runDir else {
            // Preview absent (e.g. rehydrate couldn't find the team file) — fail the parent node.
            if let engine = engines[runID] {
                interpret(engine.handle(.subRunFinished(childRunID: childRunID, success: false)), runID: runID)
            }
            return
        }
        startRun(document: childDoc, projectRoot: Self.projectRoot(forRunDir: parentDir),
                 inputs: [:], runID: childRunID, depth: depth + 1, chain: chain + [childDoc.name])
    }

    /// Drop an unapproved team preview (on reject).
    private func discardProposal(_ childRunID: UUID) {
        runs.removeAll { $0.id == childRunID }
        documents[childRunID] = nil
        subRunParent[childRunID] = nil
    }

    /// After relaunch, rebuild the in-memory preview for any orchestrator node paused at its gate:
    /// re-parse its on-disk team file (the preview itself was never persisted) so approval still works.
    private func rematerializeProposals() {
        for run in runs {
            guard let doc = documents[run.id] else { continue }
            for nr in run.nodeRuns where nr.status == .awaitingGate {
                guard doc.nodes.first(where: { $0.id == nr.nodeID })?.type == .orchestrator,
                      let childID = nr.childRunID, self.run(id: childID) == nil else { continue }
                let teamPath = run.runDir + "/team-\(nr.nodeID).yaml"
                guard let yaml = try? String(contentsOf: URL(fileURLWithPath: teamPath), encoding: .utf8),
                      let childDoc = try? WorkflowParser.parse(yaml: yaml) else { continue }
                materializePreview(childRunID: childID, childDoc: childDoc,
                                   parentRunID: run.id, parentNodeID: nr.nodeID)
            }
        }
    }

    /// When a child run reaches a terminal state, report success/failure to the parent node.
    private func notifyParentIfTerminal(runID: UUID) {
        guard let run = run(id: runID),
              run.status == .succeeded || run.status == .failed
                || run.status == .cancelled || run.status == .completedWithSkips,
              let parent = subRunParent[runID] else { return }
        // Clear the link BEFORE recursing: interpret() tail-calls notifyParentIfTerminal again,
        // so a cascading failure must not re-fire .subRunFinished for this same child.
        subRunParent[runID] = nil
        guard let parentEngine = engines[parent.parentRunID] else { return }
        let ok = run.status == .succeeded || run.status == .completedWithSkips
        interpret(parentEngine.handle(.subRunFinished(childRunID: runID, success: ok)),
                  runID: parent.parentRunID)
    }

    private func sync(runID: UUID) {
        guard let engine = engines[runID] else { return }
        let run = engine.run
        if let idx = runs.firstIndex(where: { $0.id == runID }) {
            guard runs[idx] != run else { return }   // no-op event (e.g. a duplicate completion call)
            runs[idx] = run
        } else {
            runs.append(run)
        }
        try? stores[runID]?.save(run)
        onRunChanged?(run)
    }
}
