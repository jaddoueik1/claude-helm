import Foundation
import HelmCore

/// Maps a `NodeLaunch` to a real Claude session: builds the launch via
/// `SessionManager` (honoring the engine's session id), registers it, and starts
/// the PTY through `TerminalController`. The session is a normal, watchable,
/// take-over-able Helm session; completion flows back via the Stop hook.
@MainActor
final class TerminalSessionLauncher: @MainActor SessionLauncher {
    private let sessions: SessionManager
    private let terminals: TerminalController
    /// Resolve the real `Project` for a working directory so session→project
    /// bookkeeping (git refresh, transcripts) stays correct.
    private let projectForPath: (String) -> Project?

    init(sessions: SessionManager, terminals: TerminalController,
         projectForPath: @escaping (String) -> Project?) {
        self.sessions = sessions
        self.terminals = terminals
        self.projectForPath = projectForPath
    }

    func launch(_ nodeLaunch: NodeLaunch) {
        let project = projectForPath(nodeLaunch.workingDirectory)
            ?? Project(name: URL(fileURLWithPath: nodeLaunch.workingDirectory).lastPathComponent,
                       path: nodeLaunch.workingDirectory)
        guard let launch = sessions.makeNewSessionLaunch(
            project: project,
            prompt: nodeLaunch.prompt,
            model: nodeLaunch.params.model,
            permissionMode: nodeLaunch.params.permissionMode?.sessionMode ?? .default,
            sessionID: nodeLaunch.sessionID
        ) else { return }
        sessions.register(launch: launch, title: "workflow: \(nodeLaunch.nodeID)", isResume: false)
        terminals.sessionIO(launch: launch)   // starts the PTY process now
    }
}
