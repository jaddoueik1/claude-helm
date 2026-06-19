import XCTest
@testable import HelmCore

final class KnowledgeGraphServiceTests: XCTestCase {
    func testResolvePythonFromShebang() throws {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("graphify-\(UUID().uuidString)")
        try "#!/Users/x/.local/share/uv/tools/graphifyy/bin/python\nimport sys\n".write(to: tmp, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tmp) }
        XCTAssertEqual(
            KnowledgeGraphService.resolvePython(graphifyPath: tmp.path),
            "/Users/x/.local/share/uv/tools/graphifyy/bin/python"
        )
    }

    func testResolvePythonNilWithoutShebang() throws {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("nope-\(UUID().uuidString)")
        try "not a script".write(to: tmp, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tmp) }
        XCTAssertNil(KnowledgeGraphService.resolvePython(graphifyPath: tmp.path))
    }

    func testMCPConfigJSONShape() throws {
        let json = KnowledgeGraphService.mcpConfigJSON(python: "/py", graphPath: "/g/graph.json")
        let obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let servers = try XCTUnwrap(obj["mcpServers"] as? [String: Any])
        let kg = try XCTUnwrap(servers["space-kg"] as? [String: Any])
        XCTAssertEqual(kg["command"] as? String, "/py")
        XCTAssertEqual(kg["args"] as? [String], ["-m", "graphify.serve", "/g/graph.json"])
    }

    func testReadGraphCounts() throws {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("graph-\(UUID().uuidString).json")
        try #"{"nodes":[{"id":"a"},{"id":"b"},{"id":"c"}],"edges":[{"s":"a","t":"b"}]}"#
            .write(to: tmp, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let counts = try XCTUnwrap(KnowledgeGraphService.readGraphCounts(graphPath: tmp))
        XCTAssertEqual(counts.nodes, 3)
        XCTAssertEqual(counts.edges, 1)
    }

    func testVisualizationHTMLEmbedsNodesAndLibrary() throws {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("g-\(UUID().uuidString).json")
        try #"{"directed":true,"nodes":[{"id":"auth_py","label":"auth.py","community":0}],"links":[{"source":"auth_py","target":"auth_py","relation":"contains"}]}"#
            .write(to: tmp, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let html = try XCTUnwrap(KnowledgeGraphService.visualizationHTML(graphPath: tmp, libraryJS: "/*VISLIB*/"))
        XCTAssertTrue(html.contains("/*VISLIB*/"), "library must be inlined (no CDN)")
        XCTAssertFalse(html.contains("unpkg.com"), "must not reference a remote CDN")
        XCTAssertTrue(html.contains("auth.py"))
        XCTAssertTrue(html.contains("vis.Network"))
        XCTAssertTrue(html.contains("\"from\""))
    }

    func testReadGraphCountsLinksFallback() throws {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("graph-\(UUID().uuidString).json")
        try #"{"nodes":[{"id":"a"}],"links":[{"s":"a","t":"a"},{"s":"a","t":"a"}]}"#
            .write(to: tmp, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let counts = try XCTUnwrap(KnowledgeGraphService.readGraphCounts(graphPath: tmp))
        XCTAssertEqual(counts.edges, 2)
    }
}
