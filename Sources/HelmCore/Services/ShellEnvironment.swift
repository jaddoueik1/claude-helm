import Foundation

/// Resolves the environment needed to launch `claude` from a GUI app.
///
/// macOS GUI apps do not inherit the user's interactive shell `PATH`, so a bare
/// `claude` lookup fails even though it works in Terminal. This probes the user's
/// login shell once to recover a usable `PATH` and locate the `claude` binary,
/// then builds an environment that `claude` (and the tools it spawns) can use.
public struct ShellEnvironment: Sendable {
    /// Absolute path to the `claude` binary, if found.
    public var claudePath: String?
    /// Environment dictionary to launch processes with.
    public var environment: [String: String]
    /// The login shell used (e.g. `/bin/zsh`).
    public var loginShell: String

    public init(claudePath: String?, environment: [String: String], loginShell: String) {
        self.claudePath = claudePath
        self.environment = environment
        self.loginShell = loginShell
    }

    /// Environment formatted as `KEY=VALUE` strings (SwiftTerm's API).
    public var environmentArray: [String] {
        environment.map { "\($0.key)=\($0.value)" }
    }

    /// Removes environment markers that make a launched `claude` believe it is a
    /// nested Claude Code child session. When present, the spawned session runs
    /// in a degraded mode and does NOT persist a normal transcript — which breaks
    /// transcript-derived features (conversation, usage). Stripping them makes
    /// each launched session a clean, standalone top-level session.
    ///
    /// `ANTHROPIC_*` (auth) and `CLAUDE_CONFIG_DIR` are intentionally preserved.
    public static func sanitized(_ environment: [String: String]) -> [String: String] {
        var result = environment
        for key in environment.keys
        where key == "CLAUDECODE"
            || key == "CLAUDE_EFFORT"
            || key.hasPrefix("CLAUDE_CODE") {
            result.removeValue(forKey: key)
        }
        return result
    }

    /// Probes the login shell to recover PATH and the claude binary path.
    /// Blocking (~tens of ms); call once at startup off the main actor.
    public static func resolve(explicitClaudePath: String? = nil) -> ShellEnvironment {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        var env = sanitized(ProcessInfo.processInfo.environment)

        // Probe: print claude location, a delimiter, then PATH.
        let delimiter = "__HELM_DELIM__"
        let script = "command -v claude 2>/dev/null || true; printf '\\n\(delimiter)\\n'; printf '%s' \"$PATH\""
        let probe = ProcessRunner.run(executable: shell, arguments: ["-lic", script])

        var resolvedClaude: String? = explicitClaudePath
        if probe.succeeded {
            let parts = probe.stdout.components(separatedBy: delimiter)
            if resolvedClaude == nil {
                let candidate = parts.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !candidate.isEmpty, FileManager.default.isExecutableFile(atPath: candidate) {
                    resolvedClaude = candidate
                }
            }
            if parts.count > 1 {
                let loginPath = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                if !loginPath.isEmpty {
                    env["PATH"] = loginPath
                }
            }
        }

        // Common fallbacks if the probe didn't find claude.
        if resolvedClaude == nil {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let fallbacks = [
                "\(home)/.local/bin/claude",
                "/opt/homebrew/bin/claude",
                "/usr/local/bin/claude",
            ]
            resolvedClaude = fallbacks.first { FileManager.default.isExecutableFile(atPath: $0) }
        }

        // Make sure the terminal behaves like a real one.
        if env["TERM"] == nil { env["TERM"] = "xterm-256color" }
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }

        return ShellEnvironment(claudePath: resolvedClaude, environment: env, loginShell: shell)
    }
}
