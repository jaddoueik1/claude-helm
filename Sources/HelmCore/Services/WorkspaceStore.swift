import Foundation
import Observation

/// Loads and persists the spaces/projects document, and exposes mutation helpers.
///
/// Persistence target defaults to
/// `~/Library/Application Support/Helm/workspace.json`. The store is observable
/// so SwiftUI views update when spaces or projects change. All mutations are
/// followed by an immediate save.
@MainActor
@Observable
public final class WorkspaceStore {
    public private(set) var spaces: [Space] = []

    private let fileURL: URL

    /// - Parameter fileURL: where to persist. Defaults to Application Support.
    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? WorkspaceStore.defaultFileURL()
        load()
    }

    public static func defaultFileURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Helm/workspace.json")
    }

    // MARK: - Persistence

    public func load() {
        guard let data = try? Data(contentsOf: fileURL) else {
            spaces = []
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let doc = try? decoder.decode(WorkspaceDocument.self, from: data) {
            spaces = doc.spaces
        } else {
            spaces = []
        }
    }

    public func save() {
        let doc = WorkspaceDocument(spaces: spaces)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(doc) else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: fileURL, options: .atomic)
    }

    // MARK: - Space mutations

    @discardableResult
    public func addSpace(name: String, symbol: String = "folder") -> Space {
        let space = Space(name: name, symbol: symbol)
        spaces.append(space)
        save()
        return space
    }

    public func renameSpace(id: Space.ID, to name: String) {
        guard let idx = spaces.firstIndex(where: { $0.id == id }) else { return }
        spaces[idx].name = name
        save()
    }

    public func updateSpace(id: Space.ID, name: String, description: String?) {
        guard let idx = spaces.firstIndex(where: { $0.id == id }) else { return }
        let trimmedDescription = description?.trimmingCharacters(in: .whitespacesAndNewlines)
        spaces[idx].name = name.trimmingCharacters(in: .whitespaces)
        spaces[idx].description = (trimmedDescription?.isEmpty ?? true) ? nil : trimmedDescription
        save()
    }

    public func setSymbol(_ symbol: String, forSpace id: Space.ID) {
        guard let idx = spaces.firstIndex(where: { $0.id == id }) else { return }
        spaces[idx].symbol = symbol
        save()
    }

    public func removeSpace(id: Space.ID) {
        spaces.removeAll { $0.id == id }
        save()
    }

    public func moveSpaces(fromOffsets: IndexSet, toOffset: Int) {
        let moving = fromOffsets.sorted().map { spaces[$0] }
        for index in fromOffsets.sorted(by: >) {
            spaces.remove(at: index)
        }
        let insertionIndex = toOffset - fromOffsets.filter { $0 < toOffset }.count
        spaces.insert(contentsOf: moving, at: min(max(insertionIndex, 0), spaces.count))
        save()
    }

    // MARK: - Project mutations

    /// Adds a project directory to a space. The display name defaults to the
    /// directory's last path component. Refuses exact-path duplicates within the
    /// same space.
    @discardableResult
    public func addProject(path: String, toSpace spaceID: Space.ID, name: String? = nil) -> Project? {
        guard let idx = spaces.firstIndex(where: { $0.id == spaceID }) else { return nil }
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        if spaces[idx].projects.contains(where: { $0.path == standardized }) { return nil }
        var project = Project(
            name: name ?? URL(fileURLWithPath: standardized).lastPathComponent,
            path: standardized
        )
        project.detectedPlatforms = PlatformDetectionService.detect(at: standardized)
        project.platformDetectedAt = Date()
        spaces[idx].projects.append(project)
        save()
        return project
    }

    public func removeProject(id: Project.ID) {
        for i in spaces.indices {
            spaces[i].projects.removeAll { $0.id == id }
        }
        save()
    }

    public func renameProject(id: Project.ID, to name: String) {
        for i in spaces.indices {
            if let j = spaces[i].projects.firstIndex(where: { $0.id == id }) {
                spaces[i].projects[j].name = name
                save()
                return
            }
        }
    }

    public func updateProject(id: Project.ID, name: String, description: String?) {
        for i in spaces.indices {
            if let j = spaces[i].projects.firstIndex(where: { $0.id == id }) {
                let trimmedDescription = description?.trimmingCharacters(in: .whitespacesAndNewlines)
                spaces[i].projects[j].name = name.trimmingCharacters(in: .whitespaces)
                spaces[i].projects[j].description = (trimmedDescription?.isEmpty ?? true) ? nil : trimmedDescription
                save()
                return
            }
        }
    }

    /// Updates the on-disk path of a project (used when relocating a moved dir).
    public func updateProjectPath(id: Project.ID, to path: String) {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        for i in spaces.indices {
            if let j = spaces[i].projects.firstIndex(where: { $0.id == id }) {
                spaces[i].projects[j].path = standardized
                save()
                return
            }
        }
    }

    /// Re-runs platform detection for one project (manual rescan, e.g. after the user adds
    /// Android/iOS marker files following the initial add). A no-op if the directory is
    /// currently missing (e.g. an unmounted drive) — leaves the prior result untouched rather
    /// than overwriting it with an empty scan.
    public func rescanPlatform(id: Project.ID) {
        for i in spaces.indices {
            if let j = spaces[i].projects.firstIndex(where: { $0.id == id }) {
                guard spaces[i].projects[j].exists else { return }
                spaces[i].projects[j].detectedPlatforms = PlatformDetectionService.detect(at: spaces[i].projects[j].path)
                spaces[i].projects[j].platformDetectedAt = Date()
                save()
                return
            }
        }
    }

    /// Runs platform detection for any project that has never been scanned
    /// (`detectedPlatforms == nil` — persisted before this feature existed) and whose directory
    /// currently exists (a missing directory is left `nil` so a later launch can retry once it
    /// reappears). Call once at startup. Cheap (filesystem checks only), so this runs
    /// synchronously.
    public func backfillPlatformDetection() {
        var changed = false
        for i in spaces.indices {
            for j in spaces[i].projects.indices {
                guard spaces[i].projects[j].detectedPlatforms == nil, spaces[i].projects[j].exists else { continue }
                spaces[i].projects[j].detectedPlatforms = PlatformDetectionService.detect(at: spaces[i].projects[j].path)
                spaces[i].projects[j].platformDetectedAt = Date()
                changed = true
            }
        }
        if changed { save() }
    }

    // MARK: - Lookup

    public func project(withID id: Project.ID) -> Project? {
        for space in spaces {
            if let p = space.projects.first(where: { $0.id == id }) { return p }
        }
        return nil
    }

    public var allProjects: [Project] {
        spaces.flatMap { $0.projects }
    }
}
