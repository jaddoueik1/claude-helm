import Foundation

/// The slice of a Claude Code hook payload Helm cares about. Claude reports the
/// authoritative session id and transcript path for a session via hooks, which
/// is more reliable than guessing the transcript filename from `--session-id`.
public struct HookInfo: Codable, Sendable {
    public var sessionID: String
    public var transcriptPath: String
    public var cwd: String

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case transcriptPath = "transcript_path"
        case cwd
    }

    public init(sessionID: String, transcriptPath: String, cwd: String) {
        self.sessionID = sessionID
        self.transcriptPath = transcriptPath
        self.cwd = cwd
    }
}
