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
                queue.append(contentsOf: engine.handle(.sessionStopped(sessionID: l.sessionID)))
            case .finished, .nodeFailed, .awaitGate:
                terminal.append(effect)
            }
        }
        return terminal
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
        effects = engine.handle(.sessionStopped(sessionID: specLaunch.sessionID))
        XCTAssertEqual(effects, [.awaitGate(nodeID: "spec")])
        XCTAssertEqual(engine.run.status, .paused)
        XCTAssertFalse(launcher.launches.contains { $0.nodeID == "plan" })

        // Approve -> plan launches; drain to completion.
        let terminal = drain(engine, launcher, initial: engine.handle(.gateApproved(nodeID: "spec")))
        XCTAssertEqual(terminal, [.finished(success: true)])
        XCTAssertTrue(launcher.launches.contains { $0.nodeID == "plan" })
    }

    func testMissingOutputFailsRunUnderHaltPolicy() {
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = [:]   // spec writes nothing -> output contract fails
        let engine = WorkflowEngine(
            document: doc(specGate: .auto), runID: UUID(), projectRoot: root,
            inputs: ["feature": "x"])

        let terminal = drain(engine, launcher, initial: engine.start())
        XCTAssertEqual(terminal.first, .nodeFailed(nodeID: "spec", reason:
            terminal.first.flatMap { if case .nodeFailed(_, let r) = $0 { r } else { nil } } ?? ""))
        XCTAssertEqual(engine.run.status, .failed)
        XCTAssertFalse(launcher.launches.contains { $0.nodeID == "plan" })
    }
}
