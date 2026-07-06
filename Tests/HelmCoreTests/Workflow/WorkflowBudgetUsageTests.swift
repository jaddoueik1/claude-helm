import XCTest
@testable import HelmCore

final class WorkflowBudgetUsageTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("helm-budget-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func writeTranscript(_ sessionID: String, input: Int, output: Int) throws {
        let line = #"{"type":"assistant","message":{"model":"claude-x","usage":{"input_tokens":\#(input),"output_tokens":\#(output)}}}"#
        try (line + "\n").write(to: dir.appendingPathComponent("\(sessionID).jsonl"),
                                atomically: true, encoding: .utf8)
    }

    func testSubtreeTokensSumsAcrossSessions() throws {
        try writeTranscript("s1", input: 100, output: 50)   // 150
        try writeTranscript("s2", input: 200, output: 30)   // 230
        let total = WorkflowBudgetUsage.subtreeTokens(sessionIDs: ["s1", "s2", "missing"]) {
            self.dir.appendingPathComponent("\($0).jsonl")
        }
        XCTAssertEqual(total, 380)   // 150 + 230 + 0 (missing transcript contributes 0)
    }

    func testSubtreeTokensEmpty() {
        XCTAssertEqual(WorkflowBudgetUsage.subtreeTokens(sessionIDs: []) { _ in self.dir }, 0)
    }
}
