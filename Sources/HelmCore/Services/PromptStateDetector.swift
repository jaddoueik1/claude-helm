// Sources/HelmCore/Services/PromptStateDetector.swift
import Foundation

/// Heuristically detects whether the tail of Claude's output is an interactive
/// prompt awaiting an answer. Conservative: returns nil when unsure.
public enum PromptStateDetector {
    public static func detect(_ output: String) -> ClaudePromptState? {
        // Look only at the last ~25 non-empty lines.
        let lines = output.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .suffix(25)
        guard !lines.isEmpty else { return nil }

        // Count numbered options like "1. ...", "❯ 2. ...".
        var maxOption = 0
        let re = try? NSRegularExpression(pattern: #"^[❯>\s]*([0-9]+)\.\s"#)
        for line in lines {
            let r = NSRange(line.startIndex..., in: line)
            if let m = re?.firstMatch(in: line, range: r), let g = Range(m.range(at: 1), in: line),
               let n = Int(line[g]) { maxOption = max(maxOption, n) }
        }
        if maxOption >= 2 {
            return ClaudePromptState(kind: .numberedChoice, optionCount: maxOption)
        }
        // Confirm-style prompt with no numbered list.
        let joined = lines.joined(separator: " ").lowercased()
        if joined.contains("enter to confirm") || joined.contains("(y/n)") || joined.contains("[y/n]") {
            return ClaudePromptState(kind: .confirm, optionCount: 0)
        }
        return nil
    }
}
