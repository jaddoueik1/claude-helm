import Foundation

/// Parses Claude Code session transcripts (JSONL) into renderable events and
/// lightweight session summaries.
///
/// The parser is deliberately tolerant: it reads each line as loose JSON via
/// `JSONSerialization` and pulls out the fields it understands, ignoring unknown
/// keys and skipping malformed or partial trailing lines (which happen while an
/// active session is still being written).
public enum TranscriptParser {

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoFormatterNoFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func parseDate(_ string: String?) -> Date? {
        guard let string else { return nil }
        return isoFormatter.date(from: string) ?? isoFormatterNoFraction.date(from: string)
    }

    // MARK: - Full event parsing

    public static func parseEvents(jsonl: String) -> [TranscriptEvent] {
        var events: [TranscriptEvent] = []
        events.reserveCapacity(256)
        var lineNumber = 0
        jsonl.enumerateLines { line, _ in
            lineNumber += 1
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            guard let data = trimmed.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { return } // skip malformed / partial line
            if let event = event(from: obj, fallbackID: "line-\(lineNumber)") {
                events.append(event)
            }
        }
        return events
    }

    public static func parseEvents(fileURL: URL) -> [TranscriptEvent] {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return [] }
        return parseEvents(jsonl: text)
    }

    /// Builds a single event from a decoded JSONL object. Returns `nil` for line
    /// types that have nothing to render (snapshots, queue ops, titles, etc.).
    private static func event(from obj: [String: Any], fallbackID: String) -> TranscriptEvent? {
        let rawType = obj["type"] as? String ?? "unknown"
        let timestamp = parseDate(obj["timestamp"] as? String)
        let uuid = (obj["uuid"] as? String) ?? (obj["messageId"] as? String) ?? fallbackID

        switch rawType {
        case "user", "assistant":
            let kind: TranscriptEvent.Kind = (rawType == "user") ? .user : .assistant
            let blocks = messageBlocks(obj["message"])
            guard !blocks.isEmpty else { return nil }
            return TranscriptEvent(id: uuid, kind: kind, timestamp: timestamp, blocks: blocks, rawType: rawType)

        case "summary":
            guard let summary = obj["summary"] as? String, !summary.isEmpty else { return nil }
            return TranscriptEvent(id: uuid, kind: .summary, timestamp: timestamp,
                                   blocks: [.text(summary)], rawType: rawType)

        case "system":
            let text = (obj["content"] as? String) ?? ""
            guard !text.isEmpty else { return nil }
            return TranscriptEvent(id: uuid, kind: .system, timestamp: timestamp,
                                   blocks: [.text(text)], rawType: rawType)

        default:
            return nil
        }
    }

    /// Extracts content blocks from a `message` field, which is either a string
    /// prompt or `{ role, content }` where content is a string or block array.
    private static func messageBlocks(_ messageField: Any?) -> [ContentBlock] {
        guard let message = messageField as? [String: Any] else {
            if let str = messageField as? String, !str.isEmpty { return [.text(str)] }
            return []
        }
        let content = message["content"]
        if let str = content as? String {
            return str.isEmpty ? [] : [.text(str)]
        }
        guard let array = content as? [[String: Any]] else { return [] }
        return array.compactMap(contentBlock(from:))
    }

    private static func contentBlock(from block: [String: Any]) -> ContentBlock? {
        switch block["type"] as? String {
        case "text":
            let text = block["text"] as? String ?? ""
            return text.isEmpty ? nil : .text(text)
        case "thinking":
            let text = block["thinking"] as? String ?? ""
            return text.isEmpty ? nil : .thinking(text)
        case "tool_use":
            let id = block["id"] as? String ?? ""
            let name = block["name"] as? String ?? "tool"
            return .toolUse(id: id, name: name, input: prettyJSON(block["input"]))
        case "tool_result":
            let id = block["tool_use_id"] as? String ?? ""
            let isError = (block["is_error"] as? Bool) ?? false
            return .toolResult(toolUseID: id, text: toolResultText(block["content"]), isError: isError)
        default:
            return nil
        }
    }

    /// Tool result content is a string, or an array of `{type:"text", text:...}`.
    private static func toolResultText(_ content: Any?) -> String {
        if let str = content as? String { return str }
        if let array = content as? [[String: Any]] {
            return array.compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
        return ""
    }

    private static func prettyJSON(_ value: Any?) -> String {
        guard let value else { return "" }
        if let str = value as? String { return str }
        if JSONSerialization.isValidJSONObject(value),
           let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]),
           let str = String(data: data, encoding: .utf8) {
            return str
        }
        return String(describing: value)
    }

    // MARK: - Lightweight summary

    /// Scans a transcript file and returns metadata without keeping the full
    /// event list around. Returns `nil` if the file can't be read.
    public static func summarize(fileURL: URL) -> TranscriptSession? {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return nil }
        let id = fileURL.deletingPathExtension().lastPathComponent

        var title: String?
        var firstPrompt: String?
        var cwd: String?
        var gitBranch: String?
        var model: String?
        var messageCount = 0
        var startedAt: Date?
        var lastActivity: Date?

        text.enumerateLines { line, _ in
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let data = trimmed.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { return }

            if let ts = parseDate(obj["timestamp"] as? String) {
                if startedAt == nil { startedAt = ts }
                lastActivity = ts
            }
            if cwd == nil { cwd = obj["cwd"] as? String }
            if gitBranch == nil { gitBranch = obj["gitBranch"] as? String }

            switch obj["type"] as? String {
            case "ai-title":
                if let t = obj["aiTitle"] as? String { title = t }
            case "user":
                messageCount += 1
                if firstPrompt == nil {
                    let blocks = messageBlocks(obj["message"])
                    let text = blocks.compactMap { if case .text(let t) = $0 { return t } else { return nil } }
                        .joined(separator: " ")
                    if !text.isEmpty { firstPrompt = text }
                }
            case "assistant":
                messageCount += 1
                if model == nil, let msg = obj["message"] as? [String: Any] {
                    model = msg["model"] as? String
                }
            default:
                break
            }
        }

        return TranscriptSession(
            id: id, fileURL: fileURL, title: title, firstPrompt: firstPrompt,
            cwd: cwd, gitBranch: gitBranch, model: model, messageCount: messageCount,
            startedAt: startedAt, lastActivity: lastActivity
        )
    }

    // MARK: - Usage (the data behind `/usage`)

    private static func asInt(_ value: Any?) -> Int {
        if let i = value as? Int { return i }
        if let d = value as? Double { return Int(d) }
        if let n = value as? NSNumber { return n.intValue }
        return 0
    }

    /// Aggregates token usage from a transcript's per-assistant-message `usage`.
    public static func usageSummary(jsonl: String) -> UsageSummary {
        var summary = UsageSummary()
        var models: [String] = []
        jsonl.enumerateLines { line, _ in
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let data = trimmed.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  obj["type"] as? String == "assistant",
                  let message = obj["message"] as? [String: Any]
            else { return }

            guard let usage = message["usage"] as? [String: Any] else { return }
            let input = asInt(usage["input_tokens"])
            let output = asInt(usage["output_tokens"])
            let cacheCreate = asInt(usage["cache_creation_input_tokens"])
            let cacheRead = asInt(usage["cache_read_input_tokens"])

            summary.turns += 1
            summary.inputTokens += input
            summary.outputTokens += output
            summary.cacheCreationTokens += cacheCreate
            summary.cacheReadTokens += cacheRead
            summary.lastContextTokens = input + cacheRead + cacheCreate

            if let model = message["model"] as? String, !models.contains(model) {
                models.append(model)
            }
        }
        summary.models = models
        return summary
    }

    public static func usageSummary(fileURL: URL) -> UsageSummary {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return .empty }
        return usageSummary(jsonl: text)
    }

    /// The most-recently-modified `.jsonl` in a directory. Used to find the
    /// active session's transcript robustly, even if its filename doesn't match
    /// the session id we requested.
    public static func mostRecentTranscriptURL(inDirectory directory: URL) -> URL? {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return nil }
        return entries
            .filter { $0.pathExtension == "jsonl" }
            .max { lhs, rhs in
                let l = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                let r = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                return l < r
            }
    }

    /// Summarizes every transcript in a directory, newest activity first.
    public static func summarizeDirectory(_ directory: URL) -> [TranscriptSession] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else {
            return []
        }
        let sessions = entries
            .filter { $0.pathExtension == "jsonl" }
            .compactMap { summarize(fileURL: $0) }
        return sessions.sorted { ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast) }
    }
}
