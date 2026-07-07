# Orchestrator node — gated team proposal + execution (Phase 2, slice D1) — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An `.orchestrator` node runs a session that writes a team YAML; the manager parses it into a proposed child run, the user approves it at a gate, and the approved team runs as a nested sub-run under the existing budget/depth guardrails.

**Architecture:** The pure `WorkflowEngine` gains an orchestrator branch (session completion → `.proposeTeam` effect; `.teamProposed`/`.teamInvalid` events; `.gateApproved` → `.startProposedRun`). The `WorkflowManager` (which owns I/O) parses the team file, materializes a `.proposed` preview child, and — on approval — starts it through the *same* `startRun` path `.workflow` uses. Rendering reuses the existing inline nested-graph canvas.

**Tech Stack:** Swift 6 package (Swift 5 language mode), XCTest, `HelmCore` library + `Helm` app targets, Yams (via `WorkflowParser`).

**Spec:** `docs/superpowers/specs/2026-07-07-workflow-orchestrator-node-design.md`

---

## Background the implementer needs

- `NodeType` is `{ session, orchestrator, workflow }`. Today `.orchestrator` is **validator-rejected**; if allowed, it falls through to the **session-launch path** in `WorkflowEngine.launchEffect` (only `.workflow` branches away). That is exactly what an orchestrator's phase 1 wants — run a Claude session.
- The engine is **pure** (no file I/O). Parsing the team file is the **manager's** job. They coordinate via effects (engine→manager) and events (manager→engine), interpreted in `WorkflowManager.interpret`.
- An orchestrator node lives longer than a session node: `running (session) → awaitingGate (team proposed) → running (approved child team) → succeeded`. Reject = fail (D1); re-prompt is D2.
- The **team file path** is `<run.runDir>/team-<nodeID>.yaml` (absolute). The engine holds `run.runDir` and computes it, injects it into the orchestrator's prompt, and emits it in `.proposeTeam` so the session writes exactly where the manager reads.
- The approved team runs via `startRun(document:…runID:childRunID, depth: depth+1, chain: chain+[teamName])` — the *same* entry point `startSubRun` uses — so slice-C subtree budget and depth/cycle guards apply for free.
- `NodeRunStatus.proposed` is a **manager-only preview state**: it exists only on the preview child run (which has no engine). Once approved, `startRun` builds a fresh run with `.pending` nodes, so the engine never processes a `.proposed` node.

## File map

- `Sources/HelmCore/Workflow/WorkflowValidator.swift` — allow `.orchestrator`; require a recipe.
- `Sources/HelmCore/Workflow/WorkflowRun.swift` — `NodeRunStatus.proposed`.
- `Sources/Helm/Views/Workflow/WorkflowStatus.swift` — `.proposed` color/label.
- `Sources/HelmCore/Workflow/SessionLauncher.swift` — `.proposeTeam`/`.startProposedRun` effects, `.teamProposed`/`.teamInvalid` events.
- `Sources/HelmCore/Workflow/WorkflowEngine.swift` — orchestrator lifecycle.
- `Sources/HelmCore/Workflow/WorkflowManager.swift` — parse/materialize/gate/rehydrate.
- `Sources/Helm/Views/Workflow/WorkflowGraphCanvas.swift` — `nestedGraph` accepts `.orchestrator`.
- Tests under `Tests/HelmCoreTests/Workflow/`.

Baseline: `swift build` clean, `swift test` = **244 tests, 0 failures**. Ignore stale editor diagnostics — trust `swift build`/`swift test`.

---

## Task 1: Allow `.orchestrator` + `.proposed` status

**Files:**
- Modify: `Sources/HelmCore/Workflow/WorkflowValidator.swift` (lines 23-25, 39-42)
- Modify: `Sources/HelmCore/Workflow/WorkflowRun.swift:7-9`
- Modify: `Sources/Helm/Views/Workflow/WorkflowStatus.swift:6-26`
- Test: `Tests/HelmCoreTests/Workflow/WorkflowValidatorTests.swift`

- [ ] **Step 1: Write the failing tests**

Add to `WorkflowValidatorTests.swift`:

