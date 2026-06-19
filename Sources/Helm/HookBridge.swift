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
    static var settingsURL: URL { supportDir.appendingPathComponent("helm-hooks-settings.json") }

    /// Writes the hook script and settings file (idempotent; safe to call each launch).
    static func install() {
        try? FileManager.default.createDirectory(at: hooksDir, withIntermediateDirectories: true)
        try? scriptContents.write(to: scriptURL, atomically: true, encoding: .utf8)
        try? settingsContents.write(to: settingsURL, atomically: true, encoding: .utf8)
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

    private static var scriptContents: String {
        """
        #!/usr/bin/env python3
        # Helm hook: records the session's transcript path keyed by cwd.
        import sys, json, os
        try:
            obj = json.loads(sys.stdin.read())
        except Exception:
            sys.exit(0)
        cwd = obj.get("cwd")
        if not cwd:
            sys.exit(0)
        hooks_dir = os.path.expanduser("~/Library/Application Support/Helm/hooks")
        try:
            os.makedirs(hooks_dir, exist_ok=True)
            enc = cwd.replace("/", "-") + ".json"
            with open(os.path.join(hooks_dir, enc), "w") as f:
                json.dump(obj, f)
        except Exception:
            pass
        sys.exit(0)
        """
    }

    private static var settingsContents: String {
        // Single-quote the script path so spaces ("Application Support") survive.
        let command = "python3 '\(scriptURL.path)'"
        return """
        {
          "hooks": {
            "SessionStart": [{ "hooks": [{ "type": "command", "command": "\(command)" }] }],
            "UserPromptSubmit": [{ "hooks": [{ "type": "command", "command": "\(command)" }] }],
            "Stop": [{ "hooks": [{ "type": "command", "command": "\(command)" }] }]
          }
        }
        """
    }
}
