import Foundation

/// Decides whether a node's session has emitted its completion sentinel. A seam so
/// ``WorkflowManager`` stays testable without real transcript files.
public protocol CompletionProbe: Sendable {
    func sawCompletion(sessionID: String, token: String, projectRoot: URL) -> Bool
}

/// Real probe: the model was asked to print the sentinel as its final line. Match it
/// only inside an ASSISTANT message — the instruction (hence the sentinel text) is
/// echoed in the user prompt recorded in the transcript, so a whole-file scan would
/// match the prompt on turn one and complete every node prematurely.
public struct TranscriptCompletionProbe: CompletionProbe {
    private let home: URL
    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) { self.home = home }

    public func sawCompletion(sessionID: String, token: String, projectRoot: URL) -> Bool {
        let file = TranscriptPath.transcriptDirectory(forProjectPath: projectRoot.path, home: home)
            .appendingPathComponent("\(sessionID).jsonl")
        let needle = WorkflowSentinel.line(token: token)
        return TranscriptParser.parseEvents(fileURL: file)
            .contains { $0.kind == .assistant && $0.plainText.contains(needle) }
    }
}