```swift
    func testOrchestratorNodeWithPromptIsValid() {
        let doc = WorkflowDocument(name: "w", nodes: [
            NodeDef(id: "o", type: .orchestrator, recipe: Recipe(promptTemplate: "plan a team")),
        ])
        XCTAssertTrue(WorkflowValidator.validate(doc).isEmpty)
    }

    func testOrchestratorNodeWithoutRecipeIsInvalid() {
        let doc = WorkflowDocument(name: "w", nodes: [
            NodeDef(id: "o", type: .orchestrator, recipe: Recipe()),
        ])
        XCTAssertTrue(WorkflowValidator.validate(doc).contains {
            if case .validation(let m) = $0 { return m.contains("needs a skill or prompt") }
            return false
        })
    }
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `swift test --filter WorkflowValidatorTests.testOrchestratorNodeWithPromptIsValid`
Expected: FAIL — the current validator emits "node type 'orchestrator' is not supported in this version", so `validate(doc)` is non-empty.

- [ ] **Step 3: Update the validator**

In `Sources/HelmCore/Workflow/WorkflowValidator.swift`, (a) extend the recipe requirement to orchestrators — replace the `node.type == .session` recipe check (lines 23-25):

```swift
            if (node.type == .session || node.type == .orchestrator)
                && node.recipe.skill == nil && node.recipe.promptTemplate == nil {
                errors.append(.validation("node \(node.id) needs a skill or prompt"))
            }
```

(b) Remove the orchestrator rejection block (lines 40-42):

```swift
            if node.type == .orchestrator {
                errors.append(.validation("node \(node.id): node type '\(node.type.rawValue)' is not supported in this version"))
            }
```

Delete those three lines entirely. Leave the surrounding `.workflow`/`workflowRef`/gate checks unchanged.

- [ ] **Step 4: Add `NodeRunStatus.proposed`**

In `Sources/HelmCore/Workflow/WorkflowRun.swift`, replace the enum (lines 7-9):

```swift
public enum NodeRunStatus: String, Codable, Sendable {
    case pending, blocked, running, awaitingGate, proposed, succeeded, failed, skipped
}
```

- [ ] **Step 5: Handle `.proposed` in the app's status mapping**

In `Sources/Helm/Views/Workflow/WorkflowStatus.swift`, add `.proposed` to both exhaustive switches. In `color(_:)` (lines 6-14):

```swift
    static func color(_ s: NodeRunStatus) -> Color {
        switch s {
        case .succeeded: return Theme.running          // green
        case .running:   return Theme.accent           // violet
        case .awaitingGate, .proposed: return Theme.warn   // amber
        case .failed:    return Theme.danger           // red
        case .pending, .blocked, .skipped: return Theme.textTertiary
        }
    }
```

In `label(_:)` (lines 16-26), add the `.proposed` arm:

```swift
    static func label(_ s: NodeRunStatus) -> String {
        switch s {
        case .succeeded: return "done"
        case .running: return "running"
        case .awaitingGate: return "awaiting gate"
        case .proposed: return "proposed"
        case .failed: return "failed"
        case .pending: return "pending"
        case .blocked: return "blocked"
        case .skipped: return "skipped"
        }
    }
