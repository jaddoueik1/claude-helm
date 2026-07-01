import XCTest
@testable import HelmCore

final class WorkflowPermissionModeTests: XCTestCase {
    func testMapsEveryCaseToTheMatchingSessionMode() {
        XCTAssertEqual(WorkflowPermissionMode.default.sessionMode, .default)
        XCTAssertEqual(WorkflowPermissionMode.acceptEdits.sessionMode, .acceptEdits)
        XCTAssertEqual(WorkflowPermissionMode.plan.sessionMode, .plan)
        XCTAssertEqual(WorkflowPermissionMode.bypassPermissions.sessionMode, .bypassPermissions)
    }

    func testRawValuesAlign() {
        for mode in [WorkflowPermissionMode.default, .acceptEdits, .plan, .bypassPermissions] {
            XCTAssertEqual(mode.sessionMode.rawValue, mode.rawValue)
        }
    }
}
