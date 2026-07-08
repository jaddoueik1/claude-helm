import XCTest
@testable import HelmCore

final class WorkflowEngineTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("helm-eng-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func doc(specGate: GateKind) -> WorkflowDocument {
        WorkflowDocument(
            name: "new-feature",
            defaults: ParamSet(model: "sonnet"),
            params: [RunInput(name: "feature", prompt: "?", required: true)],
            nodes: [
                NodeDef(id: "spec", recipe: Recipe(skill: "brainstorming",
                        promptTemplate: "Spec for: {{feature}}"),
                        outputs: ["spec": "spec.md"], gate: specGate),
                NodeDef(id: "plan", needs: ["spec"],
                        recipe: Recipe(promptTemplate: "Plan from {{spec}}"),
                        inputs: ["spec": ArtifactBinding(from: "spec.spec")],
                        outputs: ["plan": "plan.md"]),
            ])
    }

    private func diamondDoc() -> WorkflowDocument {
        WorkflowDocument(
            name: "diamond",
            nodes: [
                NodeDef(id: "root", recipe: Recipe(promptTemplate: "root"),
                        outputs: ["r": "root.md"]),
                NodeDef(id: "a", needs: ["root"], recipe: Recipe(promptTemplate: "a"),
                        outputs: ["a": "a.md"]),
                NodeDef(id: "b", needs: ["root"], recipe: Recipe(promptTemplate: "b"),
                        outputs: ["b": "b.md"]),
                NodeDef(id: "join", needs: ["a", "b"], recipe: Recipe(promptTemplate: "join"),
                        outputs: ["j": "join.md"]),
            ])
    }

    /// Drive every launch effect to completion automatically (auto-gates only).
    private func drain(_ engine: WorkflowEngine, _ launcher: FakeSessionLauncher,
                       initial: [EngineEffect]) -> [EngineEffect] {
        var queue = initial
        var terminal: [EngineEffect] = []
        while let effect = queue.first {
            queue.removeFirst()
            switch effect {
            case .launch(let l):
                launcher.record(l)
                queue.append(contentsOf: engine.handle(.sessionCompleted(sessionID: l.sessionID)))
            case .finished, .nodeFailed, .awaitGate, .startSubRun, .proposeTeam, .startProposedRun:
                terminal.append(effect)
            }
        }
        return terminal
    }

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

    func testOrchestratorIgnoresAuthoredManualGate() {
        let doc = WorkflowDocument(name: "root", nodes: [
            NodeDef(id: "orch", type: .orchestrator, recipe: Recipe(promptTemplate: "plan it"), gate: .manual),
        ])
        let engine = WorkflowEngine(document: doc, runID: UUID(), projectRoot: root,
                                    inputs: [:], sessionIDFactory: { "s1" })
        _ = engine.start(); _ = engine.handle(.sessionCompleted(sessionID: "s1"))
        let childID = UUID()
        _ = engine.handle(.teamProposed(nodeID: "orch", childRunID: childID))
        _ = engine.handle(.gateApproved(nodeID: "orch"))
        let effects = engine.handle(.subRunFinished(childRunID: childID, success: true))
        XCTAssertEqual(engine.run.nodeRun(id: "orch")?.status, .succeeded)   // NOT a second .awaitingGate
        XCTAssertEqual(engine.run.status, .succeeded)
        XCTAssertTrue(effects.contains(.finished(success: true)))
    }

    func testOrchestratorRetryAfterChildFailureResetsChildRunIDAndReplans() {
        let doc = WorkflowDocument(name: "root", defaults: ParamSet(onFailure: .retry(2)), nodes: [
            NodeDef(id: "orch", type: .orchestrator, recipe: Recipe(promptTemplate: "plan it")),
        ])
        let engine = WorkflowEngine(document: doc, runID: UUID(), projectRoot: root,
                                    inputs: [:], sessionIDFactory: { "s1" })
        _ = engine.start(); _ = engine.handle(.sessionCompleted(sessionID: "s1"))
        let childID = UUID()
        _ = engine.handle(.teamProposed(nodeID: "orch", childRunID: childID))
        _ = engine.handle(.gateApproved(nodeID: "orch"))
        // child team fails → attempts 1 < 2 → relaunch, which must reset childRunID to nil
        let effects = engine.handle(.subRunFinished(childRunID: childID, success: false))
        XCTAssertNil(engine.run.nodeRun(id: "orch")?.childRunID)
        XCTAssertEqual(engine.run.nodeRun(id: "orch")?.status, .running)
        guard case .launch(let l)? = effects.first else { return XCTFail("expected relaunch .launch") }
        // the relaunched session completes → must RE-PROPOSE (childRunID was reset), not succeed
        let effects2 = engine.handle(.sessionCompleted(sessionID: l.sessionID))
        XCTAssertTrue(effects2.contains { if case .proposeTeam = $0 { return true }; return false })
    }

    func testFullRunSucceedsAndSubstitutesArtifactPath() {
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = ["spec": ["spec.md"], "plan": ["plan.md"]]
        let engine = WorkflowEngine(
            document: doc(specGate: .auto), runID: UUID(), projectRoot: root,
            inputs: ["feature": "voice control"])

        let terminal = drain(engine, launcher, initial: engine.start())

        XCTAssertEqual(terminal, [.finished(success: true)])
        XCTAssertEqual(engine.run.status, .succeeded)
        // plan's prompt got the resolved spec path substituted for {{spec}}.
        let planLaunch = launcher.launches.first { $0.nodeID == "plan" }!
        XCTAssertTrue(planLaunch.prompt.contains(root.appendingPathComponent("spec.md").path))
        // spec's prompt got the run input substituted for {{feature}}.
        let specLaunch = launcher.launches.first { $0.nodeID == "spec" }!
        XCTAssertTrue(specLaunch.prompt.contains("voice control"))
    }

    func testManualGatePausesUntilApproved() {
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = ["spec": ["spec.md"], "plan": ["plan.md"]]
        let engine = WorkflowEngine(
            document: doc(specGate: .manual), runID: UUID(), projectRoot: root,
            inputs: ["feature": "x"])

        // Start spec, stop its session -> should await the gate, not launch plan.
        var effects = engine.start()
        let specLaunch = effects.compactMap { if case .launch(let l) = $0 { l } else { nil } }.first!
        launcher.record(specLaunch)
        effects = engine.handle(.sessionCompleted(sessionID: specLaunch.sessionID))
        XCTAssertEqual(effects, [.awaitGate(nodeID: "spec")])
        XCTAssertEqual(engine.run.status, .paused)
        XCTAssertFalse(launcher.launches.contains { $0.nodeID == "plan" })

        // Approve -> plan launches; drain to completion.
        let terminal = drain(engine, launcher, initial: engine.handle(.gateApproved(nodeID: "spec")))
        XCTAssertEqual(terminal, [.finished(success: true)])
        XCTAssertTrue(launcher.launches.contains { $0.nodeID == "plan" })
    }

    func testCompletionBindsAvailableOutputsAndDoesNotFailOnMissing() {
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = [:]   // spec produces no file this run
        let engine = WorkflowEngine(document: doc(specGate: .auto), runID: UUID(),
                                    projectRoot: root, inputs: ["feature": "x"])
        let start = engine.start()
        let specLaunch = start.compactMap { if case .launch(let l) = $0 { l } else { nil } }.first!
        launcher.record(specLaunch)
        // Host confirmed the sentinel -> the step ends and succeeds even with no output file.
        let after = engine.handle(.sessionCompleted(sessionID: specLaunch.sessionID))
        XCTAssertEqual(engine.run.nodeRun(id: "spec")?.status, .succeeded)
        XCTAssertTrue(after.contains { if case .launch(let l) = $0 { l.nodeID == "plan" } else { false } })
    }

    func testLaunchCarriesSystemPromptMandateAndTaskId() {
        let engine = WorkflowEngine(document: doc(specGate: .auto), runID: UUID(),
                                    projectRoot: root, inputs: ["feature": "x"],
                                    completionTokenFactory: { "TOKEN-123" })
        let specLaunch = engine.start().compactMap { if case .launch(let l) = $0 { l } else { nil } }.first!
        XCTAssertEqual(specLaunch.completionToken, "TOKEN-123")
        // Task id (= completion token) is surfaced to the model in the system prompt,
        // with a forceful, unmissable mandate to call helm_complete.
        XCTAssertTrue(specLaunch.systemPrompt.contains("TOKEN-123"))
        XCTAssertTrue(specLaunch.systemPrompt.contains("helm_complete"))
        XCTAssertTrue(specLaunch.systemPrompt.contains("task_id=\"TOKEN-123\""))
        XCTAssertTrue(specLaunch.systemPrompt.uppercased().contains("MUST"))
        // The old soft suffix is gone; the user prompt keeps only a short reminder.
        XCTAssertFalse(specLaunch.prompt.contains("call the `helm_complete` tool to signal completion"))
        XCTAssertTrue(specLaunch.prompt.contains("Remember"))
        XCTAssertTrue(specLaunch.prompt.contains("helm_complete"))
        XCTAssertEqual(engine.run.nodeRun(id: "spec")?.completionToken, "TOKEN-123")
    }

    func testParallelFanOutRunsBothBranchesAndJoins() {
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = ["root": ["root.md"], "a": ["a.md"], "b": ["b.md"], "join": ["join.md"]]
        let engine = WorkflowEngine(document: diamondDoc(), runID: UUID(),
                                    projectRoot: root, inputs: [:])
        let first = engine.start()
        XCTAssertEqual(first.count, 1)   // only root is runnable
        let rootLaunch = first.compactMap { if case .launch(let l) = $0 { l } else { nil } }.first!
        launcher.record(rootLaunch)
        let afterRoot = engine.handle(.sessionCompleted(sessionID: rootLaunch.sessionID))
        let launched = afterRoot.compactMap { if case .launch(let l) = $0 { l } else { nil } }
        XCTAssertEqual(Set(launched.map(\.nodeID)), ["a", "b"])   // both branches fan out
        let terminal = drain(engine, launcher, initial: afterRoot)
        XCTAssertEqual(terminal, [.finished(success: true)])
        XCTAssertTrue(launcher.launches.contains { $0.nodeID == "join" })
    }

    func testGateRejectedFailsRun() {
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = ["spec": ["spec.md"], "plan": ["plan.md"]]
        let engine = WorkflowEngine(document: doc(specGate: .manual), runID: UUID(),
                                    projectRoot: root, inputs: ["feature": "x"])
        let effects = engine.start()
        let specLaunch = effects.compactMap { if case .launch(let l) = $0 { l } else { nil } }.first!
        launcher.record(specLaunch)
        _ = engine.handle(.sessionCompleted(sessionID: specLaunch.sessionID))   // -> awaitGate
        let out = engine.handle(.gateRejected(nodeID: "spec"))
        XCTAssertEqual(out, [.nodeFailed(nodeID: "spec", reason: "gate rejected")])
        XCTAssertEqual(engine.run.status, .failed)
        XCTAssertFalse(launcher.launches.contains { $0.nodeID == "plan" })
    }

    func testDuplicateSessionStoppedIsIgnoredAfterGateApproval() {
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = ["spec": ["spec.md"], "plan": ["plan.md"]]
        let engine = WorkflowEngine(document: doc(specGate: .manual), runID: UUID(),
                                    projectRoot: root, inputs: ["feature": "x"])
        let effects = engine.start()
        let specLaunch = effects.compactMap { if case .launch(let l) = $0 { l } else { nil } }.first!
        launcher.record(specLaunch)
        _ = engine.handle(.sessionCompleted(sessionID: specLaunch.sessionID))   // -> awaitGate
        _ = engine.handle(.gateApproved(nodeID: "spec"))                      // spec succeeded, plan launched
        // A second stop for spec's already-finished session must be a no-op.
        let dup = engine.handle(.sessionCompleted(sessionID: specLaunch.sessionID))
        XCTAssertTrue(dup.isEmpty)
        XCTAssertEqual(engine.run.nodeRun(id: "spec")?.status, .succeeded)
    }

    func testSubRunLaunchTypesExistAndVarsResolve() {
        let launch = SubRunLaunch(parentNodeID: "build", childRunID: UUID(), workflowRef: "sub",
                                  inputs: ["feature": "x"], depth: 1, chain: ["outer", "sub"],
                                  workingDirectory: root.path)
        XCTAssertEqual(launch.inputs["feature"], "x")
        let effect = EngineEffect.startSubRun(launch)
        let event = EngineEvent.subRunFinished(childRunID: launch.childRunID, success: true)
        if case .startSubRun(let s) = effect { XCTAssertEqual(s.workflowRef, "sub") } else { XCTFail() }
        if case .subRunFinished(_, let ok) = event { XCTAssertTrue(ok) } else { XCTFail() }
        var nr = NodeRun(nodeID: "build")
        nr.childRunID = launch.childRunID
        XCTAssertEqual(nr.childRunID, launch.childRunID)
    }

    private func wfDoc(maxDepth: Int? = nil) -> WorkflowDocument {
        WorkflowDocument(name: "outer", nodes: [
            NodeDef(id: "build", type: .workflow, recipe: Recipe(),
                    params: ParamSet(maxDepth: maxDepth), workflowRef: "sub",
                    with: ["feature": "{{topic}}"]),
        ])
    }

    func testWorkflowNodeEmitsStartSubRun() {
        let fixed = UUID()
        let engine = WorkflowEngine(document: wfDoc(), runID: UUID(), projectRoot: root,
                                    inputs: ["topic": "voice"], childRunIDFactory: { fixed })
        let effects = engine.start()
        guard case .startSubRun(let s)? = effects.first else { return XCTFail("expected .startSubRun") }
        XCTAssertEqual(s.workflowRef, "sub")
        XCTAssertEqual(s.inputs["feature"], "voice")
        XCTAssertEqual(s.depth, 1)
        XCTAssertEqual(s.chain, ["outer", "sub"])
        XCTAssertEqual(engine.run.nodeRun(id: "build")?.status, .running)
        XCTAssertEqual(engine.run.nodeRun(id: "build")?.childRunID, fixed)
    }

    func testSubRunFinishedSuccessSucceedsNode() {
        let fixed = UUID()
        let engine = WorkflowEngine(document: wfDoc(), runID: UUID(), projectRoot: root,
                                    inputs: ["topic": "x"], childRunIDFactory: { fixed })
        _ = engine.start()
        let after = engine.handle(.subRunFinished(childRunID: fixed, success: true))
        XCTAssertEqual(engine.run.nodeRun(id: "build")?.status, .succeeded)
        XCTAssertTrue(after.contains { if case .finished(let ok) = $0 { ok } else { false } })
    }

    func testSubRunFinishedFailureFailsNode() {
        let fixed = UUID()
        let engine = WorkflowEngine(document: wfDoc(), runID: UUID(), projectRoot: root,
                                    inputs: ["topic": "x"], childRunIDFactory: { fixed })
        _ = engine.start()
        let after = engine.handle(.subRunFinished(childRunID: fixed, success: false))
        XCTAssertEqual(engine.run.nodeRun(id: "build")?.status, .failed)
        XCTAssertEqual(engine.run.status, .failed)
        XCTAssertTrue(after.contains { if case .nodeFailed = $0 { true } else { false } })
    }

    func testMaxDepthExceededFailsNodeWithoutSubRun() {
        // depth starts at 1; node maxDepth 1 → 1+1 > 1 → fail, no sub-run.
        let engine = WorkflowEngine(document: wfDoc(maxDepth: 1), runID: UUID(), projectRoot: root,
                                    inputs: ["topic": "x"], depth: 1, chain: ["root"])
        let effects = engine.start()
        XCTAssertFalse(effects.contains { if case .startSubRun = $0 { true } else { false } })
        XCTAssertEqual(engine.run.nodeRun(id: "build")?.status, .failed)
        XCTAssertEqual(engine.run.status, .failed)
    }

    func testCycleFailsNode() {
        // chain already contains "sub" → launching "sub" would recurse.
        let engine = WorkflowEngine(document: wfDoc(), runID: UUID(), projectRoot: root,
                                    inputs: ["topic": "x"], depth: 1, chain: ["outer", "sub"])
        let effects = engine.start()
        XCTAssertFalse(effects.contains { if case .startSubRun = $0 { true } else { false } })
        XCTAssertEqual(engine.run.nodeRun(id: "build")?.status, .failed)
        XCTAssertEqual(engine.run.status, .failed)
    }

    func testGuardFailureHaltsBatchAndDoesNotLaunchLaterSiblings() {
        // Two independent roots; the workflow node's cycle guard fires (workflowRef == this
        // doc's own name), so halting must stop the independent sibling from launching in
        // the same scheduling batch.
        let doc = WorkflowDocument(name: "sub", nodes: [
            NodeDef(id: "build", type: .workflow, recipe: Recipe(), workflowRef: "sub", with: [:]),
            NodeDef(id: "other", recipe: Recipe(promptTemplate: "x")),
        ])
        let engine = WorkflowEngine(document: doc, runID: UUID(), projectRoot: root, inputs: [:])
        let effects = engine.start()
        XCTAssertEqual(engine.run.status, .failed)
        XCTAssertFalse(effects.contains { if case .launch = $0 { true } else { false } })
        XCTAssertEqual(engine.run.nodeRun(id: "build")?.status, .failed)
        XCTAssertEqual(engine.run.nodeRun(id: "other")?.status, .pending)
    }

    func testAllSuccessRunStillFinalizesSucceeded() {
        // The terminal-logic refactor must be behavior-preserving for the no-skip case.
        let doc = WorkflowDocument(name: "lin", nodes: [
            NodeDef(id: "a", recipe: Recipe(promptTemplate: "a")),
            NodeDef(id: "b", needs: ["a"], recipe: Recipe(promptTemplate: "b")),
        ])
        let engine = WorkflowEngine(document: doc, runID: UUID(), projectRoot: root, inputs: [:])
        let a = engine.start().compactMap { if case .launch(let l) = $0 { l } else { nil } }.first!
        let afterA = engine.handle(.sessionCompleted(sessionID: a.sessionID))
        let b = afterA.compactMap { if case .launch(let l) = $0 { l } else { nil } }.first!
        let last = engine.handle(.sessionCompleted(sessionID: b.sessionID))
        XCTAssertEqual(engine.run.status, .succeeded)
        XCTAssertTrue(last.contains { if case .finished(let ok) = $0 { ok } else { false } })
    }

    private func wfFailDoc(_ policy: OnFailure) -> WorkflowDocument {
        WorkflowDocument(name: "outer", nodes: [
            NodeDef(id: "build", type: .workflow, recipe: Recipe(),
                    params: ParamSet(onFailure: policy), workflowRef: "sub", with: [:]),
        ])
    }

    func testRetryRelaunchesThenHalts() {
        let engine = WorkflowEngine(document: wfFailDoc(.retry(2)), runID: UUID(),
                                    projectRoot: root, inputs: [:])
        let s1 = engine.start().compactMap { if case .startSubRun(let s) = $0 { s } else { nil } }.first!
        XCTAssertEqual(engine.run.nodeRun(id: "build")?.attempts, 1)
        // 1st failure → attempts 1 < 2 → relaunch (fresh sub-run)
        let e2 = engine.handle(.subRunFinished(childRunID: s1.childRunID, success: false))
        let s2 = e2.compactMap { if case .startSubRun(let s) = $0 { s } else { nil } }.first
        XCTAssertNotNil(s2, "expected a relaunch")
        XCTAssertEqual(engine.run.nodeRun(id: "build")?.attempts, 2)
        XCTAssertEqual(engine.run.nodeRun(id: "build")?.status, .running)
        // The node's childRunID is repointed to the NEW attempt (supersedes the old one).
        XCTAssertEqual(engine.run.nodeRun(id: "build")?.childRunID, s2!.childRunID)
        // 2nd failure → attempts 2, 2 < 2 false → halt
        let e3 = engine.handle(.subRunFinished(childRunID: s2!.childRunID, success: false))
        XCTAssertEqual(engine.run.nodeRun(id: "build")?.status, .failed)
        XCTAssertEqual(engine.run.status, .failed)
        XCTAssertTrue(e3.contains { if case .nodeFailed = $0 { true } else { false } })
    }

    func testRetryThenSucceed() {
        let engine = WorkflowEngine(document: wfFailDoc(.retry(2)), runID: UUID(),
                                    projectRoot: root, inputs: [:])
        let s1 = engine.start().compactMap { if case .startSubRun(let s) = $0 { s } else { nil } }.first!
        let e2 = engine.handle(.subRunFinished(childRunID: s1.childRunID, success: false))
        let s2 = e2.compactMap { if case .startSubRun(let s) = $0 { s } else { nil } }.first!
        _ = engine.handle(.subRunFinished(childRunID: s2.childRunID, success: true))
        XCTAssertEqual(engine.run.nodeRun(id: "build")?.status, .succeeded)
    }

    func testSkipCascadesAndCompletesWithSkips() {
        let doc = WorkflowDocument(name: "outer", nodes: [
            NodeDef(id: "build", type: .workflow, recipe: Recipe(),
                    params: ParamSet(onFailure: .skip), workflowRef: "sub", with: [:]),
            NodeDef(id: "after", needs: ["build"], recipe: Recipe(promptTemplate: "x")),
            NodeDef(id: "indep", recipe: Recipe(promptTemplate: "y")),
        ])
        let engine = WorkflowEngine(document: doc, runID: UUID(), projectRoot: root, inputs: [:])
        let e1 = engine.start()
        let sub = e1.compactMap { if case .startSubRun(let s) = $0 { s } else { nil } }.first!
        let indep = e1.compactMap { if case .launch(let l) = $0 { l } else { nil } }.first!
        // build's sub-run fails with skip policy → build .skipped; "after" cascades; run still running (indep in flight)
        _ = engine.handle(.subRunFinished(childRunID: sub.childRunID, success: false))
        XCTAssertEqual(engine.run.nodeRun(id: "build")?.status, .skipped)
        XCTAssertEqual(engine.run.nodeRun(id: "after")?.status, .skipped)
        XCTAssertEqual(engine.run.status, .running)
        // indep completes → run finalizes .completedWithSkips
        let e3 = engine.handle(.sessionCompleted(sessionID: indep.sessionID))
        XCTAssertEqual(engine.run.nodeRun(id: "indep")?.status, .succeeded)
        XCTAssertEqual(engine.run.status, .completedWithSkips)
        XCTAssertTrue(e3.contains { if case .finished(let ok) = $0 { ok } else { false } })
    }

    func testSkipCascadeIsTransitive() {
        // A skipped → B needs A → C needs B: both B and C cascade to .skipped (fixpoint, 2 hops).
        let doc = WorkflowDocument(name: "outer", nodes: [
            NodeDef(id: "a", type: .workflow, recipe: Recipe(),
                    params: ParamSet(onFailure: .skip), workflowRef: "sub", with: [:]),
            NodeDef(id: "b", needs: ["a"], recipe: Recipe(promptTemplate: "b")),
            NodeDef(id: "c", needs: ["b"], recipe: Recipe(promptTemplate: "c")),
        ])
        let engine = WorkflowEngine(document: doc, runID: UUID(), projectRoot: root, inputs: [:])
        let sub = engine.start().compactMap { if case .startSubRun(let s) = $0 { s } else { nil } }.first!
        _ = engine.handle(.subRunFinished(childRunID: sub.childRunID, success: false))
        XCTAssertEqual(engine.run.nodeRun(id: "a")?.status, .skipped)
        XCTAssertEqual(engine.run.nodeRun(id: "b")?.status, .skipped)
        XCTAssertEqual(engine.run.nodeRun(id: "c")?.status, .skipped)
        XCTAssertEqual(engine.run.status, .completedWithSkips)
    }

    func testGuardFailureWithRetryHaltsWithoutRecursing() {
        // A deterministic guard (maxDepth) failing under a retry policy must HALT, not recurse/crash.
        let doc = WorkflowDocument(name: "outer", nodes: [
            NodeDef(id: "build", type: .workflow, recipe: Recipe(),
                    params: ParamSet(onFailure: .retry(3), maxDepth: 1), workflowRef: "sub", with: [:]),
        ])
        let engine = WorkflowEngine(document: doc, runID: UUID(), projectRoot: root,
                                    inputs: [:], depth: 1, chain: ["root"])
        let effects = engine.start()   // depth 1 + 1 > maxDepth 1 → guard fails
        XCTAssertEqual(engine.run.nodeRun(id: "build")?.status, .failed)
        XCTAssertEqual(engine.run.status, .failed)
        XCTAssertFalse(effects.contains { if case .startSubRun = $0 { true } else { false } })
    }

    func testGuardFailureWithSkipSkips() {
        let doc = WorkflowDocument(name: "outer", nodes: [
            NodeDef(id: "build", type: .workflow, recipe: Recipe(),
                    params: ParamSet(onFailure: .skip, maxDepth: 1), workflowRef: "sub", with: [:]),
        ])
        let engine = WorkflowEngine(document: doc, runID: UUID(), projectRoot: root,
                                    inputs: [:], depth: 1, chain: ["root"])
        let effects = engine.start()
        XCTAssertEqual(engine.run.nodeRun(id: "build")?.status, .skipped)
        XCTAssertEqual(engine.run.status, .completedWithSkips)   // sole node skipped
        XCTAssertTrue(effects.contains { if case .finished(let ok) = $0 { ok } else { false } })
    }

    func testReviseTeamRelaunchesWithFeedback() {
        let (engine, _, _) = orchEngine()
        _ = engine.start(); _ = engine.handle(.sessionCompleted(sessionID: "s1"))
        _ = engine.handle(.teamProposed(nodeID: "orch", childRunID: UUID()))   // → .awaitingGate
        let effects = engine.handle(.reviseTeam(nodeID: "orch", feedback: "add a test step"))
        guard case .launch(let nl)? = effects.first else { return XCTFail("expected relaunch .launch") }
        XCTAssertEqual(nl.nodeID, "orch")
        XCTAssertTrue(nl.prompt.contains("add a test step"), "feedback must be in the prompt")
        XCTAssertTrue(nl.prompt.contains("team-orch.yaml"), "team path must be in the prompt")
        XCTAssertEqual(engine.run.nodeRun(id: "orch")?.status, .running)
        XCTAssertEqual(engine.run.status, .running)
        XCTAssertEqual(engine.run.nodeRun(id: "orch")?.rejectionFeedback, "add a test step")
    }

    func testReviseThenSessionCompletionReproposes() {
        let (engine, _, _) = orchEngine()
        _ = engine.start(); _ = engine.handle(.sessionCompleted(sessionID: "s1"))
        _ = engine.handle(.teamProposed(nodeID: "orch", childRunID: UUID()))
        guard case .launch(let nl)? = engine.handle(.reviseTeam(nodeID: "orch", feedback: "fix it")).first
        else { return XCTFail("expected relaunch") }
        let effects = engine.handle(.sessionCompleted(sessionID: nl.sessionID))
        XCTAssertTrue(effects.contains { if case .proposeTeam = $0 { return true }; return false })
    }

    func testRejectTeamRoutesThroughOnFailureDefaultFails() {
        let (engine, _, _) = orchEngine()
        _ = engine.start(); _ = engine.handle(.sessionCompleted(sessionID: "s1"))
        _ = engine.handle(.teamProposed(nodeID: "orch", childRunID: UUID()))
        _ = engine.handle(.rejectTeam(nodeID: "orch"))
        XCTAssertEqual(engine.run.nodeRun(id: "orch")?.status, .failed)
        XCTAssertEqual(engine.run.status, .failed)
    }

    func testRejectTeamSkipUnderSkipPolicy() {
        let doc = WorkflowDocument(name: "root", defaults: ParamSet(onFailure: .skip), nodes: [
            NodeDef(id: "orch", type: .orchestrator, recipe: Recipe(promptTemplate: "plan")),
        ])
        let engine = WorkflowEngine(document: doc, runID: UUID(), projectRoot: URL(fileURLWithPath: "/tmp/helm-orch"),
                                    inputs: [:], sessionIDFactory: { "s1" })
        _ = engine.start(); _ = engine.handle(.sessionCompleted(sessionID: "s1"))
        _ = engine.handle(.teamProposed(nodeID: "orch", childRunID: UUID()))
        let effects = engine.handle(.rejectTeam(nodeID: "orch"))
        XCTAssertEqual(engine.run.nodeRun(id: "orch")?.status, .skipped)
        XCTAssertEqual(engine.run.status, .completedWithSkips)   // the run FINALIZES, not stuck .paused
        XCTAssertTrue(effects.contains(.finished(success: true)))
    }

    func testReviseAndRejectAreNoOpsWhenNotAwaitingGate() {
        let (engine, _, _) = orchEngine()
        _ = engine.start()   // orch is .running (its session), NOT .awaitingGate
        XCTAssertTrue(engine.handle(.reviseTeam(nodeID: "orch", feedback: "x")).isEmpty)
        XCTAssertTrue(engine.handle(.rejectTeam(nodeID: "orch")).isEmpty)
        XCTAssertEqual(engine.run.nodeRun(id: "orch")?.status, .running)
    }

    func testFirstProposalPromptHasNoFeedbackBlock() {
        let (engine, _, _) = orchEngine()
        guard case .launch(let nl)? = engine.start().first else { return XCTFail("expected .launch") }
        XCTAssertFalse(nl.prompt.contains("was rejected"), "first proposal has no feedback block")
        XCTAssertTrue(nl.prompt.contains("team-orch.yaml"))
    }

    func testSecondReviseOverwritesFeedback() {
        let (engine, _, _) = orchEngine()
        _ = engine.start(); _ = engine.handle(.sessionCompleted(sessionID: "s1"))
        _ = engine.handle(.teamProposed(nodeID: "orch", childRunID: UUID()))
        _ = engine.handle(.reviseTeam(nodeID: "orch", feedback: "first feedback"))
        _ = engine.handle(.sessionCompleted(sessionID: "s1"))            // re-propose
        _ = engine.handle(.teamProposed(nodeID: "orch", childRunID: UUID()))
        guard case .launch(let nl)? = engine.handle(.reviseTeam(nodeID: "orch", feedback: "second feedback")).first
        else { return XCTFail("expected relaunch") }
        XCTAssertTrue(nl.prompt.contains("second feedback"))
        XCTAssertFalse(nl.prompt.contains("first feedback"), "latest feedback wins")
    }

    func testFeedbackClearedAfterApproveSoRetryHasNoStaleFeedback() {
        // Revise (sets feedback) → re-propose → Approve → team fails at runtime → onFailure retry
        // re-launches the orchestrator: its prompt must NOT claim the (approved) team "was rejected".
        let doc = WorkflowDocument(name: "root", defaults: ParamSet(onFailure: .retry(5)), nodes: [
            NodeDef(id: "orch", type: .orchestrator, recipe: Recipe(promptTemplate: "plan")),
        ])
        let engine = WorkflowEngine(document: doc, runID: UUID(), projectRoot: URL(fileURLWithPath: "/tmp/helm-orch"),
                                    inputs: [:], sessionIDFactory: { "s1" })
        _ = engine.start(); _ = engine.handle(.sessionCompleted(sessionID: "s1"))
        _ = engine.handle(.teamProposed(nodeID: "orch", childRunID: UUID()))
        _ = engine.handle(.reviseTeam(nodeID: "orch", feedback: "add tests"))
        _ = engine.handle(.sessionCompleted(sessionID: "s1"))            // re-propose
        let childID = UUID()
        _ = engine.handle(.teamProposed(nodeID: "orch", childRunID: childID))
        _ = engine.handle(.gateApproved(nodeID: "orch"))                 // approve → feedback cleared
        let effects = engine.handle(.subRunFinished(childRunID: childID, success: false))   // team fails → retry
        guard let launch = effects.first(where: { if case .launch = $0 { return true }; return false }),
              case .launch(let nl) = launch else { return XCTFail("expected a retry .launch") }
        XCTAssertFalse(nl.prompt.contains("was rejected"), "no stale feedback after an approved team failed")
        XCTAssertNil(engine.run.nodeRun(id: "orch")?.rejectionFeedback)
    }
}
