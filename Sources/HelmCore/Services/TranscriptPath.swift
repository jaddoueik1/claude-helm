import Foundation

/// Maps a project's working directory to the folder where Claude Code stores
/// its session transcripts.
///
/// Claude Code encodes the absolute project path by replacing every `/` with
/// `-` and places the JSONL transcripts under `~/.claude/projects/<encoded>/`.
public enum TranscriptPath {
    /// The root `~/.claude/projects` directory.
    public static func projectsRoot(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent(".claude/projects", isDirectory: true)
    }

    /// Encodes an absolute filesystem path the way Claude Code names its
    /// per-project transcript folder.
    ///
    /// The encoding is a literal `/` → `-` substitution over the absolute path,
    /// including the leading slash (so `/Users/foo` becomes `-Users-foo`).
    public static func encode(path: String) -> String {
        path.replacingOccurrences(of: "/", with: "-")
    }

    /// The transcript folder for a given project directory.
    public static func transcriptDirectory(
        forProjectPath projectPath: String,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        let standardized = URL(fileURLWithPath: projectPath).standardizedFileURL.path
        return projectsRoot(home: home).appendingPathComponent(encode(path: standardized), isDirectory: true)
    }
}