```

- [ ] **Step 6: Run the tests + build**

Run: `swift build && swift test --filter WorkflowValidatorTests`
Expected: `Build complete!` (the exhaustive `NodeRunStatus` switches now cover `.proposed`) and the two new tests pass.

- [ ] **Step 7: Full suite**

Run: `swift test`
Expected: 246 tests, 0 failures (244 + 2). Any existing test that authored an orchestrator node expecting rejection would now fail — if so, that test encoded the old "not supported" behavior; update it to the new expectation (a valid orchestrator with a recipe passes). Note it in your report.

- [ ] **Step 8: Commit**

```bash
git add Sources/HelmCore/Workflow/WorkflowValidator.swift Sources/HelmCore/Workflow/WorkflowRun.swift Sources/Helm/Views/Workflow/WorkflowStatus.swift Tests/HelmCoreTests/Workflow/WorkflowValidatorTests.swift
git commit -m "feat(workflow): allow orchestrator node type; add NodeRunStatus.proposed"
```

---

## Task 2: Engine orchestrator lifecycle

**Files:**
- Modify: `Sources/HelmCore/Workflow/SessionLauncher.swift:41-56`
- Modify: `Sources/HelmCore/Workflow/WorkflowEngine.swift`
- Test: `Tests/HelmCoreTests/Workflow/WorkflowEngineTests.swift`

- [ ] **Step 1: Write the failing tests**

Add to `WorkflowEngineTests.swift` (helper `root` = any URL; if the test file lacks one, use `URL(fileURLWithPath: "/tmp/helm-orch")`):

```swift
    private func orchEngine(depth: Int = 0, chain: [String] = [], maxDepth: Int? = nil) -> (WorkflowEngine, UUID, URL) {
        let root = URL(fileURLWithPath: "/tmp/helm-orch")
        let defaults = maxDepth.map { ParamSet(maxDepth: $0) } ?? ParamSet()
        let doc = WorkflowDocument(name: "root", defaults: defaults, nodes: [
            NodeDef(id: "orch", type: .orchestrator, recipe: Recipe(promptTemplate: "plan it")),
        ])
        let runID = UUID()
        let engine = WorkflowEngine(document: doc, runID: runID, projectRoot: root, inputs: [:],
                                    sessionIDFactory: { "s1" }, depth: depth,
                                    chain: chain.isEmpty ? ["root"] : chain)
        return (engine, runID, root)
    }

    func testOrchestratorLaunchesSessionWithTeamPathInPrompt() {
        let (engine, _, _) = orchEngine()
        guard case .launch(let nl)? = engine.start().first else { return XCTFail("expected .launch") }
        XCTAssertEqual(nl.nodeID, "orch")
        XCTAssertTrue(nl.prompt.contains("team-orch.yaml"), "prompt must name the team path")
    }

    func testOrchestratorSessionCompletionProposesTeam() {
        let (engine, _, _) = orchEngine()
        _ = engine.start()
        let effects = engine.handle(.sessionCompleted(sessionID: "s1"))
        guard case .proposeTeam(let nodeID, let path, let depth, let chain)? = effects.first
        else { return XCTFail("expected .proposeTeam") }
        XCTAssertEqual(nodeID, "orch")
        XCTAssertEqual(path, engine.run.runDir + "/team-orch.yaml")
        XCTAssertEqual(depth, 0)
        XCTAssertEqual(chain, ["root"])
        XCTAssertEqual(engine.run.nodeRun(id: "orch")?.status, .running)   // stays running until proposed
    }

    func testTeamProposedAwaitsGate() {
        let (engine, _, _) = orchEngine()
        _ = engine.start(); _ = engine.handle(.sessionCompleted(sessionID: "s1"))
        let childID = UUID()
        let effects = engine.handle(.teamProposed(nodeID: "orch", childRunID: childID))
        XCTAssertEqual(effects, [.awaitGate(nodeID: "orch")])
        XCTAssertEqual(engine.run.nodeRun(id: "orch")?.status, .awaitingGate)
        XCTAssertEqual(engine.run.nodeRun(id: "orch")?.childRunID, childID)
        XCTAssertEqual(engine.run.status, .paused)
    }

    func testGateApprovedStartsProposedRun() {
        let (engine, _, _) = orchEngine()
        _ = engine.start(); _ = engine.handle(.sessionCompleted(sessionID: "s1"))
        let childID = UUID()
        _ = engine.handle(.teamProposed(nodeID: "orch", childRunID: childID))
        let effects = engine.handle(.gateApproved(nodeID: "orch"))
        guard case .startProposedRun(let nodeID, let cid, let depth, let chain)? = effects.first
        else { return XCTFail("expected .startProposedRun") }
        XCTAssertEqual(nodeID, "orch"); XCTAssertEqual(cid, childID)
        XCTAssertEqual(depth, 0); XCTAssertEqual(chain, ["root"])
        XCTAssertEqual(engine.run.nodeRun(id: "orch")?.status, .running)
        XCTAssertEqual(engine.run.status, .running)
    }

    func testApprovedTeamCompletionSucceedsOrchestrator() {
        let (engine, _, _) = orchEngine()
        _ = engine.start(); _ = engine.handle(.sessionCompleted(sessionID: "s1"))
        let childID = UUID()
        _ = engine.handle(.teamProposed(nodeID: "orch", childRunID: childID))
        _ = engine.handle(.gateApproved(nodeID: "orch"))
        let effects = engine.handle(.subRunFinished(childRunID: childID, success: true))
        XCTAssertEqual(engine.run.nodeRun(id: "orch")?.status, .succeeded)   // NOT re-proposed
        XCTAssertEqual(engine.run.status, .succeeded)
        XCTAssertTrue(effects.contains(.finished(success: true)))
    }

    func testTeamInvalidFailsViaOnFailure() {
        let (engine, _, _) = orchEngine()
        _ = engine.start(); _ = engine.handle(.sessionCompleted(sessionID: "s1"))
        _ = engine.handle(.teamInvalid(nodeID: "orch", reason: "bad yaml"))
        XCTAssertEqual(engine.run.nodeRun(id: "orch")?.status, .failed)
        XCTAssertEqual(engine.run.status, .failed)
    }

    func testOrchestratorDepthExceededFailsWithoutProposing() {
        // depth 1, maxDepth 1 → depth+1 = 2 > 1 → fail at completion, no .proposeTeam.
        let (engine, _, _) = orchEngine(depth: 1, chain: ["a", "root"], maxDepth: 1)
        _ = engine.start()
        let effects = engine.handle(.sessionCompleted(sessionID: "s1"))
        XCTAssertEqual(engine.run.nodeRun(id: "orch")?.status, .failed)
        XCTAssertFalse(effects.contains { if case .proposeTeam = $0 { return true }; return false })
    }
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `swift test --filter WorkflowEngineTests.testOrchestratorSessionCompletionProposesTeam`
Expected: FAIL to compile — `.proposeTeam`/`.teamProposed`/`.teamInvalid`/`.startProposedRun` don't exist yet.

