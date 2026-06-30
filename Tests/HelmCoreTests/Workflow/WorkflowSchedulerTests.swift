import XCTest
@testable import HelmCore

final class WorkflowSchedulerTests: XCTestCase {
    private func node(_ id: String, needs: [String] = []) -> NodeDef {
        NodeDef(id: id, needs: needs, recipe: Recipe(promptTemplate: "x"))
    }

    func testRunnableReturnsRootsFirst() throws {
        let nodes = [node("a"), node("b", needs: ["a"])]
        let runnable = try WorkflowScheduler.runnable(nodes: nodes, completed: [])
        XCTAssertEqual(runnable.map(\.id), ["a"])
    }

    func testRunnableUnblocksAfterCompletion() throws {
        let nodes = [node("a"), node("b", needs: ["a"]), node("c", needs: ["a"])]
        let runnable = try WorkflowScheduler.runnable(nodes: nodes, completed: ["a"])
        XCTAssertEqual(Set(runnable.map(\.id)), ["b", "c"])
    }

    func testCompletedNodesAreNotRunnableAgain() throws {
        let nodes = [node("a"), node("b", needs: ["a"])]
        let runnable = try WorkflowScheduler.runnable(nodes: nodes, completed: ["a", "b"])
        XCTAssertTrue(runnable.isEmpty)
    }

    func testCycleDetectionThrows() {
        let nodes = [node("a", needs: ["b"]), node("b", needs: ["a"])]
        XCTAssertThrowsError(try WorkflowScheduler.runnable(nodes: nodes, completed: []))
    }
}
