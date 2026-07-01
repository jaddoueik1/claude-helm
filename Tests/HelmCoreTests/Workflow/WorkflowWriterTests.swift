import XCTest
@testable import HelmCore

final class WorkflowWriterTests: XCTestCase {
    private var root: URL!
    private var support: URL!
    private var projectPath: String!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("helm-wf-writer-\(UUID().uuidString)")
        support = root.appendingPathComponent("support")
        projectPath = root.appendingPathComponent("project").path
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func writer(project: Bool = true, space: UUID? = nil) -> WorkflowWriter {
        WorkflowWriter(scopes: WorkflowScopes(
            supportDir: support, spaceID: space, projectPath: project ? projectPath : nil))
    }
    private func doc(_ name: String) -> WorkflowDocument {
        WorkflowDocument(name: name, nodes: [NodeDef(id: "a", recipe: Recipe(promptTemplate: "hi"))])
    }

    func testSaveWritesParseableFileToProjectScope() throws {
        let url = try writer().save(doc("my-flow"), scope: .project)
        XCTAssertEqual(url.lastPathComponent, "my-flow.yaml")
        XCTAssertTrue(url.path.hasSuffix("/project/.helm/workflows/my-flow.yaml"))
        let back = try WorkflowParser.parse(yaml: String(contentsOf: url, encoding: .utf8))
        XCTAssertEqual(back.name, "my-flow")
    }

    func testSameScopeCollisionIsBlocked() throws {
        _ = try writer().save(doc("dup"), scope: .project)
        XCTAssertThrowsError(try writer().save(doc("dup"), scope: .project)) {
            XCTAssertEqual($0 as? WorkflowWriter.WriteError, .nameExists("dup", .project))
        }
    }

    func testOverwritingTheEditedFileIsAllowed() throws {
        let url = try writer().save(doc("edit-me"), scope: .project)
        let edited = WorkflowDocument(name: "edit-me", nodes: [
            NodeDef(id: "a", recipe: Recipe(promptTemplate: "changed"))
        ])
        let url2 = try writer().save(edited, scope: .project, overwriting: url)
        XCTAssertEqual(url, url2)
        let back = try WorkflowParser.parse(yaml: String(contentsOf: url2, encoding: .utf8))
        XCTAssertEqual(back.nodes[0].recipe.promptTemplate, "changed")
    }

    func testRefusesToOverwriteBuiltInInGlobal() {
        XCTAssertThrowsError(try writer(project: false).save(doc("new-feature"), scope: .global)) {
            XCTAssertEqual($0 as? WorkflowWriter.WriteError, .isBuiltIn("new-feature"))
        }
    }

    func testBuiltInNameIsFineOutsideGlobal() throws {
        let url = try writer().save(doc("new-feature"), scope: .project)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testRejectsUnsafeNames() {
        for bad in ["", "../evil", "Has Space", "UPPER", "dots.in.name", "sub/dir"] {
            XCTAssertThrowsError(try writer().save(doc(bad), scope: .project),
                                 "expected \(bad) to be rejected")
        }
    }

    func testRejectsInvalidDocument() {
        let invalid = WorkflowDocument(name: "bad", nodes: [NodeDef(id: "a", recipe: Recipe())])
        XCTAssertThrowsError(try writer().save(invalid, scope: .project)) {
            guard case .invalidDocument = ($0 as? WorkflowWriter.WriteError) else {
                return XCTFail("expected .invalidDocument, got \($0)")
            }
        }
    }

    func testScopeUnavailableWhenDirMissing() {
        XCTAssertThrowsError(try writer(project: false).save(doc("x"), scope: .project)) {
            XCTAssertEqual($0 as? WorkflowWriter.WriteError, .scopeUnavailable(.project))
        }
    }

    func testDeleteRemovesFile() throws {
        let url = try writer().save(doc("gone"), scope: .project)
        try writer().delete(at: url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testDeleteMissingFileThrows() {
        let ghost = URL(fileURLWithPath: projectPath)
            .appendingPathComponent(".helm/workflows/ghost.yaml")
        XCTAssertThrowsError(try writer().delete(at: ghost))
    }

    func testDeleteRefusesBuiltInInGlobal() throws {
        let w = writer(project: false)
        let globalDir = support.appendingPathComponent("workflows")
        try FileManager.default.createDirectory(at: globalDir, withIntermediateDirectories: true)
        let url = globalDir.appendingPathComponent("new-feature.yaml")
        try "name: new-feature\nnodes: []\n".write(to: url, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try w.delete(at: url)) {
            XCTAssertEqual($0 as? WorkflowWriter.WriteError, .isBuiltIn("new-feature"))
        }
    }
}
