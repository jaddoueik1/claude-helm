import Foundation

/// Computes the three directories `WorkflowResolver` searches, matching the
/// storage layout in the design spec:
///   global  → ~/Library/Application Support/Helm/workflows/
///   space   → ~/Library/Application Support/Helm/spaces/<id>/workflows/
///   project → <project>/.helm/workflows/
public struct WorkflowScopes: Sendable {
    public let globalDir: URL
    public let spaceDir: URL?
    public let projectDir: URL?

    public init(supportDir: URL, spaceID: UUID?, projectPath: String?) {
        self.globalDir = supportDir.appendingPathComponent("workflows", isDirectory: true)
        self.spaceDir = spaceID.map {
            supportDir.appendingPathComponent("spaces/\($0.uuidString)/workflows", isDirectory: true)
        }
        self.projectDir = projectPath.map {
            URL(fileURLWithPath: $0).appendingPathComponent(".helm/workflows", isDirectory: true)
        }
    }

    /// `~/Library/Application Support/Helm/` — mirrors `WorkspaceStore.defaultFileURL()`.
    public static func supportDir(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? home.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Helm", isDirectory: true)
    }
}
