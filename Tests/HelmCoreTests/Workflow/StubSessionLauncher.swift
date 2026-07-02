import Foundation
@testable import HelmCore

/// A real `SessionLauncher`: assembles args via `SessionManager.makeNewSessionLaunch`
/// (honoring the engine's pre-assigned session id), runs the launch's executable as
/// a subprocess, and on exit calls `manager.completeByToken` — the completion tool's stand-in.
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
            permissionMode: nodeLaunch.params.permissionMode?.sessionMode ?? .default,
            sessionID: nodeLaunch.sessionID
        ) else { return }

        if let rel = outputsByNode[nodeLaunch.nodeID] {
            launch.environment["HELM_STUB_OUT"] = projectRoot.appendingPathComponent(rel).path
        }
        let token = nodeLaunch.completionToken
        DispatchQueue.global().async { [weak self] in
            _ = ProcessRunner.run(executable: launch.executable,
                                  arguments: launch.arguments,
                                  currentDirectory: launch.workingDirectory,
                                  environment: launch.environment)
            DispatchQueue.main.async { self?.manager?.completeByToken(token) }
        }
    }
}
