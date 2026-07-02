import Foundation
import Observation

/// Claude Code permission modes exposed in the New Session sheet.
public enum PermissionMode: String, CaseIterable, Sendable, Identifiable {
    case `default`
    case acceptEdits
    case auto
    case plan
    case bypassPermissions

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .default: return "Default (ask)"
        case .acceptEdits: return "Accept edits"
        case .auto: return "Auto"
        case .plan: return "Plan"
        case .bypassPermissions: return "Bypass permissions"
        }
    }
}

/// Everything the terminal pane needs to start a `claude` process.
public struct SessionLaunch: Sendable, Identifiable {
    public var id: String { sessionID }
    public var sessionID: String
    public var projectID: UUID
    public var executable: String
    public var arguments: [String]
    public var environment: [String: String]
    public var workingDirectory: String

    public var environmentArray: [String] {
        environment.map { "\($0.key)=\($0.value)" }
    }
}

public enum SessionRunState: Sendable, Hashable {
    case running
    case exited(Int32)
    case failed(String)
}

/// A session the app launched (live this run). Distinct from historical
/// transcripts discovered on disk.
public struct RunningSession: Identifiable, Sendable, Hashable {
    public var id: String          // session UUID
    public var projectID: UUID
    public var title: String
    public var startedAt: Date
    public var state: SessionRunState
    public var isResume: Bool
}

/// Builds launch specs for `claude` and tracks which sessions the app is running.
@MainActor
@Observable
public final class SessionManager {
    public private(set) var sessions: [RunningSession] = []
    public var environment: ShellEnvironment
    /// Optional path to an extra settings JSON (e.g. Helm's hook config) passed
    /// to every launched session via `--settings`.
    public var settingsPath: String?

    public init(environment: ShellEnvironment) {
        self.environment = environment
    }

    /// True when a usable `claude` binary was located.
    public var isClaudeAvailable: Bool { environment.claudePath != nil }

    /// Builds a launch for a brand new session in a project directory.
    /// Generates a fresh UUID and passes it via `--session-id` so the app knows
    /// the transcript file immediately.
    public func makeNewSessionLaunch(
        project: Project,
        prompt: String? = nil,
        systemPrompt: String? = nil,
        model: String? = nil,
        permissionMode: PermissionMode = .default,
        mcpConfigPath: String? = nil,
        sessionID: String? = nil
    ) -> SessionLaunch? {
        guard let claude = environment.claudePath else { return nil }
        let sessionID = sessionID ?? UUID().uuidString.lowercased()
        var args = ["--session-id", sessionID]
        if let settingsPath { args.append(contentsOf: ["--settings", settingsPath]) }
        if let mcpConfigPath { args.append(contentsOf: ["--mcp-config", mcpConfigPath]) }
        if let model, !model.isEmpty { args.append(contentsOf: ["--model", model]) }
        if permissionMode != .default {
            args.append(contentsOf: ["--permission-mode", permissionMode.rawValue])
        }
        if let systemPrompt, !systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            args.append(contentsOf: ["--append-system-prompt", systemPrompt])
        }
        if let prompt, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            args.append(prompt)
        }
        var env = environment.environment
        env["PWD"] = project.path
        return SessionLaunch(
            sessionID: sessionID,
            projectID: project.id,
            executable: claude,
            arguments: args,
            environment: env,
            workingDirectory: project.path
        )
    }

    /// Builds a launch that resumes an existing session by id.
    public func makeResumeLaunch(project: Project, sessionID: String, model: String? = nil, mcpConfigPath: String? = nil) -> SessionLaunch? {
        guard let claude = environment.claudePath else { return nil }
        var args = ["--resume", sessionID]
        if let settingsPath { args.append(contentsOf: ["--settings", settingsPath]) }
        if let mcpConfigPath { args.append(contentsOf: ["--mcp-config", mcpConfigPath]) }
        if let model, !model.isEmpty { args.append(contentsOf: ["--model", model]) }
        var env = environment.environment
        env["PWD"] = project.path
        return SessionLaunch(
            sessionID: sessionID,
            projectID: project.id,
            executable: claude,
            arguments: args,
            environment: env,
            workingDirectory: project.path
        )
    }

    // MARK: - Tracking

    public func register(launch: SessionLaunch, title: String, isResume: Bool) {
        let session = RunningSession(
            id: launch.sessionID,
            projectID: launch.projectID,
            title: title,
            startedAt: Date(),
            state: .running,
            isResume: isResume
        )
        sessions.removeAll { $0.id == session.id }
        sessions.append(session)
    }

    public func updateState(sessionID: String, to state: SessionRunState) {
        guard let idx = sessions.firstIndex(where: { $0.id == sessionID }) else { return }
        sessions[idx].state = state
    }

    public func remove(sessionID: String) {
        sessions.removeAll { $0.id == sessionID }
    }

    public func runningSessions(forProject projectID: UUID) -> [RunningSession] {
        sessions.filter { $0.projectID == projectID }
    }

    public func isRunning(sessionID: String) -> Bool {
        sessions.first(where: { $0.id == sessionID })?.state == .running
    }
}
