import XCTest
@testable import HelmCore

final class ShellEnvironmentTests: XCTestCase {
    func testSanitizedStripsNestedClaudeMarkers() {
        let input = [
            "PATH": "/usr/bin",
            "HOME": "/Users/x",
            "CLAUDECODE": "1",
            "CLAUDE_CODE_CHILD_SESSION": "1",
            "CLAUDE_CODE_ENTRYPOINT": "cli",
            "CLAUDE_CODE_SESSION_ID": "abc",
            "CLAUDE_CODE_EXECPATH": "/x",
            "CLAUDE_EFFORT": "high",
        ]
        let out = ShellEnvironment.sanitized(input)
        XCTAssertNil(out["CLAUDECODE"])
        XCTAssertNil(out["CLAUDE_CODE_CHILD_SESSION"])
        XCTAssertNil(out["CLAUDE_CODE_ENTRYPOINT"])
        XCTAssertNil(out["CLAUDE_CODE_SESSION_ID"])
        XCTAssertNil(out["CLAUDE_CODE_EXECPATH"])
        XCTAssertNil(out["CLAUDE_EFFORT"])
        // Non-Claude-Code vars are preserved.
        XCTAssertEqual(out["PATH"], "/usr/bin")
        XCTAssertEqual(out["HOME"], "/Users/x")
    }

    func testSanitizedPreservesAuthAndConfig() {
        let input = [
            "ANTHROPIC_API_KEY": "sk-xxx",
            "CLAUDE_CONFIG_DIR": "/Users/x/.claude",
            "CLAUDECODE": "1",
        ]
        let out = ShellEnvironment.sanitized(input)
        XCTAssertEqual(out["ANTHROPIC_API_KEY"], "sk-xxx")
        XCTAssertEqual(out["CLAUDE_CONFIG_DIR"], "/Users/x/.claude")
        XCTAssertNil(out["CLAUDECODE"])
    }
}
