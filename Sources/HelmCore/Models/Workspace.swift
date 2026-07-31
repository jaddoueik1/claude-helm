import Foundation

/// A mobile platform a project targets, detected from filesystem markers.
public enum ProjectPlatform: String, Codable, Sendable, CaseIterable, Hashable {
    case android
    case ios

    public var displayName: String {
        switch self {
        case .android: return "Android"
        case .ios: return "iOS"
        }
    }

    /// SF Symbol shown next to the platform badge. SF Symbols has no Apple-authored Android
    /// mark, so Android uses a neutral generic-phone glyph rather than a brand mark.
    public var symbolName: String {
        switch self {
        case .android: return "candybarphone"
        case .ios: return "apple.logo"
        }
    }
}

/// A project is a single directory the user manages. It belongs to exactly one
/// ``Space`` and is where Claude Code sessions are launched.
public struct Project: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    /// Display name. Defaults to the directory's last path component.
    public var name: String
    /// Absolute path to the project directory.
    public var path: String
    public var addedAt: Date
    /// Optional free-form notes, set via the Edit dialog. `nil` when unset.
    public var description: String? = nil
    /// Detected mobile platform(s), or `nil` if never scanned (e.g. a project persisted before
    /// this feature existed). An empty set means "scanned, no Android/iOS markers found".
    public var detectedPlatforms: Set<ProjectPlatform>? = nil
    /// When `detectedPlatforms` was last computed.
    public var platformDetectedAt: Date? = nil

    public init(id: UUID = UUID(), name: String, path: String, addedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.path = path
        self.addedAt = addedAt
    }

    /// Whether the directory currently exists on disk.
    public var exists: Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    /// The folder where Claude Code stores this project's session transcripts.
    public var transcriptDirectory: URL {
        TranscriptPath.transcriptDirectory(forProjectPath: path)
    }
}

/// A named group of projects (e.g. "Freelance", "Personal"). Spaces are the
/// top-level organizing unit in the sidebar.
public struct Space: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    /// SF Symbol name shown next to the space in the sidebar.
    public var symbol: String
    public var projects: [Project]
    /// Optional free-form notes, set via the Edit dialog. `nil` when unset.
    public var description: String? = nil

    public init(id: UUID = UUID(), name: String, symbol: String = "folder", projects: [Project] = []) {
        self.id = id
        self.name = name
        self.symbol = symbol
        self.projects = projects
    }
}

/// Root document persisted to disk. Versioned so the schema can evolve.
public struct WorkspaceDocument: Codable, Sendable {
    public var version: Int
    public var spaces: [Space]

    public init(version: Int = 1, spaces: [Space] = []) {
        self.version = version
        self.spaces = spaces
    }
}
