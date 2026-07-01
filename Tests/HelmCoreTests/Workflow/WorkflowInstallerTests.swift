import XCTest
@testable import HelmCore

final class WorkflowInstallerTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("helm-wf-install-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func testInstallsParseableNewFeatureWorkflow() throws {
        let installer = WorkflowInstaller(globalDir: dir)
        let written = installer.installIfNeeded()
        XCTAssertEqual(written.count, 1)

        let url = dir.appendingPathComponent("new-feature.yaml")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        let doc = try WorkflowParser.parse(yaml: String(contentsOf: url, encoding: .utf8))
        XCTAssertEqual(doc.name, "new-feature")
        XCTAssertEqual(doc.nodes.map(\.id), ["spec", "plan", "build"])
    }

    func testSecondInstallIsIdempotentAndPreservesEdits() throws {
        let installer = WorkflowInstaller(globalDir: dir)
        _ = installer.installIfNeeded()
        let url = dir.appendingPathComponent("new-feature.yaml")
        try "name: edited\nnodes: []\n".write(to: url, atomically: true, encoding: .utf8)

        let writtenAgain = installer.installIfNeeded()
        XCTAssertTrue(writtenAgain.isEmpty)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "name: edited\nnodes: []\n")
    }
}
