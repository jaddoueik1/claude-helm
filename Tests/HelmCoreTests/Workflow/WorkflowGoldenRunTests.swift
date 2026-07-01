import XCTest
@testable import HelmCore

@MainActor
final class WorkflowGoldenRunTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("helm-golden-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    /// A stub "claude": ignores its args, writes the file named by $HELM_STUB_OUT.
    private func writeStubBinary() throws -> String {
        let url = root.appendingPathComponent("stub-claude.sh")
        try """
        #!/bin/sh
        mkdir -p "$(dirname "$HELM_STUB_OUT")"
        printf 'done' > "$HELM_STUB_OUT"
        """.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.path
    }

    private struct AlwaysCompleteProbe: CompletionProbe {
        func sawCompletion(sessionID: String, token: String, projectRoot: URL) -> Bool { true }
    }

    func testGoldenRunThroughRealSubprocess() throws {
        let stub = try writeStubBinary()
        let env = ShellEnvironment(claudePath: stub,
                                   environment: ["PATH": "/usr/bin:/bin"], loginShell: "/bin/sh")
        let sessions = SessionManager(environment: env)
        let project = Project(name: "proj", path: root.path)

        let document = WorkflowDocument(
            name: "golden",
            nodes: [
                NodeDef(id: "spec", recipe: Recipe(promptTemplate: "make spec"),
                        outputs: ["spec": "out/spec.md"], gate: .auto),
                NodeDef(id: "plan", needs: ["spec"],
                        recipe: Recipe(promptTemplate: "plan from {{spec}}"),
                        inputs: ["spec": ArtifactBinding(from: "spec.spec")],
                        outputs: ["plan": "out/plan.md"], gate: .auto),
            ])

        let launcher = StubSessionLauncher(
            sessions: sessions, project: project, projectRoot: root,
            outputsByNode: ["spec": "out/spec.md", "plan": "out/plan.md"])
        let manager = WorkflowManager(launcher: launcher, probe: AlwaysCompleteProbe())
        launcher.manager = manager

        let done = expectation(description: "run reaches a terminal state")
        manager.onRunChanged = { run in
            if run.status == .succeeded || run.status == .failed { done.fulfill() }
        }

        let runID = manager.startRun(document: document, projectRoot: root, inputs: [:])
        wait(for: [done], timeout: 20)

        XCTAssertEqual(manager.run(id: runID)?.status, .succeeded)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("out/spec.md").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("out/plan.md").path))
        // run.json persisted the real artifact paths.
        let loaded = try RunStore(runDir: URL(fileURLWithPath: manager.run(id: runID)!.runDir)).load()
        XCTAssertEqual(loaded.nodeRun(id: "plan")?.artifacts["plan"],
                       root.appendingPathComponent("out/plan.md").path)
    }
}
