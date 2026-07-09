import XCTest
@testable import HelmCore

@MainActor
final class WorkflowManagerTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("helm-wfmgr-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func doc(specGate: GateKind = .auto) -> WorkflowDocument {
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

    func testStartRunLaunchesFirstNodeAndPersists() throws {
        let launcher = FakeSessionLauncher(projectRoot: root)
        let manager = WorkflowManager(launcher: launcher)
        let runID = manager.startRun(document: doc(), projectRoot: root, inputs: ["feature": "voice"])

        // First node launched, its prompt substituted; run recorded + running.
        XCTAssertEqual(launcher.launches.map(\.nodeID), ["spec"])
        XCTAssertTrue(launcher.launches[0].prompt.contains("voice"))
        XCTAssertEqual(manager.run(id: runID)?.status, .running)
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "spec")?.status, .running)

        // run.json exists on disk under the run dir and round-trips.
        let store = RunStore(runDir: URL(fileURLWithPath: manager.run(id: runID)!.runDir))
        XCTAssertEqual(try store.load().id, runID)
    }

    /// Complete every launched-but-not-yet-completed session by its token — mirroring
    /// how the real `helm_complete` tool calls arrive.
    private func drainCompletions(_ manager: WorkflowManager, _ launcher: FakeSessionLauncher) {
        var done = Set<String>()
        while true {
            guard let next = launcher.launches.first(where: { !done.contains($0.sessionID) })
            else { break }
            done.insert(next.sessionID)
            manager.completeByToken(next.completionToken)
        }
    }

    func testFullRunSucceedsPersistsAndSubstitutesArtifactPath() throws {
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = ["spec": ["spec.md"], "plan": ["plan.md"]]
        let manager = WorkflowManager(launcher: launcher)
        let runID = manager.startRun(document: doc(), projectRoot: root, inputs: ["feature": "voice"])

        drainCompletions(manager, launcher)

        XCTAssertEqual(manager.run(id: runID)?.status, .succeeded)
        XCTAssertEqual(Set(launcher.launches.map(\.nodeID)), ["spec", "plan"])
        // plan's prompt got spec's resolved absolute artifact path.
        let planLaunch = launcher.launches.first { $0.nodeID == "plan" }!
        XCTAssertTrue(planLaunch.prompt.contains(root.appendingPathComponent("spec.md").path))
        // Persisted state is terminal + records the artifact.
        let loaded = try RunStore(runDir: URL(fileURLWithPath: manager.run(id: runID)!.runDir)).load()
        XCTAssertEqual(loaded.status, .succeeded)
        XCTAssertEqual(loaded.nodeRun(id: "spec")?.artifacts["spec"],
                       root.appendingPathComponent("spec.md").path)
    }

    func testManualGatePausesUntilApproved() throws {
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = ["spec": ["spec.md"], "plan": ["plan.md"]]
        let manager = WorkflowManager(launcher: launcher)
        let runID = manager.startRun(document: doc(specGate: .manual),
                                     projectRoot: root, inputs: ["feature": "x"])

        // Spec runs, stops → awaiting gate; plan must NOT launch; run paused.
        manager.completeByToken(launcher.launches[0].completionToken)
        XCTAssertEqual(manager.run(id: runID)?.status, .paused)
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "spec")?.status, .awaitingGate)
        XCTAssertFalse(launcher.launches.contains { $0.nodeID == "plan" })
        XCTAssertEqual(try RunStore(runDir: URL(fileURLWithPath: manager.run(id: runID)!.runDir))
            .load().status, .paused)

        // Approve → plan launches; drain → succeeded.
        manager.approveGate(runID: runID, nodeID: "spec")
        drainCompletions(manager, launcher)
        XCTAssertEqual(manager.run(id: runID)?.status, .succeeded)
        XCTAssertTrue(launcher.launches.contains { $0.nodeID == "plan" })
    }

    func testCompletionAdvancesRunAndLaunchesNext() throws {
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = ["spec": ["spec.md"], "plan": ["plan.md"]]
        let manager = WorkflowManager(launcher: launcher)
        let runID = manager.startRun(document: doc(), projectRoot: root, inputs: ["feature": "x"])
        let specToken = launcher.launches[0].completionToken

        // Completion for spec advances the run and launches plan.
        manager.completeByToken(specToken)
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "spec")?.status, .succeeded)
        XCTAssertTrue(launcher.launches.contains { $0.nodeID == "plan" })
    }

    func testCompleteByTokenAdvancesRun_andIgnoresUnknownToken() throws {
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = ["spec": ["spec.md"], "plan": ["plan.md"]]
        let manager = WorkflowManager(launcher: launcher)
        let runID = manager.startRun(document: doc(), projectRoot: root, inputs: ["feature": "x"])
        let specToken = launcher.launches[0].completionToken

        // Unknown/stale token → harmless no-op.
        manager.completeByToken("no-such-token")
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "spec")?.status, .running)
        XCTAssertFalse(launcher.launches.contains { $0.nodeID == "plan" })

        // The node's real token → spec completes, plan launches.
        manager.completeByToken(specToken)
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "spec")?.status, .succeeded)
        XCTAssertTrue(launcher.launches.contains { $0.nodeID == "plan" })

        // Duplicate call for an already-completed node is ignored.
        manager.completeByToken(specToken)
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "spec")?.status, .succeeded)
    }

    /// After an app relaunch the manager starts empty (engines + sessionInfo were
    /// in-memory only). Rehydrating a persisted, still-running run must restore its
    /// session→node mapping so the completion tool call that arrives *after* the relaunch
    /// advances it — without this, an in-flight run started before a rebuild could never
    /// complete.
    func testRehydratedRunCompletesOnTokenCallAfterRelaunch() throws {
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = ["spec": ["spec.md"], "plan": ["plan.md"]]
        let manager = WorkflowManager(launcher: launcher)   // fresh, as after relaunch

        let runID = UUID()
        let runDir = root.appendingPathComponent(".helm/runs/\(runID.uuidString)").path
        let specSession = "sess-spec-relaunch"
        let persisted = WorkflowRun(
            id: runID, workflowName: "new-feature", workflowVersion: 1, runDir: runDir,
            inputs: ["feature": "x"], status: .running,
            nodeRuns: [
                NodeRun(nodeID: "spec", status: .running, sessionIDs: [specSession],
                        attempts: 1, startedAt: Date(), completionToken: "TOKEN-1"),
                NodeRun(nodeID: "plan", status: .pending),
            ])

        manager.rehydrate(run: persisted, document: doc())

        // Restored + visible, but NOT relaunched (the session is already live).
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "spec")?.status, .running)
        XCTAssertFalse(launcher.launches.contains { $0.nodeID == "spec" })
        XCTAssertEqual(manager.run(id: runID)?.id, runID)

        // The post-relaunch completion tool call now advances the run.
        manager.completeByToken("TOKEN-1")
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "spec")?.status, .succeeded)
        XCTAssertTrue(launcher.launches.contains { $0.nodeID == "plan" })

        // Idempotent: re-rehydrating an already-loaded run neither duplicates nor resurrects.
        manager.rehydrate(run: persisted, document: doc())
        XCTAssertEqual(manager.runs(inProject: root.path).filter { $0.id == runID }.count, 1)
    }

    /// A terminal run on disk must not be revived by rehydration.
    func testRehydrateIgnoresTerminalRuns() {
        let manager = WorkflowManager(launcher: FakeSessionLauncher(projectRoot: root))
        let runID = UUID()
        let persisted = WorkflowRun(
            id: runID, workflowName: "new-feature", workflowVersion: 1,
            runDir: root.appendingPathComponent(".helm/runs/\(runID.uuidString)").path,
            inputs: [:], status: .cancelled,
            nodeRuns: [NodeRun(nodeID: "spec", status: .running, sessionIDs: ["s1"])])
        manager.rehydrate(run: persisted, document: doc())
        XCTAssertNil(manager.run(id: runID))
    }

    func testDocumentIsRetainedPerRun() {
        let launcher = FakeSessionLauncher(projectRoot: root)
        let manager = WorkflowManager(launcher: launcher)
        let runID = manager.startRun(document: doc(), projectRoot: root, inputs: ["feature": "x"])
        XCTAssertEqual(manager.document(for: runID)?.nodes.map(\.id), ["spec", "plan"])
        XCTAssertNil(manager.document(for: UUID()))
    }

    func testStartRunPersistsDocumentSidecar() {
        let manager = WorkflowManager(launcher: FakeSessionLauncher(projectRoot: root))
        let doc = WorkflowDocument(name: "w", nodes: [NodeDef(id: "a", recipe: Recipe(promptTemplate: "a"))])
        let runID = manager.startRun(document: doc, projectRoot: root, inputs: [:])
        let runDir = URL(fileURLWithPath: manager.run(id: runID)!.runDir)
        XCTAssertEqual(RunStore(runDir: runDir).loadDocument()?.name, "w")
    }

    func testApprovedOrchestratorTeamRehydratesAndCompletes() throws {
        // Simulate a relaunch of an APPROVED orchestrator team: a parent orchestrator run (.running,
        // orch node .running with a childRunID) and its child team run (.running), rehydrated with
        // their documents (as AppState would, from the sidecars). Completing the team's worker must
        // advance the orchestrator node + parent run to .succeeded — proving the approved team resumes
        // (before this slice, the child couldn't be name-resolved and the parent stranded .running).
        let parentID = UUID(); let childID = UUID()
        let parentDir = root.appendingPathComponent(".helm/runs/\(parentID.uuidString)").path
        let childDir = root.appendingPathComponent(".helm/runs/\(childID.uuidString)").path
        let rootDoc = WorkflowDocument(name: "root", nodes: [
            NodeDef(id: "orch", type: .orchestrator, recipe: Recipe(promptTemplate: "plan")),
        ])
        let teamDoc = WorkflowDocument(name: "team", nodes: [
            NodeDef(id: "worker", recipe: Recipe(promptTemplate: "go")),
        ])
        let parentRun = WorkflowRun(
            id: parentID, workflowName: "root", workflowVersion: 1, runDir: parentDir,
            inputs: [:], status: .running,
            nodeRuns: [NodeRun(nodeID: "orch", status: .running, sessionIDs: ["so"], attempts: 1,
                               startedAt: Date(), completionToken: "TO", childRunID: childID)])
        let childRun = WorkflowRun(
            id: childID, workflowName: "team", workflowVersion: 1, runDir: childDir,
            inputs: [:], status: .running,
            nodeRuns: [NodeRun(nodeID: "worker", status: .running, sessionIDs: ["sw"], attempts: 1,
                               startedAt: Date(), completionToken: "TW")])
        let manager = WorkflowManager(launcher: FakeSessionLauncher(projectRoot: root))
        manager.rehydrate(run: parentRun, document: rootDoc)
        manager.rehydrate(run: childRun, document: teamDoc)
        manager.completeByToken("TW")   // the team's worker completes
        XCTAssertEqual(manager.run(id: childID)?.status, .succeeded)
        XCTAssertEqual(manager.run(id: parentID)?.nodeRun(id: "orch")?.status, .succeeded)
        XCTAssertEqual(manager.run(id: parentID)?.status, .succeeded)
    }

    func testCancelStopsAdvancementAndPersistsCancelled() throws {
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = ["spec": ["spec.md"], "plan": ["plan.md"]]
        let manager = WorkflowManager(launcher: launcher)
        let runID = manager.startRun(document: doc(), projectRoot: root, inputs: ["feature": "x"])

        manager.cancelRun(runID: runID)
        XCTAssertEqual(manager.run(id: runID)?.status, .cancelled)
        XCTAssertEqual(try RunStore(runDir: URL(fileURLWithPath: manager.run(id: runID)!.runDir))
            .load().status, .cancelled)

        // A late completion for the spec session must be a harmless no-op (no advance to plan).
        manager.completeByToken(launcher.launches[0].completionToken)
        XCTAssertEqual(manager.run(id: runID)?.status, .cancelled)
        XCTAssertFalse(launcher.launches.contains { $0.nodeID == "plan" })
    }

    private func parentDoc() -> WorkflowDocument {
        WorkflowDocument(
            name: "outer",
            params: [RunInput(name: "topic", prompt: "?", required: true)],
            nodes: [
                NodeDef(id: "build", type: .workflow, recipe: Recipe(), workflowRef: "sub",
                        with: ["topic": "{{topic}}"], outputs: ["impl": "cspec.md"]),
                NodeDef(id: "ship", needs: ["build"], recipe: Recipe(promptTemplate: "ship {{impl}}"),
                        inputs: ["impl": ArtifactBinding(from: "build.impl")], outputs: ["ship": "ship.md"]),
            ])
    }
    private func childDoc() -> WorkflowDocument {
        WorkflowDocument(
            name: "sub",
            params: [RunInput(name: "topic", prompt: "?", required: true)],
            nodes: [NodeDef(id: "cspec", recipe: Recipe(promptTemplate: "spec {{topic}}"),
                            outputs: ["cspec": "cspec.md"])])
    }

    func testNestedWorkflowRunAdvancesParent() throws {
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = ["cspec": ["cspec.md"], "ship": ["ship.md"]]
        let manager = WorkflowManager(launcher: launcher, workflowResolver: { $0 == "sub" ? self.childDoc() : nil })
        let runID = manager.startRun(document: parentDoc(), projectRoot: root, inputs: ["topic": "voice"])

        // build launches a child run (a cspec session), NOT a "build" session.
        XCTAssertFalse(launcher.launches.contains { $0.nodeID == "build" })
        XCTAssertTrue(launcher.launches.contains { $0.nodeID == "cspec" })

        drainCompletions(manager, launcher)   // completes cspec → build succeeds → ship → done
        XCTAssertEqual(manager.run(id: runID)?.status, .succeeded)
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "build")?.status, .succeeded)
        XCTAssertTrue(launcher.launches.contains { $0.nodeID == "ship" })

        // The child's file satisfied build's declared `impl` output, and ship's prompt
        // received the resolved artifact path (end-to-end data flow, not just control flow).
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "build")?.artifacts["impl"]?.hasSuffix("cspec.md"), true)
        XCTAssertTrue(launcher.launches.first { $0.nodeID == "ship" }?.prompt.contains("cspec.md") ?? false)

        // Child stays hidden from the list even after it completed — isSubRun's fallback
        // (parent nodeRun.childRunID) still matches once subRunParent was cleared on completion.
        let childID = manager.run(id: runID)!.nodeRun(id: "build")!.childRunID!
        XCTAssertTrue(manager.isSubRun(childID))
    }

    func testNestedWorkflowNotFoundFailsParentNode() {
        let launcher = FakeSessionLauncher(projectRoot: root)
        let manager = WorkflowManager(launcher: launcher, workflowResolver: { _ in nil })
        let runID = manager.startRun(document: parentDoc(), projectRoot: root, inputs: ["topic": "x"])
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "build")?.status, .failed)
        XCTAssertEqual(manager.run(id: runID)?.status, .failed)
    }

    func testNestedWorkflowMissingRequiredParamFailsParentNode() {
        // Parent passes no `topic`; child requires it.
        let noTopicParent = WorkflowDocument(name: "outer", nodes: [
            NodeDef(id: "build", type: .workflow, recipe: Recipe(), workflowRef: "sub", with: [:])])
        let launcher = FakeSessionLauncher(projectRoot: root)
        let manager = WorkflowManager(launcher: launcher, workflowResolver: { $0 == "sub" ? self.childDoc() : nil })
        let runID = manager.startRun(document: noTopicParent, projectRoot: root, inputs: [:])
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "build")?.status, .failed)
    }

    func testRunsInProjectFiltersByRoot() {
        // A sibling project whose path is a string prefix of root — the classic
        // hasPrefix trap (e.g. "proj" vs "proj-v2"). It must NOT leak into root's list.
        let sibling = root.deletingLastPathComponent()
            .appendingPathComponent(root.lastPathComponent + "-v2")
        try? FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sibling) }
        let manager = WorkflowManager(launcher: FakeSessionLauncher(projectRoot: root))
        let a = manager.startRun(document: doc(), projectRoot: root, inputs: [:])
        let sib = manager.startRun(document: doc(), projectRoot: sibling, inputs: [:])
        XCTAssertEqual(manager.runs(inProject: root.path).map(\.id), [a])       // sibling excluded
        XCTAssertEqual(manager.runs(inProject: sibling.path).map(\.id), [sib])
    }

    func testCancelParentCascadesToChildRun() {
        let launcher = FakeSessionLauncher(projectRoot: root)
        let manager = WorkflowManager(launcher: launcher, workflowResolver: { $0 == "sub" ? self.childDoc() : nil })
        let runID = manager.startRun(document: parentDoc(), projectRoot: root, inputs: ["topic": "x"])
        let childID = manager.run(id: runID)!.nodeRun(id: "build")!.childRunID!
        XCTAssertEqual(manager.run(id: childID)?.status, .running)

        manager.cancelRun(runID: runID)
        XCTAssertEqual(manager.run(id: runID)?.status, .cancelled)
        XCTAssertEqual(manager.run(id: childID)?.status, .cancelled)   // cascaded
    }

    func testSubRunsAreHiddenFromProjectList() {
        let launcher = FakeSessionLauncher(projectRoot: root)
        let manager = WorkflowManager(launcher: launcher, workflowResolver: { $0 == "sub" ? self.childDoc() : nil })
        let runID = manager.startRun(document: parentDoc(), projectRoot: root, inputs: ["topic": "x"])
        // The child run exists but the list shows only the root run.
        XCTAssertEqual(manager.runs(inProject: root.path).map(\.id), [runID])
        let childID = manager.run(id: runID)!.nodeRun(id: "build")!.childRunID!
        XCTAssertTrue(manager.isSubRun(childID))
        XCTAssertFalse(manager.isSubRun(runID))
    }

    func testRehydrateRelinksParentAndChild() throws {
        let manager = WorkflowManager(launcher: FakeSessionLauncher(projectRoot: root),
                                      workflowResolver: { $0 == "sub" ? self.childDoc() : nil })
        let parentID = UUID(); let childID = UUID()
        let cspecSession = "sess-cspec"
        let parentRun = WorkflowRun(
            id: parentID, workflowName: "outer", workflowVersion: 1,
            runDir: root.appendingPathComponent(".helm/runs/\(parentID.uuidString)").path,
            inputs: ["topic": "x"], status: .running,
            nodeRuns: [
                NodeRun(nodeID: "build", status: .running, attempts: 1, startedAt: Date(), childRunID: childID),
                NodeRun(nodeID: "ship", status: .pending),
            ])
        let childRun = WorkflowRun(
            id: childID, workflowName: "sub", workflowVersion: 1,
            runDir: root.appendingPathComponent(".helm/runs/\(childID.uuidString)").path,
            inputs: ["topic": "x"], status: .running,
            nodeRuns: [NodeRun(nodeID: "cspec", status: .running, sessionIDs: [cspecSession],
                               attempts: 1, startedAt: Date(), completionToken: "CT")])
        manager.rehydrate(run: parentRun, document: parentDoc())
        manager.rehydrate(run: childRun, document: childDoc())

        // Completing the child (post-relaunch) advances the parent's build node.
        manager.completeByToken("CT")
        XCTAssertEqual(manager.run(id: parentID)?.nodeRun(id: "build")?.status, .succeeded)
    }

    func testDirectCancelOfChildFailsParentNode() {
        let launcher = FakeSessionLauncher(projectRoot: root)
        let manager = WorkflowManager(launcher: launcher, workflowResolver: { $0 == "sub" ? self.childDoc() : nil })
        let runID = manager.startRun(document: parentDoc(), projectRoot: root, inputs: ["topic": "x"])
        let childID = manager.run(id: runID)!.nodeRun(id: "build")!.childRunID!
        // Cancel the CHILD run directly (not via the parent).
        manager.cancelRun(runID: childID)
        XCTAssertEqual(manager.run(id: childID)?.status, .cancelled)
        // The parent's build node must not be stranded .running — the direct cancel notifies it.
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "build")?.status, .failed)
        XCTAssertEqual(manager.run(id: runID)?.status, .failed)
    }

    func testNestedRunCompletedWithSkipsCompletesParent() {
        // mid runs a .workflow node "step" that references a non-existent workflow with skip policy,
        // so mid ends .completedWithSkips — which must still complete outer's "build" node.
        let mid = WorkflowDocument(name: "mid", nodes: [
            NodeDef(id: "step", type: .workflow, recipe: Recipe(),
                    params: ParamSet(onFailure: .skip), workflowRef: "ghost", with: [:])])
        let outer = WorkflowDocument(name: "outer", nodes: [
            NodeDef(id: "build", type: .workflow, recipe: Recipe(), workflowRef: "mid", with: [:]),
            NodeDef(id: "ship", needs: ["build"], recipe: Recipe(promptTemplate: "ship")),
        ])
        let launcher = FakeSessionLauncher(projectRoot: root)
        let manager = WorkflowManager(launcher: launcher,
                                      workflowResolver: { $0 == "mid" ? mid : nil })  // "ghost" → nil
        let runID = manager.startRun(document: outer, projectRoot: root, inputs: [:])
        let midID = manager.run(id: runID)!.nodeRun(id: "build")!.childRunID!
        XCTAssertEqual(manager.run(id: midID)?.status, .completedWithSkips)
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "build")?.status, .succeeded)
        XCTAssertTrue(launcher.launches.contains { $0.nodeID == "ship" })
    }

    func testCancelParentCascadesThroughGrandchild() {
        let launcher = FakeSessionLauncher(projectRoot: root)
        let mid = WorkflowDocument(name: "mid", params: [RunInput(name: "topic", prompt: "?", required: true)],
            nodes: [NodeDef(id: "step", type: .workflow, recipe: Recipe(),
                            workflowRef: "sub", with: ["topic": "{{topic}}"])])
        let outer = WorkflowDocument(name: "outer", params: [RunInput(name: "topic", prompt: "?", required: true)],
            nodes: [NodeDef(id: "build", type: .workflow, recipe: Recipe(),
                            workflowRef: "mid", with: ["topic": "{{topic}}"])])
        let manager = WorkflowManager(launcher: launcher, workflowResolver: {
            switch $0 { case "mid": return mid; case "sub": return self.childDoc(); default: return nil }
        })
        let runID = manager.startRun(document: outer, projectRoot: root, inputs: ["topic": "x"])
        let midID = manager.run(id: runID)!.nodeRun(id: "build")!.childRunID!
        let subID = manager.run(id: midID)!.nodeRun(id: "step")!.childRunID!
        XCTAssertEqual(manager.run(id: subID)?.status, .running)
        manager.cancelRun(runID: runID)
        XCTAssertEqual(manager.run(id: midID)?.status, .cancelled)   // child cascaded
        XCTAssertEqual(manager.run(id: subID)?.status, .cancelled)   // grandchild cascaded
    }

    func testBudgetHaltsWhenMaxAgentsExceeded() {
        let doc = WorkflowDocument(name: "w", defaults: ParamSet(budget: Budget(maxAgents: 2)), nodes: [
            NodeDef(id: "a", recipe: Recipe(promptTemplate: "a")),
            NodeDef(id: "b", recipe: Recipe(promptTemplate: "b")),
            NodeDef(id: "c", recipe: Recipe(promptTemplate: "c")),
        ])
        let launcher = FakeSessionLauncher(projectRoot: root)
        let manager = WorkflowManager(launcher: launcher)
        let runID = manager.startRun(document: doc, projectRoot: root, inputs: [:])
        XCTAssertEqual(launcher.launches.count, 2)
        XCTAssertEqual(manager.run(id: runID)?.status, .failed)
        XCTAssertEqual(manager.run(id: runID)?.error, "budget exceeded: maxAgents 2")
    }

    func testUnlimitedWhenNoCap() {
        let doc = WorkflowDocument(name: "w", nodes: [
            NodeDef(id: "a", recipe: Recipe(promptTemplate: "a")),
            NodeDef(id: "b", recipe: Recipe(promptTemplate: "b")),
            NodeDef(id: "c", recipe: Recipe(promptTemplate: "c")),
        ])
        let launcher = FakeSessionLauncher(projectRoot: root)
        let manager = WorkflowManager(launcher: launcher)
        let runID = manager.startRun(document: doc, projectRoot: root, inputs: [:])
        XCTAssertEqual(launcher.launches.count, 3)
        XCTAssertNil(manager.agentUsage(runID).cap)
    }

    func testWithinBudgetSucceedsAndReportsUsage() {
        let doc = WorkflowDocument(name: "w", defaults: ParamSet(budget: Budget(maxAgents: 5)), nodes: [
            NodeDef(id: "a", recipe: Recipe(promptTemplate: "a"), outputs: ["o": "a.md"]),
            NodeDef(id: "b", needs: ["a"], recipe: Recipe(promptTemplate: "b"), outputs: ["o": "b.md"]),
        ])
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = ["a": ["a.md"], "b": ["b.md"]]
        let manager = WorkflowManager(launcher: launcher)
        let runID = manager.startRun(document: doc, projectRoot: root, inputs: [:])
        drainCompletions(manager, launcher)
        XCTAssertEqual(manager.run(id: runID)?.status, .succeeded)
        XCTAssertEqual(manager.agentUsage(runID).used, 2)
        XCTAssertEqual(manager.agentUsage(runID).cap, 5)
    }

    func testNestedAgentsCountTowardRootCap() {
        let child = WorkflowDocument(name: "sub", nodes: [
            NodeDef(id: "c1", recipe: Recipe(promptTemplate: "c1")),
            NodeDef(id: "c2", recipe: Recipe(promptTemplate: "c2")),
            NodeDef(id: "c3", recipe: Recipe(promptTemplate: "c3")),
        ])
        let parent = WorkflowDocument(name: "outer", defaults: ParamSet(budget: Budget(maxAgents: 2)), nodes: [
            NodeDef(id: "build", type: .workflow, recipe: Recipe(), workflowRef: "sub", with: [:]),
        ])
        let launcher = FakeSessionLauncher(projectRoot: root)
        let manager = WorkflowManager(launcher: launcher, workflowResolver: { $0 == "sub" ? child : nil })
        let runID = manager.startRun(document: parent, projectRoot: root, inputs: [:])
        XCTAssertEqual(launcher.launches.count, 2)
        XCTAssertEqual(manager.run(id: runID)?.status, .failed)
        let childID = manager.run(id: runID)!.nodeRun(id: "build")!.childRunID!
        XCTAssertEqual(manager.run(id: childID)?.status, .failed)
    }

    func testRehydrateRederivesAgentBudgetAndEnforces() {
        let doc = WorkflowDocument(name: "w", defaults: ParamSet(budget: Budget(maxAgents: 2)), nodes: [
            NodeDef(id: "a", recipe: Recipe(promptTemplate: "a")),
            NodeDef(id: "b", needs: ["a"], recipe: Recipe(promptTemplate: "b")),
            NodeDef(id: "c", needs: ["b"], recipe: Recipe(promptTemplate: "c")),
        ])
        let launcher = FakeSessionLauncher(projectRoot: root)
        let manager = WorkflowManager(launcher: launcher)
        let runID = UUID()
        let persisted = WorkflowRun(
            id: runID, workflowName: "w", workflowVersion: 1,
            runDir: root.appendingPathComponent(".helm/runs/\(runID.uuidString)").path,
            inputs: [:], status: .running,
            nodeRuns: [
                NodeRun(nodeID: "a", status: .succeeded, sessionIDs: ["sa"]),
                NodeRun(nodeID: "b", status: .running, sessionIDs: ["sb"], completionToken: "TB"),
                NodeRun(nodeID: "c", status: .pending),
            ])
        manager.rehydrate(run: persisted, document: doc)
        XCTAssertEqual(manager.agentUsage(runID).used, 2)
        manager.completeByToken("TB")
        XCTAssertEqual(manager.run(id: runID)?.status, .failed)
        XCTAssertEqual(manager.run(id: runID)?.error, "budget exceeded: maxAgents 2")
        XCTAssertFalse(launcher.launches.contains { $0.nodeID == "c" })
    }

    func testBudgetHaltStopsSiblingLaunchAfterNestedBreach() {
        let grand = WorkflowDocument(name: "grand", nodes: [
            NodeDef(id: "g1", recipe: Recipe(promptTemplate: "g1")),
            NodeDef(id: "g2", recipe: Recipe(promptTemplate: "g2")),
        ])
        let mid = WorkflowDocument(name: "mid", nodes: [
            NodeDef(id: "build", type: .workflow, recipe: Recipe(), workflowRef: "grand", with: [:]),
            NodeDef(id: "other", recipe: Recipe(promptTemplate: "other")),
        ])
        let outer = WorkflowDocument(name: "outer", defaults: ParamSet(budget: Budget(maxAgents: 1)), nodes: [
            NodeDef(id: "top", type: .workflow, recipe: Recipe(), workflowRef: "mid", with: [:]),
        ])
        let launcher = FakeSessionLauncher(projectRoot: root)
        let manager = WorkflowManager(launcher: launcher, workflowResolver: {
            switch $0 { case "mid": return mid; case "grand": return grand; default: return nil }
        })
        let runID = manager.startRun(document: outer, projectRoot: root, inputs: [:])
        XCTAssertEqual(launcher.launches.map(\.nodeID), ["g1"])   // g2 breaches; "other" must NOT launch
        XCTAssertEqual(manager.run(id: runID)?.status, .failed)
    }

    func testRehydrateCountsAgentsFromFinishedNestedChildOnDisk() throws {
        let runID = UUID(); let childID = UUID()
        let childDir = root.appendingPathComponent(".helm/runs/\(childID.uuidString)").path
        try FileManager.default.createDirectory(at: URL(fileURLWithPath: childDir), withIntermediateDirectories: true)
        let childRun = WorkflowRun(id: childID, workflowName: "sub", workflowVersion: 1, runDir: childDir,
            inputs: [:], status: .succeeded,
            nodeRuns: [NodeRun(nodeID: "c1", status: .succeeded, sessionIDs: ["g1"]),
                       NodeRun(nodeID: "c2", status: .succeeded, sessionIDs: ["g2"])])
        try RunStore(runDir: URL(fileURLWithPath: childDir)).save(childRun)
        let doc = WorkflowDocument(name: "outer", defaults: ParamSet(budget: Budget(maxAgents: 5)), nodes: [
            NodeDef(id: "build", type: .workflow, recipe: Recipe(), workflowRef: "sub", with: [:]),
        ])
        let manager = WorkflowManager(launcher: FakeSessionLauncher(projectRoot: root))
        let parentDir = root.appendingPathComponent(".helm/runs/\(runID.uuidString)").path
        let parentRun = WorkflowRun(id: runID, workflowName: "outer", workflowVersion: 1, runDir: parentDir,
            inputs: [:], status: .running,
            nodeRuns: [NodeRun(nodeID: "build", status: .running, attempts: 1, startedAt: Date(), childRunID: childID)])
        manager.rehydrate(run: parentRun, document: doc)
        XCTAssertEqual(manager.agentUsage(runID).used, 2)   // finished on-disk child's 2 sessions counted
    }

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

    func testOrchestratorReviseLoopThenApprove() throws {
        let launcher = FakeSessionLauncher(projectRoot: root)
        let manager = WorkflowManager(launcher: launcher)
        let runID = manager.startRun(document: orchDoc(), projectRoot: root, inputs: [:])
        try writeTeam(manager, runID, node: "orch", yaml: "name: team\nnodes:\n  - id: worker\n    recipe: { prompt: v1 }\n")
        manager.completeByToken(manager.run(id: runID)!.nodeRun(id: "orch")!.completionToken!)
        let firstChild = manager.run(id: runID)!.nodeRun(id: "orch")!.childRunID!
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "orch")?.status, .awaitingGate)

        // Revise → old preview discarded, a new orchestrator session launches.
        manager.reviseGate(runID: runID, nodeID: "orch", feedback: "use two workers")
        XCTAssertNil(manager.run(id: firstChild))   // old preview gone
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "orch")?.status, .running)

        // The revised session writes a new team + completes → a new proposal at a new childRunID.
        try writeTeam(manager, runID, node: "orch", yaml: "name: team2\nnodes:\n  - id: worker\n    recipe: { prompt: v2 }\n")
        manager.completeByToken(manager.run(id: runID)!.nodeRun(id: "orch")!.completionToken!)
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "orch")?.status, .awaitingGate)
        let secondChild = manager.run(id: runID)!.nodeRun(id: "orch")!.childRunID!
        XCTAssertNotEqual(secondChild, firstChild)
        XCTAssertEqual(manager.run(id: secondChild)?.workflowName, "team2")

        // Approve → the revised team runs.
        manager.approveGate(runID: runID, nodeID: "orch")
        XCTAssertTrue(launcher.launches.contains { $0.nodeID == "worker" })
    }

    func testOrchestratorRejectSkipsUnderSkipPolicy() throws {
        let manager = WorkflowManager(launcher: FakeSessionLauncher(projectRoot: root))
        let runID = manager.startRun(document: orchDoc(ParamSet(onFailure: .skip)), projectRoot: root, inputs: [:])
        try writeTeam(manager, runID, node: "orch", yaml: "name: team\nnodes:\n  - id: worker\n    recipe: { prompt: go }\n")
        manager.completeByToken(manager.run(id: runID)!.nodeRun(id: "orch")!.completionToken!)
        let childID = manager.run(id: runID)!.nodeRun(id: "orch")!.childRunID!
        manager.rejectGate(runID: runID, nodeID: "orch")
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "orch")?.status, .skipped)
        XCTAssertNil(manager.run(id: childID))   // preview discarded
        XCTAssertEqual(manager.run(id: runID)?.status, .completedWithSkips)   // run finalizes (not stuck .paused)
    }

    func testStaleReviseRejectOnRunningOrchestratorDoesNotDiscardLiveChild() throws {
        // A mis-timed revise/reject on an already-APPROVED orchestrator (team running) must NOT rip out
        // the live child run — the discard applies only to an unapproved .awaitingGate preview.
        let manager = WorkflowManager(launcher: FakeSessionLauncher(projectRoot: root))
        let runID = manager.startRun(document: orchDoc(), projectRoot: root, inputs: [:])
        try writeTeam(manager, runID, node: "orch", yaml: "name: team\nnodes:\n  - id: worker\n    recipe: { prompt: go }\n")
        manager.completeByToken(manager.run(id: runID)!.nodeRun(id: "orch")!.completionToken!)
        manager.approveGate(runID: runID, nodeID: "orch")   // team now running
        let liveChild = manager.run(id: runID)!.nodeRun(id: "orch")!.childRunID!
        XCTAssertNotNil(manager.run(id: liveChild))
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "orch")?.status, .running)   // NOT .awaitingGate
        manager.reviseGate(runID: runID, nodeID: "orch", feedback: "too late")   // stale
        manager.rejectGate(runID: runID, nodeID: "orch")                          // stale
        XCTAssertNotNil(manager.run(id: liveChild))   // live child survives both stale calls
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

    func testOrchestratorTeamCompletionSucceedsNode() throws {
        // Full happy path: approve → the team's worker completes → orchestrator node + root succeed.
        let launcher = FakeSessionLauncher(projectRoot: root)
        let manager = WorkflowManager(launcher: launcher)
        let runID = manager.startRun(document: orchDoc(), projectRoot: root, inputs: [:])
        try writeTeam(manager, runID, node: "orch", yaml: "name: team\nnodes:\n  - id: worker\n    recipe: { prompt: go }\n")
        manager.completeByToken(manager.run(id: runID)!.nodeRun(id: "orch")!.completionToken!)
        manager.approveGate(runID: runID, nodeID: "orch")
        let childID = manager.run(id: runID)!.nodeRun(id: "orch")!.childRunID!
        let workerToken = manager.run(id: childID)!.nodeRun(id: "worker")!.completionToken!
        manager.completeByToken(workerToken)
        XCTAssertEqual(manager.run(id: childID)?.status, .succeeded)
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "orch")?.status, .succeeded)
        XCTAssertEqual(manager.run(id: runID)?.status, .succeeded)
    }

    func testOrchestratorTeamCycleFails() throws {
        // The team names "root" (the same workflow already in the chain) → cycle → teamInvalid → fail.
        let manager = WorkflowManager(launcher: FakeSessionLauncher(projectRoot: root))
        let runID = manager.startRun(document: orchDoc(), projectRoot: root, inputs: [:])
        try writeTeam(manager, runID, node: "orch", yaml: "name: root\nnodes:\n  - id: worker\n    recipe: { prompt: go }\n")
        manager.completeByToken(manager.run(id: runID)!.nodeRun(id: "orch")!.completionToken!)
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "orch")?.status, .failed)
        XCTAssertEqual(manager.run(id: runID)?.status, .failed)
    }

    func testApproveWithMissingPreviewFailsNode() throws {
        // Rehydrate a gated orchestrator whose team file is GONE → no preview rebuilt → approve fails
        // the node cleanly (routes through onFailure), rather than stranding it .awaitingGate.
        let runID = UUID(); let childID = UUID()
        let orchRunDir = root.appendingPathComponent(".helm/runs/\(runID.uuidString)").path
        try FileManager.default.createDirectory(atPath: orchRunDir, withIntermediateDirectories: true)
        // (no team-orch.yaml written)
        let persisted = WorkflowRun(
            id: runID, workflowName: "root", workflowVersion: 1, runDir: orchRunDir,
            inputs: [:], status: .paused,
            nodeRuns: [NodeRun(nodeID: "orch", status: .awaitingGate, sessionIDs: ["s1"],
                               attempts: 1, startedAt: Date(), completionToken: "T", childRunID: childID)])
        let manager = WorkflowManager(launcher: FakeSessionLauncher(projectRoot: root))
        manager.rehydrate(run: persisted, document: orchDoc())
        XCTAssertNil(manager.run(id: childID))   // preview not rebuilt (file missing)
        manager.approveGate(runID: runID, nodeID: "orch")
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "orch")?.status, .failed)
    }

    func testRejectWorkflowManualGateKeepsFinishedChildRun() throws {
        // A .workflow node with gate: manual reaches .awaitingGate holding its COMPLETED child run.
        // Rejecting it must fail the node but NOT discard that finished child (only orchestrator
        // previews are discarded).
        let child = WorkflowDocument(name: "sub", nodes: [
            NodeDef(id: "c1", recipe: Recipe(promptTemplate: "c1")),
        ])
        let parent = WorkflowDocument(name: "outer", nodes: [
            NodeDef(id: "wf", type: .workflow, recipe: Recipe(), workflowRef: "sub", with: [:], gate: .manual),
        ])
        let launcher = FakeSessionLauncher(projectRoot: root)
        let manager = WorkflowManager(launcher: launcher, workflowResolver: { $0 == "sub" ? child : nil })
        let runID = manager.startRun(document: parent, projectRoot: root, inputs: [:])
        drainCompletions(manager, launcher)   // child runs + completes → wf node reaches .awaitingGate
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "wf")?.status, .awaitingGate)
        let childID = manager.run(id: runID)!.nodeRun(id: "wf")!.childRunID!
        XCTAssertNotNil(manager.run(id: childID))
        manager.rejectGate(runID: runID, nodeID: "wf")
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "wf")?.status, .failed)
        XCTAssertNotNil(manager.run(id: childID))   // finished child NOT discarded
    }

    func testTeamAgentProjectionFlatTeam() throws {
        let manager = WorkflowManager(launcher: FakeSessionLauncher(projectRoot: root))
        let runID = manager.startRun(document: orchDoc(ParamSet(budget: Budget(maxAgents: 5))), projectRoot: root, inputs: [:])
        try writeTeam(manager, runID, node: "orch", yaml: "name: team\nnodes:\n  - id: a\n    recipe: { prompt: a }\n  - id: b\n    recipe: { prompt: b }\n  - id: c\n    recipe: { prompt: c }\n")
        manager.completeByToken(manager.run(id: runID)!.nodeRun(id: "orch")!.completionToken!)
        let proj = manager.teamAgentProjection(runID: runID, nodeID: "orch")!
        XCTAssertEqual(proj.adds, 3)
        XCTAssertFalse(proj.hasNested)
        XCTAssertEqual(proj.used, 1)   // the orchestrator's planning session
        XCTAssertEqual(proj.cap, 5)
        XCTAssertFalse(proj.overBudget)
    }

    func testTeamAgentProjectionOverBudget() throws {
        let manager = WorkflowManager(launcher: FakeSessionLauncher(projectRoot: root))
        let runID = manager.startRun(document: orchDoc(ParamSet(budget: Budget(maxAgents: 2))), projectRoot: root, inputs: [:])
        try writeTeam(manager, runID, node: "orch", yaml: "name: team\nnodes:\n  - id: a\n    recipe: { prompt: a }\n  - id: b\n    recipe: { prompt: b }\n  - id: c\n    recipe: { prompt: c }\n")
        manager.completeByToken(manager.run(id: runID)!.nodeRun(id: "orch")!.completionToken!)
        let proj = manager.teamAgentProjection(runID: runID, nodeID: "orch")!
        XCTAssertEqual(proj.adds, 3)
        XCTAssertEqual(proj.used, 1)
        XCTAssertEqual(proj.cap, 2)
        XCTAssertTrue(proj.overBudget)   // 1 + 3 > 2
    }

    func testTeamAgentProjectionCountsDirectAndFlagsNested() throws {
        let manager = WorkflowManager(launcher: FakeSessionLauncher(projectRoot: root))
        let runID = manager.startRun(document: orchDoc(), projectRoot: root, inputs: [:])
        try writeTeam(manager, runID, node: "orch", yaml: "name: team\nnodes:\n  - id: s\n    recipe: { prompt: s }\n  - id: w\n    type: workflow\n    workflow: sub\n  - id: o\n    type: orchestrator\n    recipe: { prompt: plan }\n")
        manager.completeByToken(manager.run(id: runID)!.nodeRun(id: "orch")!.completionToken!)
        let proj = manager.teamAgentProjection(runID: runID, nodeID: "orch")!
        XCTAssertEqual(proj.adds, 2)      // session + orchestrator (a .workflow node launches no session directly)
        XCTAssertTrue(proj.hasNested)     // .workflow + .orchestrator spawn subtrees → adds is a lower bound
        XCTAssertNil(proj.cap)            // orchDoc() has no budget
        XCTAssertFalse(proj.overBudget)
    }

    func testTeamAgentProjectionNilWhenNotAtGate() {
        let manager = WorkflowManager(launcher: FakeSessionLauncher(projectRoot: root))
        let runID = manager.startRun(document: orchDoc(), projectRoot: root, inputs: [:])
        // orchestrator still running its session; no proposal yet
        XCTAssertNil(manager.teamAgentProjection(runID: runID, nodeID: "orch"))
    }
}
