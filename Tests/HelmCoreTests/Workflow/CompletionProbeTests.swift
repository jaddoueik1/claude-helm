import XCTest
@testable import HelmCore

final class CompletionProbeTests: XCTestCase {
    func testProbeIgnoresUserPromptEchoAndRequiresAssistantEmission() throws {
        let token = "TOKEN-XYZ"
        let sentinel = WorkflowSentinel.line(token: token)
        let home = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("helm-probe-\(UUID().uuidString)")
        let projectRoot = URL(fileURLWithPath: "/tmp/proj-\(UUID().uuidString)")
        let dir = TranscriptPath.transcriptDirectory(forProjectPath: projectRoot.path, home: home)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = dir.appendingPathComponent("sess-1.jsonl")
        let probe = TranscriptCompletionProbe(home: home)

        // 1) Only the user prompt (which embeds the sentinel instruction) exists -> false.
        let userLine = #"{"type":"user","message":{"role":"user","content":"Do it.\n\#(sentinel)"}}"#
        try userLine.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertFalse(probe.sawCompletion(sessionID: "sess-1", token: token, projectRoot: projectRoot))

        // 2) Assistant emits the sentinel -> true.
        let asstLine = #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Done.\n\#(sentinel)"}]}}"#
        try (userLine + "\n" + asstLine).write(to: file, atomically: true, encoding: .utf8)
        XCTAssertTrue(probe.sawCompletion(sessionID: "sess-1", token: token, projectRoot: projectRoot))
    }
}