- [ ] **Step 3: Add the effect + event cases**

In `Sources/HelmCore/Workflow/SessionLauncher.swift`, replace the two enums (lines 41-56):

```swift
/// Side effects the engine asks the host to perform.
public enum EngineEffect: Sendable, Equatable {
    case launch(NodeLaunch)
    case startSubRun(SubRunLaunch)
    case proposeTeam(nodeID: String, path: String, depth: Int, chain: [String])
    case startProposedRun(nodeID: String, childRunID: UUID, depth: Int, chain: [String])
    case awaitGate(nodeID: String)
    case nodeFailed(nodeID: String, reason: String)
    case finished(success: Bool)
}

/// Events the host feeds back into the engine.
public enum EngineEvent: Sendable, Equatable {
    case sessionCompleted(sessionID: String)
    case subRunFinished(childRunID: UUID, success: Bool)
    case teamProposed(nodeID: String, childRunID: UUID)
    case teamInvalid(nodeID: String, reason: String)
    case gateApproved(nodeID: String)
    case gateRejected(nodeID: String)
}
```

- [ ] **Step 4: Add the team-path helper**

In `Sources/HelmCore/Workflow/WorkflowEngine.swift`, add near `node(_:)` (end of the class, ~line 291):

```swift
    /// Absolute path where an orchestrator node's session writes its proposed team.
    private func teamPath(_ nodeID: String) -> String { run.runDir + "/team-\(nodeID).yaml" }
```

- [ ] **Step 5: Inject the team path into the orchestrator prompt**

In `buildPrompt(for:completionToken:)` (lines 271-277), insert the orchestrator instruction before the `helm_complete` reminder:

```swift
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
        }
        prompt += "\n\nRemember: end this step by calling the `helm_complete` tool with your task_id (given in your system prompt)."
        return prompt
    }
```

- [ ] **Step 6: Reset `childRunID` when the orchestrator session (re)launches**

In `launchEffect(for:)` (lines 186-190), so a retry re-plans (re-proposes) rather than falling through to succeed, add the reset inside the `run.update`:

```swift
        run.update(def.id) {
            $0.status = .running; $0.startedAt = Date()
            $0.sessionIDs.append(sessionID); $0.resolvedParams = resolved; $0.attempts += 1
            $0.completionToken = token
            if def.type == .orchestrator { $0.childRunID = nil }   // re-plan on relaunch
        }
```

- [ ] **Step 7: Branch `onCompleted` for orchestrators**

Replace `onCompleted(nodeID:)` (lines 106-117):

