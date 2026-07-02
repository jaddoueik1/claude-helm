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

    private final class FakeCompletionProbe: CompletionProbe {
        var completed = Set<String>()   // sessionIDs whose sentinel is "present"
        func sawCompletion(sessionID: String, token: String, projectRoot: URL) -> Bool {
            completed.contains(sessionID)
        }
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

    /// Simulate the Stop hook for every launched-but-not-yet-stopped session
    /// until no new sessions appear — mirroring how real Stop hooks arrive.
    private func drainStops(_ manager: WorkflowManager, _ launcher: FakeSessionLauncher,
                            _ probe: FakeCompletionProbe) {
        var stopped = Set<String>()
        while true {
            guard let next = launcher.launches.map(\.sessionID).first(where: { !stopped.contains($0) })
            else { break }
            stopped.insert(next)
            probe.completed.insert(next)                 // sentinel present
            manager.sessionStopped(sessionID: next)
        }
    }

    func testFullRunSucceedsPersistsAndSubstitutesArtifactPath() throws {
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = ["spec": ["spec.md"], "plan": ["plan.md"]]
        let probe = FakeCompletionProbe()
        let manager = WorkflowManager(launcher: launcher, probe: probe)
        let runID = manager.startRun(document: doc(), projectRoot: root, inputs: ["feature": "voice"])

        drainStops(manager, launcher, probe)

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
        let probe = FakeCompletionProbe()
        let manager = WorkflowManager(launcher: launcher, probe: probe)
        let runID = manager.startRun(document: doc(specGate: .manual),
                                     projectRoot: root, inputs: ["feature": "x"])

        // Spec runs, stops → awaiting gate; plan must NOT launch; run paused.
        probe.completed.insert(launcher.launches[0].sessionID)
        manager.sessionStopped(sessionID: launcher.launches[0].sessionID)
        XCTAssertEqual(manager.run(id: runID)?.status, .paused)
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "spec")?.status, .awaitingGate)
        XCTAssertFalse(launcher.launches.contains { $0.nodeID == "plan" })
        XCTAssertEqual(try RunStore(runDir: URL(fileURLWithPath: manager.run(id: runID)!.runDir))
            .load().status, .paused)

        // Approve → plan launches; drain → succeeded.
        manager.approveGate(runID: runID, nodeID: "spec")
        drainStops(manager, launcher, probe)
        XCTAssertEqual(manager.run(id: runID)?.status, .succeeded)
        XCTAssertTrue(launcher.launches.contains { $0.nodeID == "plan" })
    }

    func testStopWithoutSentinelWaits_thenCompletesWhenSentinelAppears() throws {
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = ["spec": ["spec.md"], "plan": ["plan.md"]]
        let probe = FakeCompletionProbe()
        let manager = WorkflowManager(launcher: launcher, probe: probe)
        let runID = manager.startRun(document: doc(), projectRoot: root, inputs: ["feature": "x"])
        let specSession = launcher.launches[0].sessionID

        // A Stop with no sentinel is just a turn boundary — spec stays running, no plan.
        manager.sessionStopped(sessionID: specSession)
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "spec")?.status, .running)
        XCTAssertFalse(launcher.launches.contains { $0.nodeID == "plan" })

        // Sentinel appears; the next Stop completes spec and launches plan.
        probe.completed.insert(specSession)
        manager.sessionStopped(sessionID: specSession)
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
    /// session→node mapping so the Stop hook that arrives *after* the relaunch advances
    /// it — without this, an in-flight run started before a rebuild could never complete.
    func testRehydratedRunCompletesOnStopAfterRelaunch() throws {
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = ["spec": ["spec.md"], "plan": ["plan.md"]]
        let probe = FakeCompletionProbe()
        let manager = WorkflowManager(launcher: launcher, probe: probe)   // fresh, as after relaunch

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

        // The post-relaunch Stop (sentinel present) now advances the run.
        probe.completed.insert(specSession)
        manager.sessionStopped(sessionID: specSession)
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

    func testCancelStopsAdvancementAndPersistsCancelled() throws {
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = ["spec": ["spec.md"], "plan": ["plan.md"]]
        let probe = FakeCompletionProbe()
        let manager = WorkflowManager(launcher: launcher, probe: probe)
        let runID = manager.startRun(document: doc(), projectRoot: root, inputs: ["feature": "x"])

        manager.cancelRun(runID: runID)
        XCTAssertEqual(manager.run(id: runID)?.status, .cancelled)
        XCTAssertEqual(try RunStore(runDir: URL(fileURLWithPath: manager.run(id: runID)!.runDir))
            .load().status, .cancelled)

        // A late Stop for the spec session must be a harmless no-op (no advance to plan),
        // even if its sentinel is present.
        probe.completed.insert(launcher.launches[0].sessionID)
        manager.sessionStopped(sessionID: launcher.launches[0].sessionID)
        XCTAssertEqual(manager.run(id: runID)?.status, .cancelled)
        XCTAssertFalse(launcher.launches.contains { $0.nodeID == "plan" })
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
}
