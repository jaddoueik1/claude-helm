import Foundation
import HelmCore

extension AppState {
    /// Awaitable refresh of cached git status for a project (the awaitable form
    /// of the existing fire-and-forget `refreshGit`).
    func refreshGitStatus(project: Project) async {
        let status = await GitService.status(at: project.path)
        gitStatuses[project.id] = status
    }

    /// Run a git mutation, refresh status afterward, and return the result so the
    /// caller can surface `stderr` on failure.
    @discardableResult
    func gitMutate(project: Project, _ op: @Sendable (String) async -> GitOpResult) async -> GitOpResult {
        let result = await op(project.path)
        await refreshGitStatus(project: project)
        return result
    }

    /// True if a Claude session is currently running in this project — used to
    /// warn before commits/discards that could capture or clobber in-progress edits.
    func hasRunningSession(project: Project) -> Bool {
        sessions.runningSessions(forProject: project.id).contains { $0.state == .running }
    }
}
