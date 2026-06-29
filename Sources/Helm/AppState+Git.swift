import Foundation
import HelmCore

extension AppState {
    /// Awaitable refresh of cached git status for a project (the awaitable form
    /// of the existing fire-and-forget `refreshGit`).
    func refreshGitStatus(project: Project) async {
        let status = await GitService.status(at: project.path)
        gitStatuses[project.id] = status
    }

    /// True if a Claude session is currently running in this project — used to
    /// warn before commits/discards that could capture or clobber in-progress edits.
    func hasRunningSession(project: Project) -> Bool {
        sessions.runningSessions(forProject: project.id).contains { $0.state == .running }
    }
}
