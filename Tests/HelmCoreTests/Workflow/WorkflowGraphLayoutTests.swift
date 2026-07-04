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

    func testGridSizeCountsColumnsAndRows() {
        let nodes = [
            NodeDef(id: "a", recipe: Recipe(promptTemplate: "a")),
            NodeDef(id: "b", needs: ["a"], recipe: Recipe(promptTemplate: "b")),
            NodeDef(id: "c", needs: ["a"], recipe: Recipe(promptTemplate: "c")),
        ]
        let size = WorkflowGraphLayout.gridSize(nodes: nodes)
        XCTAssertEqual(size.columns, 2)   // a at col 0; b,c at col 1
        XCTAssertEqual(size.rows, 2)      // b,c share col 1 → 2 rows
    }

    func testGridSizeEmpty() {
        let size = WorkflowGraphLayout.gridSize(nodes: [])
        XCTAssertEqual(size.columns, 0)
        XCTAssertEqual(size.rows, 0)
    }
}
