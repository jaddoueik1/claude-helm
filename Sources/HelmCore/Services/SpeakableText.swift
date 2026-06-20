// Sources/HelmCore/Services/SpeakableText.swift
import Foundation

/// Turns an assistant transcript line into text suitable for TTS.
public enum SpeakableText {
    public static func fromAssistantJSONLine(_ line: String) -> String? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              obj["type"] as? String == "assistant",
              let message = obj["message"] as? [String: Any]
        else { return nil }

        var texts: [String] = []
        if let content = message["content"] as? [[String: Any]] {
            for block in content where block["type"] as? String == "text" {
                if let t = block["text"] as? String { texts.append(t) }
            }
        } else if let content = message["content"] as? String {
            texts.append(content)
        }

        let joined = texts.joined(separator: " ")
        let speakable = stripCodeBlocks(joined).trimmingCharacters(in: .whitespacesAndNewlines)
        return speakable.isEmpty ? nil : speakable
    }

    /// Replaces ```fenced``` blocks with "(code block)" and collapses whitespace.
    static func stripCodeBlocks(_ s: String) -> String {
        var result = s
        if let re = try? NSRegularExpression(pattern: "```[\\s\\S]*?```", options: []) {
            let range = NSRange(result.startIndex..., in: result)
            result = re.stringByReplacingMatches(in: result, range: range, withTemplate: " (code block) ")
        }
        // Collapse newlines/multiple spaces to single spaces.
        result = result.replacingOccurrences(of: "\n", with: " ")
        while result.contains("  ") { result = result.replacingOccurrences(of: "  ", with: " ") }
        return result
    }
}