```swift
    private func onCompleted(nodeID: String) -> [EngineEffect] {
        guard let def = node(nodeID) else { return [] }
        let started = run.nodeRun(id: nodeID)?.startedAt ?? run.startedAt
        run.update(nodeID) { $0.artifacts = artifacts.resolveAvailableOutputs(def.outputs, since: started) }
        // An orchestrator's SESSION completing (child not yet started) proposes a team rather than
        // succeeding. When its approved child later finishes (childRunID set), fall through to succeed.
        if def.type == .orchestrator && run.nodeRun(id: nodeID)?.childRunID == nil {
            let resolved = run.nodeRun(id: nodeID)?.resolvedParams ?? ParamSet()
            let maxDepth = resolved.maxDepth ?? 2
            if depth + 1 > maxDepth {
                return handleFailure(def, resolved: resolved, reason: "maxDepth \(maxDepth) exceeded", retryable: false)
            }
            return [.proposeTeam(nodeID: nodeID, path: teamPath(nodeID), depth: depth, chain: chain)]
        }
        if def.gate == .manual {
            run.update(nodeID) { $0.status = .awaitingGate }
            run.status = .paused
            return [.awaitGate(nodeID: nodeID)]
        }
        run.update(nodeID) { $0.status = .succeeded; $0.endedAt = Date() }
        return advance()
    }
```

- [ ] **Step 8: Handle the new events + the orchestrator approve branch**

In `handle(_:)` (lines 68-99), add the two new event cases and modify `.gateApproved`. Replace the whole `switch event { … }` body's `.gateApproved` case and add the new cases so the switch reads:

```swift
    public func handle(_ event: EngineEvent) -> [EngineEffect] {
        switch event {
        case .sessionCompleted(let sessionID):
            guard let nodeID = sessionToNode[sessionID] else { return [] }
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
            return run.status == .running ? effects + advance() : effects
        case .gateApproved(let nodeID):
            guard run.nodeRun(id: nodeID)?.status == .awaitingGate else { return [] }
            if node(nodeID)?.type == .orchestrator, let childID = run.nodeRun(id: nodeID)?.childRunID {
                childRunToNode[childID] = nodeID   // so .subRunFinished for the team resolves to this node
                run.update(nodeID) { $0.status = .running }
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
```

- [ ] **Step 9: Run the tests to verify they pass**

Run: `swift test --filter WorkflowEngineTests`
Expected: PASS — the 8 new tests + all prior engine tests (session/workflow/gate behavior unchanged: a non-orchestrator manual gate still succeeds+advances on approve).

- [ ] **Step 10: Full suite + commit**

Run: `swift build && swift test`
Expected: `Build complete!`, 254 tests, 0 failures (246 + 8).

```bash
git add Sources/HelmCore/Workflow/SessionLauncher.swift Sources/HelmCore/Workflow/WorkflowEngine.swift Tests/HelmCoreTests/Workflow/WorkflowEngineTests.swift
git commit -m "feat(workflow): orchestrator engine lifecycle — propose team, gate, start approved run"
```

---

## Task 3: Manager — parse, materialize, gate, rehydrate

**Files:**
- Modify: `Sources/HelmCore/Workflow/WorkflowManager.swift`
- Test: `Tests/HelmCoreTests/Workflow/WorkflowManagerTests.swift`

- [ ] **Step 1: Write the failing tests**

Add to `WorkflowManagerTests.swift` (uses `root: URL!`, `FakeSessionLauncher`, `drainCompletions`). Helper to write a team file for the just-launched orchestrator:

