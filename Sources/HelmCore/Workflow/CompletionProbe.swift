import Foundation

/// Decides whether a node's session has emitted its completion sentinel. A seam so
/// ``WorkflowManager`` stays testable without real transcript files.
public protocol CompletionProbe: Sendable {
    func sawCompletion(sessionID: String, token: String, projectRoot: URL) -> Bool
}

/// Real probe: the sentinel line the model was asked to print (`Task completed,
/// uuid: <token>`) appears verbatim in the session's JSONL transcript, so a
/// substring scan of that file suffices.
public struct TranscriptCompletionProbe: CompletionProbe {
    public init() {}
    public func sawCompletion(sessionID: String, token: String, projectRoot: URL) -> Bool {
        let file = TranscriptPath.transcriptDirectory(forProjectPath: projectRoot.path)
            .appendingPathComponent("\(sessionID).jsonl")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return false }
        return text.contains("Task completed, uuid: \(token)")
    }
}
