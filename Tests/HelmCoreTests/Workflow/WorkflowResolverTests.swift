import XCTest
@testable import HelmCore

final class WorkflowResolverTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("helm-wf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ name: String, in dir: URL, named: String) throws -> URL {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(named).yaml")
        try "name: \(name)\nnodes: []\n".write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func testProjectShadowsSpaceShadowsGlobal() throws {
        let global = root.appendingPathComponent("global")
        let space = root.appendingPathComponent("space")
        let project = root.appendingPathComponent("project/.helm/workflows")
        _ = try write("from-global", in: global, named: "new-feature")
        _ = try write("from-space", in: space, named: "new-feature")
        _ = try write("from-project", in: project, named: "new-feature")

        let resolver = WorkflowResolver(globalDir: global, spaceDir: space, projectDir: project)
        let located = resolver.locate(name: "new-feature")
        XCTAssertEqual(located?.scope, .project)
    }

    func testListAllDedupesByPrecedence() throws {
        let global = root.appendingPathComponent("global")
        let project = root.appendingPathComponent("project/.helm/workflows")
        _ = try write("g", in: global, named: "shared")
        _ = try write("g2", in: global, named: "only-global")
        _ = try write("p", in: project, named: "shared")

        let resolver = WorkflowResolver(globalDir: global, spaceDir: nil, projectDir: project)
        let all = resolver.list()
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(all.first { $0.name == "shared" }?.scope, .project)
        XCTAssertEqual(all.first { $0.name == "only-global" }?.scope, .global)
    }

    func testMissingReturnsNil() {
        let resolver = WorkflowResolver(globalDir: root, spaceDir: nil, projectDir: nil)
        XCTAssertNil(resolver.locate(name: "nope"))
    }
}
