import XCTest
@testable import HelmCore

final class WorkflowModelsTests: XCTestCase {
    func testParamSetDefaultsAreAllNil() {
        let p = ParamSet()
        XCTAssertNil(p.model)
        XCTAssertNil(p.effort)
        XCTAssertNil(p.budget)
        XCTAssertNil(p.worktree)
    }

    func testOnFailureRetryRoundTripsThroughCodable() throws {
        let value = OnFailure.retry(3)
        let data = try JSONEncoder().encode(value)
        let decoded = try JSONDecoder().decode(OnFailure.self, from: data)
        XCTAssertEqual(decoded, .retry(3))
    }

    func testOnFailureHaltEncodesAsString() throws {
        let data = try JSONEncoder().encode(OnFailure.halt)
        XCTAssertEqual(String(data: data, encoding: .utf8), "\"halt\"")
    }

    func testParamSetCodableRoundTrip() throws {
        var p = ParamSet()
        p.model = "opus"
        p.effort = .max
        p.budget = Budget(maxAgents: 6, tokens: 1_500_000)
        let data = try JSONEncoder().encode(p)
        let decoded = try JSONDecoder().decode(ParamSet.self, from: data)
        XCTAssertEqual(decoded, p)
    }
}
