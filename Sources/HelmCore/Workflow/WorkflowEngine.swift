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
    private let completionToken: () -> String
    private let childRunIDFactory: () -> UUID
    private var childRunToNode: [UUID: String] = [:]
    private let depth: Int
    private let chain: [String]

    public init(document: WorkflowDocument, runID: UUID, projectRoot: URL,
                inputs: [String: String],
                sessionIDFactory: @escaping () -> String = { UUID().uuidString },
                completionTokenFactory: @escaping () -> String = { UUID().uuidString },
                childRunIDFactory: @escaping () -> UUID = { UUID() },
                depth: Int = 0, chain: [String] = []) {
        self.document = document
        self.projectRoot = projectRoot
        self.artifacts = ArtifactStore(projectRoot: projectRoot)
        self.nextSessionID = sessionIDFactory
        self.completionToken = completionTokenFactory
        self.childRunIDFactory = childRunIDFactory
        self.depth = depth
        self.chain = chain.isEmpty ? [document.name] : chain
        var run = WorkflowRun(
            id: runID, workflowName: document.name, workflowVersion: document.version,
            runDir: projectRoot.appendingPathComponent(".helm/runs/\(runID.uuidString)").path,
            inputs: inputs)
        run.nodeRuns = document.nodes.map { NodeRun(nodeID: $0.id) }
        self.run = run
    }

    /// Rebuild an engine for a persisted, still-in-flight `run` after an app relaunch.
    /// Adopts the persisted state verbatim (does not re-`start()`) and restores the
    /// session→node map for nodes still running, so a completion call that arrives post-relaunch
    /// resolves to the right node and advances the run.
    public init(resuming run: WorkflowRun, document: WorkflowDocument, projectRoot: URL,
                sessionIDFactory: @escaping () -> String = { UUID().uuidString },
                completionTokenFactory: @escaping () -> String = { UUID().uuidString },
                childRunIDFactory: @escaping () -> UUID = { UUID() }) {
        self.document = document
        self.projectRoot = projectRoot
        self.artifacts = ArtifactStore(projectRoot: projectRoot)
        self.nextSessionID = sessionIDFactory
        self.completionToken = completionTokenFactory
        self.childRunIDFactory = childRunIDFactory
        self.depth = 0
        self.chain = [document.name]
        self.run = run
        for nodeRun in run.nodeRuns where nodeRun.status == .running {
            if let sessionID = nodeRun.sessionIDs.last { sessionToNode[sessionID] = nodeRun.nodeID }
            if let childRunID = nodeRun.childRunID { childRunToNode[childRunID] = nodeRun.nodeID }
        }
    }

    // MARK: - Public loop

    public func start() -> [EngineEffect] { advance() }

    public func handle(_ event: EngineEvent) -> [EngineEffect] {
        switch event {
        case .sessionCompleted(let sessionID):
            guard let nodeID = sessionToNode[sessionID] else { return [] }
            // Ignore completions for a node no longer running (gate-approved, cancelled,
            // or a duplicate confirmation).
            guard run.nodeRun(id: nodeID)?.status == .running else { return [] }
            sessionToNode[sessionID] = nil
            return onCompleted(nodeID: nodeID)
        case .subRunFinished(let childRunID, let success):
            guard let nodeID = childRunToNode[childRunID] else { return [] }
            guard run.nodeRun(id: nodeID)?.status == .running else { return [] }
            childRunToNode[childRunID] = nil
            if success { return onCompleted(nodeID: nodeID) }
            guard let def = node(nodeID) else { return [] }
            let resolved = run.nodeRun(id: nodeID)?.resolvedParams ?? ParamSet()
            let effects = handleFailure(def, resolved: resolved, reason: "nested workflow failed")
            // Skip left the run running with a newly-skipped node — advance to propagate + finalize.
            // Halt set run.status = .failed (advance no-ops). Retry returns a fresh .startSubRun.
            return run.status == .running ? effects + advance() : effects
        case .teamProposed(let nodeID, let childRunID):
            guard run.nodeRun(id: nodeID)?.status == .running else { return [] }
            run.update(nodeID) { $0.childRunID = childRunID; $0.status = .awaitingGate }
            run.status = .paused
            return [.awaitGate(nodeID: nodeID)]
        case .teamInvalid(let nodeID, let reason):
            guard let def = node(nodeID), run.nodeRun(id: nodeID)?.status == .running else { return [] }
            let resolved = run.nodeRun(id: nodeID)?.resolvedParams ?? ParamSet()
            let effects = handleFailure(def, resolved: resolved, reason: reason)
            // Skip → advance to propagate + finalize; halt → run already .failed (advance no-ops);
            // retry → a fresh .launch (re-run the orchestrator session).
            return run.status == .running ? effects + advance() : effects
        case .reviseTeam(let nodeID, let feedback):
            guard let def = node(nodeID), def.type == .orchestrator,
                  run.nodeRun(id: nodeID)?.status == .awaitingGate else { return [] }
            run.update(nodeID) { $0.rejectionFeedback = feedback }
            run.status = .running
            return launchEffect(for: def)   // re-launch the session; buildPrompt threads the feedback
        case .rejectTeam(let nodeID):
            guard let def = node(nodeID), def.type == .orchestrator,
                  run.nodeRun(id: nodeID)?.status == .awaitingGate else { return [] }
            run.status = .running   // resume from the paused gate before applying onFailure
            let resolved = run.nodeRun(id: nodeID)?.resolvedParams ?? ParamSet()
            let effects = handleFailure(def, resolved: resolved, reason: "team rejected")
            // Skip → advance to propagate + finalize; halt → run already .failed; retry → a fresh .launch.
            return run.status == .running ? effects + advance() : effects
        case .gateApproved(let nodeID):
            guard run.nodeRun(id: nodeID)?.status == .awaitingGate else { return [] }
            if node(nodeID)?.type == .orchestrator, let childID = run.nodeRun(id: nodeID)?.childRunID {
                childRunToNode[childID] = nodeID   // so .subRunFinished for the team resolves to this node
                run.update(nodeID) { $0.status = .running; $0.rejectionFeedback = nil }   // approved → feedback no longer applies
                run.status = .running
                return [.startProposedRun(nodeID: nodeID, childRunID: childID, depth: depth, chain: chain)]
            }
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

    /// The node's completion signal arrived (the model called the `helm_complete` tool).
    /// Bind whatever declared outputs exist (best-effort — a missing output is no longer
    /// a failure now that the tool call, not the file, marks the end), then gate/advance.
    private func onCompleted(nodeID: String) -> [EngineEffect] {
        guard let def = node(nodeID) else { return [] }
        let started = run.nodeRun(id: nodeID)?.startedAt ?? run.startedAt
        run.update(nodeID) { $0.artifacts = artifacts.resolveAvailableOutputs(def.outputs, since: started) }
        if def.type == .orchestrator {
            // The orchestrator owns its own completion: its SESSION finishing (childRunID nil) proposes
            // a team; its approved child team finishing (childRunID set) succeeds the node. Never fall
            // through to the generic gate below — an authored `gate:` on an orchestrator is ignored.
            if run.nodeRun(id: nodeID)?.childRunID == nil {
                let resolved = run.nodeRun(id: nodeID)?.resolvedParams ?? ParamSet()
                let maxDepth = resolved.maxDepth ?? 2
                if depth + 1 > maxDepth {
                    return handleFailure(def, resolved: resolved, reason: "maxDepth \(maxDepth) exceeded", retryable: false)
                }
                return [.proposeTeam(nodeID: nodeID, path: teamPath(nodeID), depth: depth, chain: chain)]
            }
            run.update(nodeID) { $0.status = .succeeded; $0.endedAt = Date() }
            return advance()
        }
        if def.gate == .manual {
            run.update(nodeID) { $0.status = .awaitingGate }
            run.status = .paused
            return [.awaitGate(nodeID: nodeID)]
        }
        run.update(nodeID) { $0.status = .succeeded; $0.endedAt = Date() }
        return advance()
    }

    // MARK: - Advancing

    private func advance() -> [EngineEffect] {
        // A terminal run never advances again; a late completion for an orphaned
        // session (e.g. a sibling launched before a guard failure) is a no-op.
        guard run.status == .running || run.status == .paused else { return [] }
        propagateSkips()

        let completed = Set(run.nodeRuns.filter { $0.status == .succeeded }.map(\.nodeID))
        let runnable: [NodeDef]
        do { runnable = try WorkflowScheduler.runnable(nodes: document.nodes, completed: completed) }
        catch { run.status = .failed; return [.finished(success: false)] }

        let pending = runnable.filter { run.nodeRun(id: $0.id)?.status == .pending }
        var effects: [EngineEffect] = []
        for def in pending {
            effects.append(contentsOf: launchEffect(for: def))
            if run.status == .failed { break }
        }
        if run.status == .failed { return effects }
        // A node just skipped in this batch cascades to its dependents; then finalize if done.
        propagateSkips()
        effects.append(contentsOf: finalizeIfDone())
        return effects
    }

    /// A still-pending node whose any dependency is `.skipped` becomes `.skipped`, to a fixpoint.
    private func propagateSkips() {
        var changed = true
        while changed {
            changed = false
            let skipped = Set(run.nodeRuns.filter { $0.status == .skipped }.map(\.nodeID))
            for def in document.nodes where run.nodeRun(id: def.id)?.status == .pending {
                if def.needs.contains(where: { skipped.contains($0) }) {
                    run.update(def.id) { $0.status = .skipped; $0.error = "upstream skipped"; $0.endedAt = Date() }
                    changed = true
                }
            }
        }
    }

    /// If no node is still active, finalize the run: any failure → `.failed`; else any skip →
    /// `.completedWithSkips`; else `.succeeded`.
    private func finalizeIfDone() -> [EngineEffect] {
        let active = run.nodeRuns.contains {
            $0.status == .pending || $0.status == .running
                || $0.status == .blocked || $0.status == .awaitingGate
        }
        if active { return [] }
        if run.nodeRuns.contains(where: { $0.status == .failed }) {
            run.status = .failed; return [.finished(success: false)]
        }
        if run.nodeRuns.contains(where: { $0.status == .skipped }) {
            run.status = .completedWithSkips; return [.finished(success: true)]
        }
        run.status = .succeeded
        return [.finished(success: true)]
    }

    private func launchEffect(for def: NodeDef) -> [EngineEffect] {
        let resolved = resolver.resolve(layers: [def.params, document.defaults])
        if def.type == .workflow { return workflowEffect(for: def, resolved: resolved) }
        let sessionID = nextSessionID()
        sessionToNode[sessionID] = def.id
        let token = completionToken()
        let prompt = buildPrompt(for: def, completionToken: token)
        let systemPrompt = buildSystemPrompt(for: def, completionToken: token)
        run.update(def.id) {
            $0.status = .running; $0.startedAt = Date()
            $0.sessionIDs.append(sessionID); $0.resolvedParams = resolved; $0.attempts += 1
            $0.completionToken = token
            if def.type == .orchestrator { $0.childRunID = nil }   // re-plan on relaunch
        }
        return [.launch(NodeLaunch(nodeID: def.id, sessionID: sessionID, prompt: prompt,
                                   systemPrompt: systemPrompt, params: resolved,
                                   workingDirectory: projectRoot.path, completionToken: token))]
    }

    /// A `.workflow` node's execution failed. Consult `onFailure`: retry relaunches up to n
    /// attempts, skip marks the node `.skipped` (finalization happens in `advance()`), halt (or an
    /// exhausted retry) fails the node and the run. NEVER calls `advance()` — see the design's
    /// re-entrancy note: a guard failure runs inside `advance()`'s batch loop.
    private func handleFailure(_ def: NodeDef, resolved: ParamSet, reason: String,
                              retryable: Bool = true) -> [EngineEffect] {
        let attempts = run.nodeRun(id: def.id)?.attempts ?? 0
        switch resolved.onFailure ?? .halt {
        case .retry(let n) where retryable && attempts < n:
            return launchEffect(for: def)   // fresh attempt; workflowEffect increments attempts
        case .skip:
            run.update(def.id) {
                $0.status = .skipped; $0.error = reason
                if $0.startedAt == nil { $0.startedAt = Date() }
                $0.endedAt = Date()
            }
            return []
        default:   // .halt, retry exhausted, or a non-retryable (deterministic-guard) failure
            run.update(def.id) {
                $0.status = .failed; $0.error = reason
                if $0.startedAt == nil { $0.startedAt = Date() }
                $0.endedAt = Date()
            }
            run.status = .failed
            return [.nodeFailed(nodeID: def.id, reason: reason)]
        }
    }

    /// A `.workflow` node starts a nested run instead of a session. Guards recursion
    /// (maxDepth + cycle) in the pure engine so the manager never has to.
    private func workflowEffect(for def: NodeDef, resolved: ParamSet) -> [EngineEffect] {
        let ref = def.workflowRef ?? ""
        // Count every launch attempt (even one that trips a guard) so retry advances and terminates.
        run.update(def.id) { $0.attempts += 1; $0.resolvedParams = resolved }
        let maxDepth = resolved.maxDepth ?? 2
        if depth + 1 > maxDepth {
            return handleFailure(def, resolved: resolved, reason: "maxDepth \(maxDepth) exceeded", retryable: false)
        }
        if chain.contains(ref) {
            return handleFailure(def, resolved: resolved, reason: "workflow '\(ref)' would recurse (cycle)", retryable: false)
        }

        let childRunID = childRunIDFactory()
        childRunToNode[childRunID] = def.id
        let vars = resolveVars(for: def)
        var inputs: [String: String] = [:]
        for (key, template) in def.with { inputs[key] = applyVars(template, vars) }
        run.update(def.id) {
            $0.status = .running; $0.startedAt = Date(); $0.childRunID = childRunID
        }
        return [.startSubRun(SubRunLaunch(parentNodeID: def.id, childRunID: childRunID,
                                          workflowRef: ref, inputs: inputs,
                                          depth: depth + 1, chain: chain + [ref],
                                          workingDirectory: projectRoot.path))]
    }

    /// Run inputs plus this node's resolved upstream artifact paths — the `{{var}}` values.
    private func resolveVars(for def: NodeDef) -> [String: String] {
        var vars = run.inputs
        for (inputName, binding) in def.inputs {
            // binding.from is "<nodeId>.<outputName>"
            let parts = binding.from.split(separator: ".", maxSplits: 1).map(String.init)
            if parts.count == 2, let path = run.nodeRun(id: parts[0])?.artifacts[parts[1]] {
                vars[inputName] = path
            }
        }
        return vars
    }

    private func applyVars(_ template: String, _ vars: [String: String]) -> String {
        var out = template
        for (key, value) in vars { out = out.replacingOccurrences(of: "{{\(key)}}", with: value) }
        return out
    }

    private func buildPrompt(for def: NodeDef, completionToken: String) -> String {
        let vars = resolveVars(for: def)
        var prompt = applyVars(def.recipe.promptTemplate ?? "", vars)
        if let skill = def.recipe.skill { prompt = "Use the \(skill) skill.\n\n" + prompt }
        if def.type == .orchestrator {
            prompt += """
            \n\nYou are the orchestrator for this step. Design a team of workflow steps to accomplish \
            the task above — do NOT do the work yourself. Express the team as a workflow YAML document \
            in the standard schema (a top-level `name:` and a `nodes:` list; each node has an `id`, an \
            optional `needs:` list, and a `recipe` with a `skill` or `prompt`). Write that YAML to the \
            absolute path `\(teamPath(def.id))`.
            """
            if let feedback = run.nodeRun(id: def.id)?.rejectionFeedback, !feedback.isEmpty {
                prompt += """
                \n\nYour PREVIOUS proposal (at `\(teamPath(def.id))`) was rejected with this feedback: \
                \(feedback)
                Read that file, revise the team accordingly, and write the updated YAML to the same path.
                """
            }
        }
        prompt += "\n\nRemember: end this step by calling the `helm_complete` tool with your task_id (given in your system prompt)."
        return prompt
    }

    /// The mandatory workflow contract, appended to Claude Code's default system prompt.
    /// Carries the node's task id (= its completion token) and forces the run's only
    /// exit — the `helm_complete` tool call — so a node reliably reaches its end state.
    private func buildSystemPrompt(for def: NodeDef, completionToken token: String) -> String {
        """
        You are running as an automated step in a Helm workflow. Your task id for this \
        step is `\(token)`. This step does not end until you call the `helm_complete` tool \
        with task_id="\(token)". You MUST call it exactly once, as your final action, after \
        the task is fully complete — do not stop, yield, or hand back control without calling it.
        """
    }

    private func node(_ id: String) -> NodeDef? { document.nodes.first { $0.id == id } }

    /// Absolute path where an orchestrator node's session writes its proposed team.
    private func teamPath(_ nodeID: String) -> String { run.runDir + "/team-\(nodeID).yaml" }
}
