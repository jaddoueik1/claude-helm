import Foundation

/// Token usage for a session, aggregated from the transcript's per-message
/// `usage` fields — the data behind Claude Code's `/usage`.
public struct UsageSummary: Sendable, Equatable {
    public var turns: Int
    public var inputTokens: Int
    public var outputTokens: Int
    public var cacheCreationTokens: Int
    public var cacheReadTokens: Int
    public var models: [String]
    /// Approximate context size of the most recent turn (input + cache read + cache creation).
    public var lastContextTokens: Int

    public init(
        turns: Int = 0,
        inputTokens: Int = 0,
        outputTokens: Int = 0,
        cacheCreationTokens: Int = 0,
        cacheReadTokens: Int = 0,
        models: [String] = [],
        lastContextTokens: Int = 0
    ) {
        self.turns = turns
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheCreationTokens = cacheCreationTokens
        self.cacheReadTokens = cacheReadTokens
        self.models = models
        self.lastContextTokens = lastContextTokens
    }

    public static let empty = UsageSummary()

    /// Tokens billed as output (new generation).
    public var generatedTokens: Int { outputTokens }

    /// All tokens that flowed through the API for this session.
    public var totalTokens: Int {
        inputTokens + outputTokens + cacheCreationTokens + cacheReadTokens
    }

    public var isEmpty: Bool { turns == 0 && totalTokens == 0 }
}
