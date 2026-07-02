import XCTest
@testable import HelmCore

final class CompletionMCPScriptTests: XCTestCase {
    func testSchemaRequiresTaskId() {
        let s = CompletionMCPScript.python
        XCTAssertTrue(s.contains("\"required\": [\"task_id\"]"))
        XCTAssertTrue(s.contains("\"task_id\""))
        XCTAssertTrue(s.contains("\"additionalProperties\": False"))
    }

    func testShimValidatesTaskIdAgainstToken() {
        let s = CompletionMCPScript.python
        XCTAssertTrue(s.contains("task_id != TOKEN"))
        XCTAssertTrue(s.contains("task_id mismatch"))
        // On mismatch it must NOT signal completion.
        XCTAssertTrue(s.contains("\"isError\": True"))
    }
}
