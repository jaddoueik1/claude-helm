import Foundation

/// Sums token usage across a set of workflow sessions by parsing each session's transcript via the
/// existing `TranscriptParser.usageSummary`. Pure: the caller supplies a `sessionID -> transcript URL`
/// resolver (app-layer, since transcript paths depend on the project).
public enum WorkflowBudgetUsage {
    /// Total tokens across `sessionIDs`. A missing/empty transcript contributes 0.
    public static func subtreeTokens(sessionIDs: [String], transcriptURL: (String) -> URL) -> Int {
        sessionIDs.reduce(0) { sum, sid in
            sum + TranscriptParser.usageSummary(fileURL: transcriptURL(sid)).totalTokens
        }
    }
}
