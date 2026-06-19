import Foundation

/// A single changed path reported by `git status`.
public struct GitFileChange: Identifiable, Sendable, Hashable {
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
public struct GitStatus: Sendable {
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
}
