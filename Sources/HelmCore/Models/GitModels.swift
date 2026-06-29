import Foundation

/// A single changed path reported by `git status`.
public struct GitFileChange: Identifiable, Sendable, Hashable, Codable {
    public var path: String
    /// Two-character porcelain status code, e.g. "M ", " M", "??", "A ".
    public var statusCode: String
    public var staged: Bool

    public var id: String { path }

    public init(path: String, statusCode: String, staged: Bool) {
        self.path = path
        self.statusCode = statusCode
        self.staged = staged
    }

    /// Human-readable status word for the dominant change.
    public var statusLabel: String {
        let code = statusCode.trimmingCharacters(in: .whitespaces)
        switch code {
        case "??": return "Untracked"
        case "M", "MM", "RM": return "Modified"
        case "A", "AM": return "Added"
        case "D": return "Deleted"
        case "R": return "Renamed"
        case "C": return "Copied"
        case "U", "UU": return "Conflict"
        default: return code.isEmpty ? "Changed" : code
        }
    }
}

/// Snapshot of a project's git state.
public struct GitStatus: Sendable, Codable {
    public var isRepository: Bool
    public var branch: String?
    public var ahead: Int
    public var behind: Int
    public var changes: [GitFileChange]

    public init(isRepository: Bool, branch: String? = nil, ahead: Int = 0, behind: Int = 0, changes: [GitFileChange] = []) {
        self.isRepository = isRepository
        self.branch = branch
        self.ahead = ahead
        self.behind = behind
        self.changes = changes
    }

    public static let notARepository = GitStatus(isRepository: false)

    public var changeCount: Int { changes.count }

    /// Changes that are staged (in the index).
    public var stagedChanges: [GitFileChange] { changes.filter(\.staged) }
    /// Changes that are not staged (working-tree modifications + untracked).
    public var unstagedChanges: [GitFileChange] { changes.filter { !$0.staged } }
    /// Whether anything is staged — gates whether a commit is possible.
    public var hasStagedChanges: Bool { changes.contains(where: \.staged) }
}

/// Result of a git mutation (stage, commit, push, …). The uniform return type.
public struct GitOpResult: Sendable, Equatable, Codable {
    public var ok: Bool
    public var stdout: String
    public var stderr: String
    public init(ok: Bool, stdout: String = "", stderr: String = "") {
        self.ok = ok; self.stdout = stdout; self.stderr = stderr
    }
}

/// One commit from `git log`.
public struct GitCommit: Identifiable, Sendable, Hashable, Codable {
    public var sha: String
    public var shortSha: String
    public var author: String
    public var date: String
    public var subject: String
    public var id: String { sha }
    public init(sha: String, shortSha: String, author: String, date: String, subject: String) {
        self.sha = sha; self.shortSha = shortSha; self.author = author; self.date = date; self.subject = subject
    }
}

/// One branch from `git branch`.
public struct GitBranch: Identifiable, Sendable, Hashable, Codable {
    public var name: String
    public var isCurrent: Bool
    public var id: String { name }
    public init(name: String, isCurrent: Bool) { self.name = name; self.isCurrent = isCurrent }
}

/// One stash entry from `git stash list`.
public struct GitStash: Identifiable, Sendable, Hashable, Codable {
    public var index: Int
    public var message: String
    public var id: Int { index }
    public init(index: Int, message: String) { self.index = index; self.message = message }
}

/// JSON encoding for the git wire contract shared by the macOS and Windows PWAs.
public enum GitJSON {
    /// Encodes a git model with snake_case keys (`status_code`, `is_current`,
    /// `short_sha`, `is_repository`), matching the Rust backend's serde output so
    /// one PWA frontend can read responses from either server.
    public static func encode<T: Encodable>(_ value: T) -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return (try? encoder.encode(value)) ?? Data("null".utf8)
    }
}

/// Argument validation guarding against argv flag-smuggling into git.
public enum GitArg {
    /// Rejects empty values, a leading "-" (would be parsed as a git flag), and
    /// (for paths) absolute paths and parent-directory traversal.
    public static func isSafe(_ value: String, isPath: Bool = false) -> Bool {
        guard !value.isEmpty, !value.hasPrefix("-") else { return false }
        if isPath {
            if value.hasPrefix("/") { return false }
            if value.split(separator: "/").contains("..") { return false }
        }
        return true
    }
}
