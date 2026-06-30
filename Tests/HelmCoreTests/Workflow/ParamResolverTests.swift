import XCTest
@testable import HelmCore

final class ParamResolverTests: XCTestCase {
    func testHigherPriorityLayerWins() {
        var workflow = ParamSet(); workflow.model = "sonnet"; workflow.effort = .high
        var node = ParamSet(); node.model = "opus"          // node overrides model
        // layers ordered highest -> lowest priority
        let r = ParamResolver().resolve(layers: [node, workflow])
        XCTAssertEqual(r.model, "opus")   // from node
        XCTAssertEqual(r.effort, .high)   // inherited from workflow
    }

    func testScopeDefaultsCascade() {
        var global = ParamSet(); global.permissionMode = .default
        var space = ParamSet(); space.permissionMode = .plan
        let r = ParamResolver().resolve(layers: [space, global])
        XCTAssertEqual(r.permissionMode, .plan)
    }

    func testBuiltInDefaultsFillUnsetFields() {
        let r = ParamResolver().resolve(layers: [ParamSet()])
        XCTAssertEqual(r.permissionMode, .default)
        XCTAssertEqual(r.onFailure, .halt)
        XCTAssertEqual(r.parallelism, 1)
        XCTAssertEqual(r.worktree, WorktreeMode.none)
        XCTAssertEqual(r.notify, .desktop)
        XCTAssertEqual(r.maxDepth, 2)
        XCTAssertEqual(r.contextBudget, 0)
    }

    func testBudgetClampNeverRaisesCap() {
        let cap = Budget(maxAgents: 6, tokens: 1_000_000)
        let assigned = Budget(maxAgents: 99, tokens: 5_000_000)
        let clamped = assigned.clamped(to: cap)
        XCTAssertEqual(clamped.maxAgents, 6)
        XCTAssertEqual(clamped.tokens, 1_000_000)
    }

    func testBudgetClampKeepsLowerValues() {
        let cap = Budget(maxAgents: 6, tokens: 1_000_000)
        let assigned = Budget(maxAgents: 2, tokens: 500_000)
        let clamped = assigned.clamped(to: cap)
        XCTAssertEqual(clamped.maxAgents, 2)
        XCTAssertEqual(clamped.tokens, 500_000)
    }
}
