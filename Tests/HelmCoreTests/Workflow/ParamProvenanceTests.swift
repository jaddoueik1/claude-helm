import XCTest
@testable import HelmCore

final class ParamProvenanceTests: XCTestCase {
    func testNodeValueWins() {
        var node = ParamSet(); node.model = "opus"
        var defaults = ParamSet(); defaults.model = "sonnet"
        XCTAssertEqual(ParamProvenance.layer(\.model, node: node, defaults: defaults), .node)
    }

    func testFallsBackToWorkflowDefaults() {
        let node = ParamSet()
        var defaults = ParamSet(); defaults.effort = .high
        XCTAssertEqual(ParamProvenance.layer(\.effort, node: node, defaults: defaults), .workflow)
    }

    func testUnsetEverywhereIsBuiltIn() {
        XCTAssertEqual(ParamProvenance.layer(\.parallelism, node: ParamSet(), defaults: ParamSet()), .builtIn)
    }
}
