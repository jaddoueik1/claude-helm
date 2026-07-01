import Foundation

/// Pure orchestration loop. Emits ``EngineEffect``s and consumes ``EngineEvent``s.
/// Holds no I/O — the host performs effects and feeds results back.
public final class WorkflowEngine {
    public private(set) var run: WorkflowRun
    private let document: WorkflowDocument
    private let projectRoot: URL
    private let resolver = ParamResolver()
    private let artifacts: ArtifactStore
    private var sessionToNode: [String: String] = [:]
    private let nextSessionID: () -> String

    public init(document: WorkflowDocument, runID: UUID, projectRoot: URL,
                inputs: [String: String],
                sessionIDFactory: @escaping () -> String = { UUID().uuidString }) {
        self.document = document
        self.projectRoot = projectRoot
        self.artifacts = ArtifactStore(projectRoot: projectRoot)
        self.nextSessionID = sessionIDFactory
        var run = WorkflowRun(
            id: runID, workflowName: document.name, workflowVersion: document.version,
            runDir: projectRoot.appendingPathComponent(".helm/runs/\(runID.uuidString)").path,
            inputs: inputs)
        run.nodeRuns = document.nodes.map { NodeRun(nodeID: $0.id) }
        self.run = run
    }

    // MARK: - Public loop

    public func start() -> [EngineEffect] { advance() }

    public func handle(_ event: EngineEvent) -> [EngineEffect] {
        switch event {
        case .sessionStopped(let sessionID):
            guard let nodeID = sessionToNode[sessionID] else { return [] }
            // Ignore duplicate / out-of-order stop events for a node that is no
            // longer running (real Stop hooks can fire more than once).
            guard run.nodeRun(id: nodeID)?.status == .running else { return [] }
            sessionToNode[sessionID] = nil
            return complete(nodeID: nodeID)
        case .gateApproved(let nodeID):
            guard run.nodeRun(id: nodeID)?.status == .awaitingGate else { return [] }
            run.update(nodeID) { $0.status = .succeeded; $0.endedAt = Date() }
            run.status = .running
            return advance()
        case .gateRejected(let nodeID):
            guard run.nodeRun(id: nodeID)?.status == .awaitingGate else { return [] }
            run.update(nodeID) { $0.status = .failed; $0.error = "gate rejected"; $0.endedAt = Date() }
            run.status = .failed
            return [.nodeFailed(nodeID: nodeID, reason: "gate rejected")]
        }
    }

    // MARK: - Completion

    private func complete(nodeID: String) -> [EngineEffect] {
        guard let def = node(nodeID) else { return [] }
        let started = run.nodeRun(id: nodeID)?.startedAt ?? run.startedAt
        do {
            let resolved = try artifacts.resolveOutputs(def.outputs, since: started)
            run.update(nodeID) { $0.artifacts = resolved }
        } catch {
            return fail(nodeID: nodeID, reason: "\(error)")
        }
        if def.gate == .manual {
            run.update(nodeID) { $0.status = .awaitingGate }
            run.status = .paused
            return [.awaitGate(nodeID: nodeID)]
        }
        run.update(nodeID) { $0.status = .succeeded; $0.endedAt = Date() }
        return advance()
    }

    private func fail(nodeID: String, reason: String) -> [EngineEffect] {
        run.update(nodeID) { $0.status = .failed; $0.error = reason; $0.endedAt = Date() }
        run.status = .failed   // Phase 1A supports onFailure: halt; skip/retry land with the orchestrator.
        return [.nodeFailed(nodeID: nodeID, reason: reason)]
    }

    // MARK: - Advancing

    private func advance() -> [EngineEffect] {
        let completed = Set(run.nodeRuns.filter { $0.status == .succeeded }.map(\.nodeID))
        let runnable: [NodeDef]
        do { runnable = try WorkflowScheduler.runnable(nodes: document.nodes, completed: completed) }
        catch { run.status = .failed; return [.finished(success: false)] }

        let pending = runnable.filter { run.nodeRun(id: $0.id)?.status == .pending }
        if pending.isEmpty {
            if completed.count == document.nodes.count {
                run.status = .succeeded
                return [.finished(success: true)]
            }
            return []   // either paused at a gate, or running nodes still in flight
        }

        var effects: [EngineEffect] = []
        for def in pending { effects.append(launchEffect(for: def)) }
        return effects
    }

    private func launchEffect(for def: NodeDef) -> EngineEffect {
        let sessionID = nextSessionID()
        sessionToNode[sessionID] = def.id
        let resolved = resolver.resolve(layers: [def.params, document.defaults])
        let prompt = buildPrompt(for: def)
        run.update(def.id) {
            $0.status = .running; $0.startedAt = Date()
            $0.sessionIDs.append(sessionID); $0.resolvedParams = resolved; $0.attempts += 1
        }
        return .launch(NodeLaunch(nodeID: def.id, sessionID: sessionID, prompt: prompt,
                                  params: resolved, workingDirectory: projectRoot.path))
    }

    private func buildPrompt(for def: NodeDef) -> String {
        var vars = run.inputs
        for (inputName, binding) in def.inputs {
            // binding.from is "<nodeId>.<outputName>"
            let parts = binding.from.split(separator: ".", maxSplits: 1).map(String.init)
            if parts.count == 2, let path = run.nodeRun(id: parts[0])?.artifacts[parts[1]] {
                vars[inputName] = path
            }
        }
        var prompt = def.recipe.promptTemplate ?? ""
        for (key, value) in vars { prompt = prompt.replacingOccurrences(of: "{{\(key)}}", with: value) }
        if let skill = def.recipe.skill { prompt = "Use the \(skill) skill.\n\n" + prompt }
        return prompt
    }

    private func node(_ id: String) -> NodeDef? { document.nodes.first { $0.id == id } }
}
