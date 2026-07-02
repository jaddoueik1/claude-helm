import Foundation
import HelmCore

/// Maps a `NodeLaunch` to a real Claude session: builds the launch via
/// `SessionManager` (honoring the engine's session id), registers it, and starts
/// the PTY through `TerminalController`. The session is a normal, watchable,
/// take-over-able Helm session; completion flows back when the session calls the `helm_complete` MCP tool.
@MainActor
final class TerminalSessionLauncher: @MainActor SessionLauncher {
    private let sessions: SessionManager
    private let terminals: TerminalController
    /// Resolve the real `Project` for a working directory when it belongs to the
    /// workspace, so per-project bookkeeping can attach. Best-effort: a workflow
    /// session is registered with `SessionManager` but not yet added to
    /// `AppState.openTerminals`, so full parity with a hand-started session
    /// (re-openable tab, termination-driven git/transcript refresh) lands with
    /// the Phase 1C UI.
    private let projectForPath: (String) -> Project?
    /// Called after a node's session launch is built + started, so the host can
    /// make it openable (record a terminal tab). Passes the launch + node id.
    var onLaunched: ((SessionLaunch, String) -> Void)?
    /// Writes the per-session MCP config enabling the `helm_complete` tool and returns its
    /// path; nil launches without the tool (e.g. the local server isn't up yet).
    var mcpConfigProvider: ((_ sessionID: String, _ completionToken: String) -> String?)?

    init(sessions: SessionManager, terminals: TerminalController,
         projectForPath: @escaping (String) -> Project?) {
        self.sessions = sessions
        self.terminals = terminals
        self.projectForPath = projectForPath
    }

    func launch(_ nodeLaunch: NodeLaunch) {
        // Falls back to a synthesized project for a path outside the workspace
        // (e.g. the assistant dir). The run still executes — routing is keyed by
        // sessionID, not project — but such a session won't surface per-project.
        let project = projectForPath(nodeLaunch.workingDirectory)
            ?? Project(name: URL(fileURLWithPath: nodeLaunch.workingDirectory).lastPathComponent,
                       path: nodeLaunch.workingDirectory)
        let mcpConfigPath = mcpConfigProvider?(nodeLaunch.sessionID, nodeLaunch.completionToken)
        guard let launch = sessions.makeNewSessionLaunch(
            project: project,
            prompt: nodeLaunch.prompt,
            systemPrompt: nodeLaunch.systemPrompt,
            model: nodeLaunch.params.model,
            permissionMode: nodeLaunch.params.permissionMode?.sessionMode ?? .default,
            mcpConfigPath: mcpConfigPath,
            sessionID: nodeLaunch.sessionID
        ) else {
            // No usable `claude` binary: the engine already marked this node
            // `.running`, and the completion tool call is its only exit — so a dropped launch
            // would strand the run silently. Surface it. A launch-failure event
            // that lets the engine mark the node `.failed` is a Phase 1C/2 follow-up.
            Diagnostics.log("workflow: dropped launch for node \(nodeLaunch.nodeID) — no claude binary resolved")
            return
        }
        sessions.register(launch: launch, title: "workflow: \(nodeLaunch.nodeID)", isResume: false)
        terminals.sessionIO(launch: launch)   // starts the PTY process now
        onLaunched?(launch, nodeLaunch.nodeID)
    }
}
