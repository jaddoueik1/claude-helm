import XCTest
@testable import HelmCore

final class WorkflowGraphLayoutTests: XCTestCase {
    private func node(_ id: String, _ needs: [String] = []) -> NodeDef {
        NodeDef(id: id, needs: needs, recipe: Recipe(promptTemplate: "x"))
    }

    func testLinearChainIsOneNodePerColumn() {
        let pos = WorkflowGraphLayout.layout(nodes: [node("a"), node("b", ["a"]), node("c", ["b"])])
        XCTAssertEqual(pos["a"], GridPosition(column: 0, row: 0))
        XCTAssertEqual(pos["b"], GridPosition(column: 1, row: 0))
        XCTAssertEqual(pos["c"], GridPosition(column: 2, row: 0))
    }

    func testDiamondStacksSiblingsInRows() {
        let pos = WorkflowGraphLayout.layout(nodes: [
            node("a"), node("b", ["a"]), node("c", ["a"]), node("d", ["b", "c"])])
        XCTAssertEqual(pos["a"]?.column, 0)
        XCTAssertEqual(pos["b"], GridPosition(column: 1, row: 0))
        XCTAssertEqual(pos["c"], GridPosition(column: 1, row: 1))
        XCTAssertEqual(pos["d"], GridPosition(column: 2, row: 0))
    }

    func testMultiDepSitsPastDeepestDependency() {
        let pos = WorkflowGraphLayout.layout(nodes: [node("a"), node("b", ["a"]), node("c", ["a", "b"])])
        XCTAssertEqual(pos["c"]?.column, 2)
    }
}
