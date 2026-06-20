// Sources/HelmCore/Services/IntentGrammar.swift
import Foundation

/// Rule-based utterance → VoiceIntent. Deterministic; the Ollama parser maps onto
/// the same cases and uses this as its fallback.
public enum IntentGrammar {
    private static let numberWords: [String: Int] = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
        "six": 6, "seven": 7, "eight": 8, "nine": 9,
    ]

    public static func parse(_ raw: String) -> VoiceIntent {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !t.isEmpty else { return .none }
        // Strip a leading wake phrase.
        for prefix in ["hey helm", "helm", "ok helm"] where t.hasPrefix(prefix) {
            t = String(t.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        // Strip trailing punctuation.
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: ".!?,"))
        guard !t.isEmpty else { return .none }

        // Reading controls
        if t == "stop reading" || t == "be quiet" || t == "stop talking" { return .app(.stopReading) }
        if t == "read that again" || t == "repeat that" || t == "say that again" { return .app(.repeatLast) }

        // Navigation
        if t.contains("dashboard") { return .app(.openDashboard) }
        if t.contains("oscar") { return .app(.openOscar) }
        if t == "new session" || t == "start session" || t == "start a session" { return .app(.startSession) }
        if let name = match(t, prefixes: ["open project ", "go to project "]) { return .app(.openProject(name: name)) }
        if let name = match(t, prefixes: ["open space ", "go to space "]) { return .app(.openSpace(name: name)) }

        // New space
        if let name = match(t, regexes: [
            #"^(?:new|create)(?: a)? space (?:called |named )?(.+)$"#
        ]) { return .app(.newSpace(name: titlecasePreservingWords(name))) }

        // Add project (path expected)
        if let path = match(t, prefixes: ["add project at ", "add project ", "add a project ", "import project "]) {
            return .app(.addProject(path: restoreCase(in: raw, lowered: path)))
        }

        // Answers
        if ["yes", "yeah", "yep", "approve", "approved", "do it", "confirm", "ok", "okay"].contains(t) {
            return t == "confirm" ? .answer(.confirm) : .answer(.yes)
        }
        if ["no", "nope", "deny", "reject"].contains(t) { return .answer(.no) }
        if t == "cancel" || t == "escape" || t == "never mind" { return .answer(.cancel) }
        if t == "up" { return .answer(.up) }
        if t == "down" { return .answer(.down) }
        if let n = optionNumber(t) { return .answer(.option(n)) }

        // Explicit prompt
        if let p = match(t, prefixes: ["tell claude to ", "ask claude to ", "ask claude ", "tell claude "]) {
            return .prompt(restoreCase(in: raw, lowered: p))
        }

        // Default: dictate to Claude.
        return .prompt(raw.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: helpers

    private static func match(_ t: String, prefixes: [String]) -> String? {
        for p in prefixes where t.hasPrefix(p) {
            let rest = String(t.dropFirst(p.count)).trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty { return rest }
        }
        return nil
    }

    private static func match(_ t: String, regexes: [String]) -> String? {
        for pattern in regexes {
            guard let re = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(t.startIndex..., in: t)
            if let m = re.firstMatch(in: t, range: range), m.numberOfRanges > 1,
               let r = Range(m.range(at: 1), in: t) {
                return String(t[r]).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    private static func optionNumber(_ t: String) -> Int? {
        // "option 2", "number three", "choice 1"
        for kw in ["option ", "number ", "choice ", "select "] where t.hasPrefix(kw) {
            let rest = String(t.dropFirst(kw.count)).trimmingCharacters(in: .whitespaces)
            if let n = Int(rest) { return n }
            if let n = numberWords[rest] { return n }
        }
        return nil
    }

    /// Re-extract the matched tail from the ORIGINAL (cased) string so paths/prompts
    /// keep their capitalization.
    private static func restoreCase(in original: String, lowered tail: String) -> String {
        let orig = original.trimmingCharacters(in: .whitespacesAndNewlines)
        if orig.count >= tail.count {
            let suffix = String(orig.suffix(tail.count))
            if suffix.lowercased() == tail { return suffix }
        }
        return tail
    }

    private static func titlecasePreservingWords(_ s: String) -> String {
        // Restore typical space naming: keep words, capitalize first letters.
        s.split(separator: " ").map { w in
            w.prefix(1).uppercased() + w.dropFirst()
        }.joined(separator: " ")
    }
}
