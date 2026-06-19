import Foundation

/// One renderable block inside a transcript message.
public enum ContentBlock: Sendable, Hashable, Identifiable {
    case text(String)
    case thinking(String)
    case toolUse(id: String, name: String, input: String)
    case toolResult(toolUseID: String, text: String, isError: Bool)

    public var id: String {
        switch self {
        case .text(let t): return "text:\(t.hashValue)"
        case .thinking(let t): return "thinking:\(t.hashValue)"
        case .toolUse(let id, _, _): return "tooluse:\(id)"
        case .toolResult(let id, let t, _): return "toolresult:\(id):\(t.hashValue)"
        }
    }
}

/// One line of a transcript, normalized into something the UI can render.
public struct TranscriptEvent: Identifiable, Sendable, Hashable {
    public enum Kind: String, Sendable {
        case user, assistant, summary, system, other
    }

    public var id: String
    public var kind: Kind
    public var timestamp: Date?
    public var blocks: [ContentBlock]
    /// The raw `type` string from the JSONL line (for diagnostics / unknown kinds).
    public var rawType: String

    public init(id: String, kind: Kind, timestamp: Date?, blocks: [ContentBlock], rawType: String) {
        self.id = id
        self.kind = kind
        self.timestamp = timestamp
        self.blocks = blocks
        self.rawType = rawType
    }

    /// Concatenated plain text of all text blocks (for previews/search).
    public var plainText: String {
        blocks.compactMap {
            if case .text(let t) = $0 { return t }
            return nil
        }.joined(separator: "\n")
    }
}

/// Lightweight metadata about a single session transcript file, used by the
/// dashboard and the history list without loading the whole conversation.
public struct TranscriptSession: Identifiable, Sendable, Hashable {
    /// Session UUID (the transcript file name without the `.jsonl` extension).
    public var id: String
    public var fileURL: URL
    public var title: String?
    public var firstPrompt: String?
    public var cwd: String?
    public var gitBranch: String?
    public var model: String?
    public var messageCount: Int
    public var startedAt: Date?
    public var lastActivity: Date?

    public init(
        id: String,
        fileURL: URL,
        title: String? = nil,
        firstPrompt: String? = nil,
        cwd: String? = nil,
        gitBranch: String? = nil,
        model: String? = nil,
        messageCount: Int = 0,
        startedAt: Date? = nil,
        lastActivity: Date? = nil
    ) {
        self.id = id
        self.fileURL = fileURL
        self.title = title
        self.firstPrompt = firstPrompt
        self.cwd = cwd
        self.gitBranch = gitBranch
        self.model = model
        self.messageCount = messageCount
        self.startedAt = startedAt
        self.lastActivity = lastActivity
    }

    /// Best human-facing label for the session.
    public var displayTitle: String {
        if let t = title, !t.isEmpty { return t }
        if let p = firstPrompt, !p.isEmpty {
            return String(p.prefix(80))
        }
        return String(id.prefix(8))
    }
}
