import XCTest
@testable import HelmCore

final class WorkflowScopesTests: XCTestCase {
    func testComputesAllThreeDirsUnderSupport() {
        let support = URL(fileURLWithPath: "/tmp/Helm")
        let spaceID = UUID()
        let scopes = WorkflowScopes(supportDir: support, spaceID: spaceID, projectPath: "/work/proj")
        XCTAssertEqual(scopes.globalDir.path, "/tmp/Helm/workflows")
        XCTAssertEqual(scopes.spaceDir?.path, "/tmp/Helm/spaces/\(spaceID.uuidString)/workflows")
        XCTAssertEqual(scopes.projectDir?.path, "/work/proj/.helm/workflows")
    }

    func testSpaceAndProjectAreOptional() {
        let scopes = WorkflowScopes(supportDir: URL(fileURLWithPath: "/tmp/Helm"),
                                    spaceID: nil, projectPath: nil)
        XCTAssertEqual(scopes.globalDir.path, "/tmp/Helm/workflows")
        XCTAssertNil(scopes.spaceDir)
        XCTAssertNil(scopes.projectDir)
    }

    func testSupportDirIsAppSupportHelm() {
        let dir = WorkflowScopes.supportDir(home: URL(fileURLWithPath: "/Users/x"))
        XCTAssertTrue(dir.path.hasSuffix("Helm"), dir.path)
    }
}
