import XCTest
@testable import HelmCore

final class WorkflowRunTests: XCTestCase {
    func testRunRoundTripsThroughCodable() throws {
        var run = WorkflowRun(id: UUID(), workflowName: "new-feature",
                              workflowVersion: 1, runDir: "/tmp/run",
                              inputs: ["feature": "voice control"])
        run.nodeRuns = [NodeRun(nodeID: "spec"), NodeRun(nodeID: "plan")]
        run.nodeRuns[0].status = .succeeded
        run.nodeRuns[0].artifacts = ["spec": "/tmp/spec.md"]

        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(run)
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(WorkflowRun.self, from: data)

        XCTAssertEqual(decoded.workflowName, "new-feature")
        XCTAssertEqual(decoded.nodeRuns.count, 2)
        XCTAssertEqual(decoded.nodeRuns[0].status, .succeeded)
        XCTAssertEqual(decoded.nodeRuns[0].artifacts["spec"], "/tmp/spec.md")
    }

    func testNodeRunLookupByID() {
        var run = WorkflowRun(id: UUID(), workflowName: "w", workflowVersion: 1,
                              runDir: "/tmp", inputs: [:])
        run.nodeRuns = [NodeRun(nodeID: "a"), NodeRun(nodeID: "b")]
        XCTAssertEqual(run.nodeRun(id: "b")?.nodeID, "b")
        XCTAssertNil(run.nodeRun(id: "z"))
    }
}
