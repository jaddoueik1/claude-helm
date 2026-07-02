import XCTest
import Foundation
@testable import HelmCore

final class CompletionMCPScriptTests: XCTestCase {
    func testSchemaRequiresTaskId() {
        let s = CompletionMCPScript.python
        XCTAssertTrue(s.contains("\"required\": [\"task_id\"]"))
        XCTAssertTrue(s.contains("\"task_id\""))
        XCTAssertTrue(s.contains("\"additionalProperties\": False"))
    }

    func testShimValidatesTaskIdAgainstToken() {
        let s = CompletionMCPScript.python
        XCTAssertTrue(s.contains("task_id != TOKEN"))
        XCTAssertTrue(s.contains("task_id mismatch"))
        // On mismatch it must NOT signal completion.
        XCTAssertTrue(s.contains("\"isError\": True"))
    }

    /// Runs the shim under python3, feeding newline-delimited JSON-RPC on stdin and
    /// returning stdout. Returns nil when python3 is unavailable (test skips itself).
    private func runShim(requests: [String], token: String) -> String? {
        guard ProcessRunner.run(executable: "/usr/bin/env",
                                arguments: ["python3", "--version"]).succeeded else { return nil }
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("helm-shim-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("helm-complete-mcp.py")
        try? CompletionMCPScript.python.write(to: script, atomically: true, encoding: .utf8)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = ["python3", script.path]
        // Port 1 has nothing listening, so a validated call's POST fails and returns
        // "could not reach Helm" — which still proves validation was passed.
        proc.environment = ["HELM_TOKEN": token, "HELM_PORT": "1", "HELM_PAIRING": "pair"]
        let inPipe = Pipe(); let outPipe = Pipe()
        proc.standardInput = inPipe; proc.standardOutput = outPipe
        do { try proc.run() } catch { return nil }   // launch failure → nil → XCTSkip, same as python3-absent
        // Payloads here are tiny (well under the OS pipe buffer), so writing all of stdin
        // before draining stdout cannot deadlock. Do not reuse this for large I/O without
        // draining stdout on a background queue while writing stdin.
        inPipe.fileHandleForWriting.write(Data((requests.joined(separator: "\n") + "\n").utf8))
        try? inPipe.fileHandleForWriting.close()
        let out = outPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return String(data: out, encoding: .utf8)
    }

    func testRoundTripListsTaskIdSchemaAndRejectsWrongId() throws {
        let list = #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#
        let wrong = #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"helm_complete","arguments":{"task_id":"WRONG"}}}"#
        guard let out = runShim(requests: [list, wrong], token: "TOKEN-XYZ") else {
            throw XCTSkip("python3 not available")
        }
        XCTAssertTrue(out.contains("\"required\""), out)
        XCTAssertTrue(out.contains("task_id"), out)
        // Wrong id → isError, and it names the correct id to retry with.
        XCTAssertTrue(out.contains("task_id mismatch"), out)
        XCTAssertTrue(out.contains("TOKEN-XYZ"), out)
    }

    func testRoundTripAcceptsMatchingId() throws {
        let call = #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"helm_complete","arguments":{"task_id":"TOKEN-XYZ"}}}"#
        guard let out = runShim(requests: [call], token: "TOKEN-XYZ") else {
            throw XCTSkip("python3 not available")
        }
        // Matching id passes validation (no mismatch); the POST then fails to the dead
        // port, so we see the reach-Helm message — proof it got past validation.
        XCTAssertFalse(out.contains("task_id mismatch"), out)
        XCTAssertTrue(out.contains("could not reach Helm"), out)
    }
}