```swift
    private func writeTeam(_ manager: WorkflowManager, _ runID: UUID, node: String, yaml: String) throws {
        let dir = manager.run(id: runID)!.runDir
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try yaml.write(toFile: dir + "/team-\(node).yaml", atomically: true, encoding: .utf8)
    }

    private func orchDoc(_ defaults: ParamSet = ParamSet()) -> WorkflowDocument {
        WorkflowDocument(name: "root", defaults: defaults, nodes: [
            NodeDef(id: "orch", type: .orchestrator, recipe: Recipe(promptTemplate: "plan")),
        ])
    }

    func testOrchestratorProposesAndRunsTeam() throws {
        let launcher = FakeSessionLauncher(projectRoot: root)
        let manager = WorkflowManager(launcher: launcher)
        let runID = manager.startRun(document: orchDoc(), projectRoot: root, inputs: [:])
        try writeTeam(manager, runID, node: "orch", yaml: """
        name: team
        nodes:
          - id: worker
            recipe: { prompt: do the thing }
        """)
        let token = manager.run(id: runID)!.nodeRun(id: "orch")!.completionToken!
        manager.completeByToken(token)

        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "orch")?.status, .awaitingGate)
        let childID = manager.run(id: runID)!.nodeRun(id: "orch")!.childRunID!
        XCTAssertEqual(manager.run(id: childID)?.nodeRuns.first?.status, .proposed)
        XCTAssertEqual(manager.run(id: childID)?.nodeRuns.first?.nodeID, "worker")

        manager.approveGate(runID: runID, nodeID: "orch")
        XCTAssertTrue(launcher.launches.contains { $0.nodeID == "worker" })
        XCTAssertEqual(manager.run(id: childID)?.nodeRun(id: "worker")?.status, .running)
    }

    func testOrchestratorRejectDiscardsProposal() throws {
        let manager = WorkflowManager(launcher: FakeSessionLauncher(projectRoot: root))
        let runID = manager.startRun(document: orchDoc(), projectRoot: root, inputs: [:])
        try writeTeam(manager, runID, node: "orch", yaml: "name: team\nnodes:\n  - id: worker\n    recipe: { prompt: go }\n")
        manager.completeByToken(manager.run(id: runID)!.nodeRun(id: "orch")!.completionToken!)
        let childID = manager.run(id: runID)!.nodeRun(id: "orch")!.childRunID!
        XCTAssertNotNil(manager.run(id: childID))
        manager.rejectGate(runID: runID, nodeID: "orch")
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "orch")?.status, .failed)
        XCTAssertNil(manager.run(id: childID))   // preview discarded
    }

    func testOrchestratorInvalidTeamFailsViaOnFailure() {
        let manager = WorkflowManager(launcher: FakeSessionLauncher(projectRoot: root))
        let runID = manager.startRun(document: orchDoc(), projectRoot: root, inputs: [:])
        // No team file written → parse fails.
        manager.completeByToken(manager.run(id: runID)!.nodeRun(id: "orch")!.completionToken!)
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "orch")?.status, .failed)
        XCTAssertEqual(manager.run(id: runID)?.status, .failed)
    }

    func testOrchestratorInvalidTeamSkipsUnderSkipPolicy() {
        let manager = WorkflowManager(launcher: FakeSessionLauncher(projectRoot: root))
        let runID = manager.startRun(document: orchDoc(ParamSet(onFailure: .skip)), projectRoot: root, inputs: [:])
        manager.completeByToken(manager.run(id: runID)!.nodeRun(id: "orch")!.completionToken!)
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "orch")?.status, .skipped)
    }

    func testOrchestratorTeamCountsTowardRootBudget() throws {
        // maxAgents 1: the orchestrator session is agent 1; the team's worker would be agent 2 → breach.
        let launcher = FakeSessionLauncher(projectRoot: root)
        let manager = WorkflowManager(launcher: launcher)
        let runID = manager.startRun(document: orchDoc(ParamSet(budget: Budget(maxAgents: 1))),
                                     projectRoot: root, inputs: [:])
        try writeTeam(manager, runID, node: "orch", yaml: "name: team\nnodes:\n  - id: worker\n    recipe: { prompt: go }\n")
        manager.completeByToken(manager.run(id: runID)!.nodeRun(id: "orch")!.completionToken!)
        manager.approveGate(runID: runID, nodeID: "orch")
        XCTAssertFalse(launcher.launches.contains { $0.nodeID == "worker" })
        XCTAssertEqual(manager.run(id: runID)?.status, .failed)
        XCTAssertEqual(manager.run(id: runID)?.error, "budget exceeded: maxAgents 1")
    }

    func testRehydrateGatedOrchestratorRematerializesProposal() throws {
        let runID = UUID(); let childID = UUID()
        let orchRunDir = root.appendingPathComponent(".helm/runs/\(runID.uuidString)").path
        try FileManager.default.createDirectory(atPath: orchRunDir, withIntermediateDirectories: true)
        try "name: team\nnodes:\n  - id: worker\n    recipe: { prompt: go }\n"
            .write(toFile: orchRunDir + "/team-orch.yaml", atomically: true, encoding: .utf8)
        let persisted = WorkflowRun(
            id: runID, workflowName: "root", workflowVersion: 1, runDir: orchRunDir,
            inputs: [:], status: .paused,
            nodeRuns: [NodeRun(nodeID: "orch", status: .awaitingGate, sessionIDs: ["s1"],
                               attempts: 1, startedAt: Date(), completionToken: "T", childRunID: childID)])
        let launcher = FakeSessionLauncher(projectRoot: root)
        let manager = WorkflowManager(launcher: launcher)
        manager.rehydrate(run: persisted, document: orchDoc())
        XCTAssertEqual(manager.run(id: childID)?.nodeRuns.first?.status, .proposed)   // preview rebuilt
        manager.approveGate(runID: runID, nodeID: "orch")
        XCTAssertTrue(launcher.launches.contains { $0.nodeID == "worker" })
    }
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `swift test --filter WorkflowManagerTests.testOrchestratorProposesAndRunsTeam`
Expected: FAIL — `interpret` has no `.proposeTeam`/`.startProposedRun` handling, so the switch won't compile (non-exhaustive over `EngineEffect`).

- [ ] **Step 3: Handle the new effects in `interpret`**

In `Sources/HelmCore/Workflow/WorkflowManager.swift`, add two cases to the `switch effect` in `interpret(_:runID:)` (after the `.startSubRun` case, before `.awaitGate`):

```swift
            case .proposeTeam(let nodeID, let path, let depth, let chain):
                proposeTeam(runID: runID, nodeID: nodeID, path: path, depth: depth, chain: chain)
            case .startProposedRun(_, let childRunID, let depth, let chain):
                startProposedRun(runID: runID, childRunID: childRunID, depth: depth, chain: chain)
