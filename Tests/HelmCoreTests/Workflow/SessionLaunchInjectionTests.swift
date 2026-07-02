import XCTest
@testable import HelmCore

@MainActor
final class SessionLaunchInjectionTests: XCTestCase {
    private func manager() -> SessionManager {
        SessionManager(environment: ShellEnvironment(
            claudePath: "/usr/bin/true", environment: ["PATH": "/usr/bin:/bin"], loginShell: "/bin/sh"))
    }

    func testInjectedSessionIDIsUsedInFlagAndLaunch() {
        let sm = manager()
        let project = Project(name: "p", path: "/tmp/p")
        let launch = sm.makeNewSessionLaunch(project: project, prompt: "hi", sessionID: "abc-123")
        XCTAssertEqual(launch?.sessionID, "abc-123")
        XCTAssertEqual(launch?.arguments.first, "--session-id")
        XCTAssertEqual(launch?.arguments[1], "abc-123")
    }

    func testOmittedSessionIDStillMintsALoweredUUID() {
        let sm = manager()
        let launch = sm.makeNewSessionLaunch(project: Project(name: "p", path: "/tmp/p"))
        let id = try? XCTUnwrap(launch?.sessionID)
        XCTAssertNotNil(id)
        XCTAssertFalse(id!.isEmpty)
        XCTAssertEqual(id, id?.lowercased())
    }

    func testAppendSystemPromptFlagIncludedWhenProvided() {
        let sm = manager()
        let launch = sm.makeNewSessionLaunch(
            project: Project(name: "p", path: "/tmp/p"),
            prompt: "hi", systemPrompt: "CONTRACT", sessionID: "s1")
        let args = try! XCTUnwrap(launch?.arguments)
        let idx = try! XCTUnwrap(args.firstIndex(of: "--append-system-prompt"))
        XCTAssertEqual(args[idx + 1], "CONTRACT")
        // The flag must precede the positional prompt.
        XCTAssertLessThan(idx, try! XCTUnwrap(args.firstIndex(of: "hi")))
    }

    func testAppendSystemPromptFlagOmittedWhenNilOrBlank() {
        let sm = manager()
        let launch = sm.makeNewSessionLaunch(
            project: Project(name: "p", path: "/tmp/p"), prompt: "hi")
        XCTAssertFalse(try! XCTUnwrap(launch?.arguments).contains("--append-system-prompt"))
    }
}
