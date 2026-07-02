import Foundation
import HelmCore

/// Installs and reads a Claude Code hook that lets Helm learn each session's
/// authoritative transcript path (and session id) straight from Claude.
///
/// On launch, sessions are started with `--settings <helm-hooks-settings.json>`,
/// which adds command hooks (SessionStart / UserPromptSubmit / Stop) that run a
/// small Python script. The script writes the hook payload to
/// `…/Helm/hooks/<encoded-cwd>.json`, overwriting each time, so Helm can map a
/// project directory to the real transcript file Claude is writing.
enum HookBridge {
    static var supportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Helm", isDirectory: true)
    }
    static var hooksDir: URL { supportDir.appendingPathComponent("hooks", isDirectory: true) }
    static var scriptURL: URL { supportDir.appendingPathComponent("helm-hook.py") }
    static var scriptCompletionURL: URL { supportDir.appendingPathComponent("helm-complete-mcp.py") }
    static var mcpDir: URL { supportDir.appendingPathComponent("mcp", isDirectory: true) }
    static var settingsURL: URL { supportDir.appendingPathComponent("helm-hooks-settings.json") }

    /// Writes the hook script and settings file (idempotent; safe to call each
    /// launch). Bakes in the current pairing token + port so the hook can ping
    /// Helm's `/internal/attention` endpoint.
    static func install(token: String, port: UInt16) {
        try? FileManager.default.createDirectory(at: hooksDir, withIntermediateDirectories: true)
        try? scriptContents(token: token, port: port).write(to: scriptURL, atomically: true, encoding: .utf8)
        try? CompletionMCPScript.python.write(to: scriptCompletionURL, atomically: true, encoding: .utf8)
        try? settingsContents().write(to: settingsURL, atomically: true, encoding: .utf8)
    }

    /// Writes a per-session `--mcp-config` that exposes the one-tool `helm` MCP server
    /// with this node's completion token baked in. Returns the file path, or nil on failure.
    @discardableResult
    static func writeCompletionMCPConfig(sessionID: String, completionToken: String,
                                         pairingToken: String, port: UInt16) -> URL? {
        let config: [String: Any] = [
            "mcpServers": [
                "helm": [
                    "type": "stdio",
                    "command": "python3",
                    "args": [scriptCompletionURL.path],
                    "env": [
                        "HELM_TOKEN": completionToken,
                        "HELM_PORT": String(port),
                        "HELM_PAIRING": pairingToken,
                    ],
                ],
            ],
        ]
        try? FileManager.default.createDirectory(at: mcpDir, withIntermediateDirectories: true)
        guard let data = try? JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted])
        else { return nil }
        let url = mcpDir.appendingPathComponent("\(sessionID).json")
        do { try data.write(to: url, options: .atomic); return url } catch { return nil }
    }

    static func hookInfoURL(forProjectPath path: String) -> URL {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        return hooksDir.appendingPathComponent(TranscriptPath.encode(path: standardized) + ".json")
    }

    /// The latest hook payload Claude reported for a project directory, if any.
    static func readHookInfo(forProjectPath path: String) -> HookInfo? {
        guard let data = try? Data(contentsOf: hookInfoURL(forProjectPath: path)) else { return nil }
        return try? JSONDecoder().decode(HookInfo.self, from: data)
    }

    // MARK: - Generated files

    private static func scriptContents(token: String, port: UInt16) -> String {
        """
        #!/usr/bin/env python3
        # Helm hook: records the session transcript path, and pings Helm when a
        # session needs attention (Notification = waiting on you; Stop = turn done).
        import sys, json, os, urllib.request
        try:
            obj = json.loads(sys.stdin.read())
        except Exception:
            sys.exit(0)
        cwd = obj.get("cwd")
        event = obj.get("hook_event_name", "")
        if cwd:
            hooks_dir = os.path.expanduser("~/Library/Application Support/Helm/hooks")
            try:
                os.makedirs(hooks_dir, exist_ok=True)
                with open(os.path.join(hooks_dir, cwd.replace("/", "-") + ".json"), "w") as f:
                    json.dump(obj, f)
            except Exception:
                pass
        if event in ("Notification", "Stop"):
            try:
                body = json.dumps({
                    "event": event,
                    "session_id": obj.get("session_id", ""),
                    "cwd": cwd or "",
                    "message": obj.get("message", ""),
                    "last": obj.get("last_assistant_message", ""),
                }).encode()
                req = urllib.request.Request(
                    "http://127.0.0.1:\(port)/internal/attention", data=body,
                    headers={"Content-Type": "application/json", "x-helm-token": "\(token)"})
                urllib.request.urlopen(req, timeout=3)
            except Exception:
                pass
        sys.exit(0)
        """
    }

    private static func settingsContents() -> String {
        // Single-quote the script path so spaces ("Application Support") survive.
        let command = "python3 '\(scriptURL.path)'"
        return """
        {
          "permissions": { "allow": ["mcp__helm__helm_complete"] },
          "hooks": {
            "SessionStart": [{ "hooks": [{ "type": "command", "command": "\(command)" }] }],
            "UserPromptSubmit": [{ "hooks": [{ "type": "command", "command": "\(command)" }] }],
            "Notification": [{ "hooks": [{ "type": "command", "command": "\(command)" }] }],
            "Stop": [{ "hooks": [{ "type": "command", "command": "\(command)" }] }]
          }
        }
        """
    }

}