```

- [ ] **Step 4: Add the manager methods**

Add these methods to `WorkflowManager` (place after `startSubRun(_:parentRunID:)`, ~line 314):

```swift
    /// An orchestrator session finished: parse its team file and materialize a `.proposed` preview
    /// child, then gate it (`.teamProposed`). A parse error or a cycle routes back through `onFailure`.
    private func proposeTeam(runID: UUID, nodeID: String, path: String, depth: Int, chain: [String]) {
        guard let engine = engines[runID] else { return }
        let childDoc: WorkflowDocument
        do {
            let yaml = try String(contentsOf: URL(fileURLWithPath: path), encoding: .utf8)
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
```

- [ ] **Step 5: Clean up the preview on reject**

Replace `rejectGate(runID:nodeID:)` (lines 111-114):

```swift
    public func rejectGate(runID: UUID, nodeID: String) {
        guard let engine = engines[runID] else { return }
        let childID = run(id: runID)?.nodeRun(id: nodeID)?.childRunID
        interpret(engine.handle(.gateRejected(nodeID: nodeID)), runID: runID)
        if let childID { discardProposal(childID) }   // no-op for a plain manual gate (childID == nil)
    }
```

- [ ] **Step 6: Rematerialize proposals on rehydrate**

In `rehydrate(run:document:)`, add the call between `relinkSubRuns()` and `recomputeAgentBudgets()` (line 79-80):

```swift
        relinkSubRuns()
        rematerializeProposals()
        recomputeAgentBudgets()
        onRunChanged?(run)
```

- [ ] **Step 7: Run the tests to verify they pass**

Run: `swift test --filter WorkflowManagerTests`
Expected: PASS — the 6 new tests + all prior manager tests (session/workflow/budget/onFailure behavior unchanged).

- [ ] **Step 8: Full suite + commit**

Run: `swift build && swift test`
Expected: `Build complete!`, 260 tests, 0 failures (254 + 6).

```bash
git add Sources/HelmCore/Workflow/WorkflowManager.swift Tests/HelmCoreTests/Workflow/WorkflowManagerTests.swift
git commit -m "feat(workflow): manager parses orchestrator team, materializes proposed child, gates + runs it"
```

---

## Task 4: Render the proposed team inline

**Files:**
- Modify: `Sources/Helm/Views/Workflow/WorkflowGraphCanvas.swift:35-40`

SwiftUI — build-verified + manual (no snapshot infra), per Phase 1C convention. The proposed team's `documents[childRunID]`/`runs[childRunID]` are already populated by Task 3, and `WorkflowRunView` already passes `childRun`/`childNodes`, so this one guard is all the wiring the canvas needs.

- [ ] **Step 1: Accept `.orchestrator` in `nestedGraph`**

In `Sources/Helm/Views/Workflow/WorkflowGraphCanvas.swift`, replace `nestedGraph(for:_:)` (lines 35-40):

```swift
    private func nestedGraph(for node: NodeDef, _ nr: NodeRun) -> (run: WorkflowRun, nodes: [NodeDef])? {
        guard node.type == .workflow || node.type == .orchestrator,
              let childID = nr.childRunID,
              let cRun = childRun(childID), let cNodes = childNodes(childID), !cNodes.isEmpty
        else { return nil }
        return (cRun, cNodes)
    }
```

- [ ] **Step 2: Build + full suite**

Run: `swift build && swift test`
Expected: `Build complete!`, 260 tests, 0 failures (no new tests — the proposed-team data path is unit-tested in Task 3; the inline rendering reuses the existing `.workflow` path).

- [ ] **Step 3: Manual verification note + commit**

Manually verify (or note pending, per the repo's manual-UI convention): an orchestrator node, after its session completes, shows an inline sub-graph of amber `.proposed` cards under its card; the node inspector shows the existing Approve/Reject gate box (it triggers on `.awaitingGate`); Approve flips the cards to running/done; Reject removes the sub-graph and marks the orchestrator failed.

```bash
git add Sources/Helm/Views/Workflow/WorkflowGraphCanvas.swift
git commit -m "feat(workflow): render an orchestrator's proposed/running team inline"
```

---

## Self-Review (completed by plan author)

**Spec coverage:**
- §1 node type & validator (allow `.orchestrator`, require recipe) → Task 1.
- §2 lifecycle (running → awaitingGate → running child → succeeded; reject → failed) → Task 2 (engine) + Task 3 (manager).
- §3 engine ↔ manager vocabulary (`.proposeTeam`/`.startProposedRun` effects, `.teamProposed`/`.teamInvalid` events, team-path in the prompt, `.gateApproved` orchestrator branch, depth check) → Task 2.
- §4 orchestrator prompt seeding (team path injected) → Task 2 Step 5.
- §5 manager parse/materialize/gate/cleanup (`proposeTeam`, `materializePreview`, `startProposedRun`, `discardProposal`) → Task 3.
- §6 rendering (`NodeRunStatus.proposed` + color/label; `nestedGraph` accepts `.orchestrator`) → Task 1 + Task 4.
- §7 rehydration (`rematerializeProposals` re-parses the on-disk team file) → Task 3.
- §8 guardrails (budget/depth inherited) → verified by Task 2's depth test + Task 3's budget test (no new enforcement code).
- Edge cases (invalid/missing team → onFailure; cycle; depth-exceeded; reject cleanup) → Task 2 + Task 3 tests.

**Placeholder scan:** none — every code step is complete; every run step has an exact command + expected count. Task 4's SwiftUI is manual-verified per convention, over Task-1..3 unit-tested data.

**Type consistency:** `EngineEffect.proposeTeam(nodeID:path:depth:chain:)` / `.startProposedRun(nodeID:childRunID:depth:chain:)`, `EngineEvent.teamProposed(nodeID:childRunID:)` / `.teamInvalid(nodeID:reason:)`, `teamPath(_:)`, `proposeTeam`/`materializePreview`/`startProposedRun`/`discardProposal`/`rematerializeProposals`, and `NodeRunStatus.proposed` are used identically across Tasks 1-4. The team path formula `<run.runDir>/team-<nodeID>.yaml` matches in the engine (emit) and the manager (rehydrate). The orchestrator branch in `onCompleted` keys on `childRunID == nil` (session vs. approved-child completion), and `.gateApproved` sets `childRunToNode[childID]` so the team's `.subRunFinished` resolves back to the orchestrator node — the two halves that make the lifecycle close.
