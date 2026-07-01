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
}
