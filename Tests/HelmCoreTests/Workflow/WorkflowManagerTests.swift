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
}
