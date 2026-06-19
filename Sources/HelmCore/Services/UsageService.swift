import Foundation

/// Fetches the exact `/usage` output by running `claude -p "/usage"` headlessly,
/// rather than re-deriving usage from transcripts (which never matches Claude's
/// own plan/limit accounting).
public enum UsageService {

    public struct Result: Sendable {
        public var text: String
        public var succeeded: Bool
    }

    public static func fetchUsage(
        claudePath: String,
        environment: [String: String],
        cwd: String
    ) async -> Result {
        let process = await ProcessRunner.runAsync(
            executable: claudePath,
            arguments: ["-p", "/usage"],
            currentDirectory: cwd,
            environment: environment
        )
        let raw = process.succeeded
            ? process.stdout
            : [process.stdout, process.stderr].filter { !$0.isEmpty }.joined(separator: "\n")
        let cleaned = stripANSI(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        return Result(text: cleaned, succeeded: process.succeeded && !cleaned.isEmpty)
    }

    /// Removes ANSI CSI and OSC escape sequences from terminal output.
    static func stripANSI(_ string: String) -> String {
        var result = string
        for pattern in ["\u{1B}\\[[0-9;?]*[ -/]*[@-~]", "\u{1B}\\][^\u{07}]*\u{07}"] {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(result.startIndex..., in: result)
                result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "")
            }
        }
        return result
    }
}
