import XCTest
@testable import HelmCore

final class RunStoreTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("helm-runs-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func testSaveThenLoadReconstructsRun() throws {
        var run = WorkflowRun(id: UUID(), workflowName: "new-feature", workflowVersion: 1,
                              runDir: dir.path, inputs: ["feature": "x"])
        run.nodeRuns = [NodeRun(nodeID: "spec", status: .succeeded)]

        let store = RunStore(runDir: dir)
        try store.save(run)
        let loaded = try store.load()

        XCTAssertEqual(loaded.id, run.id)
        XCTAssertEqual(loaded.nodeRuns.first?.status, .succeeded)
    }

    func testLoadMissingThrows() {
        let store = RunStore(runDir: dir)
        XCTAssertThrowsError(try store.load())
    }

    func testSaveLoadDocumentRoundTrips() throws {
        let doc = WorkflowDocument(name: "team", nodes: [
            NodeDef(id: "orch", type: .orchestrator, recipe: Recipe(promptTemplate: "plan")),
            NodeDef(id: "wf", type: .workflow, recipe: Recipe(), workflowRef: "sub", with: [:]),
            NodeDef(id: "s", needs: ["orch"], recipe: Recipe(promptTemplate: "go")),
        ])
        let store = RunStore(runDir: dir)
        try store.saveDocument(doc)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("document.yaml").path))
        let loaded = store.loadDocument()
        XCTAssertEqual(loaded?.name, "team")
        XCTAssertEqual(loaded?.nodes.map(\.id), ["orch", "wf", "s"])
        XCTAssertEqual(loaded?.nodes.map(\.type), [.orchestrator, .workflow, .session])
    }

    func testLoadDocumentNilWhenAbsent() {
        XCTAssertNil(RunStore(runDir: dir).loadDocument())   // no document.yaml written
    }

    func testSaveDocumentCreatesRunDir() throws {
        let sub = dir.appendingPathComponent("nested/run-x")   // does not exist yet
        try RunStore(runDir: sub).saveDocument(WorkflowDocument(name: "w", nodes: [
            NodeDef(id: "a", recipe: Recipe(promptTemplate: "a")),
        ]))
        XCTAssertEqual(RunStore(runDir: sub).loadDocument()?.name, "w")
    }
}
