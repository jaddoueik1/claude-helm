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
}
