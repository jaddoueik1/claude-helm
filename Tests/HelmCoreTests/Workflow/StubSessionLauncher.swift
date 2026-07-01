import Foundation
@testable import HelmCore

/// A real `SessionLauncher`: assembles args via `SessionManager.makeNewSessionLaunch`
/// (honoring the engine's pre-assigned session id), runs the launch's executable as
/// a subprocess, and on exit calls `manager.sessionStopped` — the Stop hook's stand-in.
@MainActor
final class StubSessionLauncher: SessionLauncher {
    private let sessions: SessionManager
    private let project: Project
    private let projectRoot: URL
    /// nodeID → relative artifact path the stub should write (via `HELM_STUB_OUT`).
    private let outputsByNode: [String: String]
    weak var manager: WorkflowManager?

    init(sessions: SessionManager, project: Project, projectRoot: URL,
         outputsByNode: [String: String]) {
        self.sessions = sessions
        self.project = project
        self.projectRoot = projectRoot
        self.outputsByNode = outputsByNode
    }

    func launch(_ nodeLaunch: NodeLaunch) {
        guard var launch = sessions.makeNewSessionLaunch(
            project: project,
            prompt: nodeLaunch.prompt,
            model: nodeLaunch.params.model,
            permissionMode: Self.sessionPermissionMode(for: nodeLaunch.params.permissionMode),
            sessionID: nodeLaunch.sessionID
        ) else { return }

        if let rel = outputsByNode[nodeLaunch.nodeID] {
            launch.environment["HELM_STUB_OUT"] = projectRoot.appendingPathComponent(rel).path
        }
        let sid = nodeLaunch.sessionID
        DispatchQueue.global().async { [weak self] in
            _ = ProcessRunner.run(executable: launch.executable,
                                  arguments: launch.arguments,
                                  currentDirectory: launch.workingDirectory,
                                  environment: launch.environment)
            DispatchQueue.main.async { self?.manager?.sessionStopped(sessionID: sid) }
        }
    }

    /// `NodeDef.params.permissionMode` is the workflow-document's `WorkflowPermissionMode`
    /// (no `.auto` case); `SessionManager.makeNewSessionLaunch` takes the live-session
    /// `PermissionMode`. Map the overlapping cases; default when absent.
    private static func sessionPermissionMode(for mode: WorkflowPermissionMode?) -> PermissionMode {
        switch mode {
        case .none, .default: return .default
        case .acceptEdits: return .acceptEdits
        case .plan: return .plan
        case .bypassPermissions: return .bypassPermissions
        }
    }
}
