import Foundation

public enum WorkflowScope: String, Sendable, Comparable {
    case global, space, project
    private var rank: Int { switch self { case .global: 0; case .space: 1; case .project: 2 } }
    public static func < (l: WorkflowScope, r: WorkflowScope) -> Bool { l.rank < r.rank }
}

/// A located workflow file and the scope it came from.
public struct WorkflowLocation: Sendable, Equatable {
    public var name: String
    public var scope: WorkflowScope
    public var url: URL
}

/// Finds workflow YAML files across the three scopes and applies
/// precedence: project › space › global.
public struct WorkflowResolver {
    private let dirs: [(WorkflowScope, URL)]

    public init(globalDir: URL?, spaceDir: URL?, projectDir: URL?) {
        var d: [(WorkflowScope, URL)] = []
        if let g = globalDir { d.append((.global, g)) }
        if let s = spaceDir { d.append((.space, s)) }
        if let p = projectDir { d.append((.project, p)) }
        self.dirs = d
    }

    /// All available workflows, most-specific scope winning on name collisions.
    public func list() -> [WorkflowLocation] {
        var byName: [String: WorkflowLocation] = [:]
        for (scope, dir) in dirs {
            for url in yamlFiles(in: dir) {
                let name = url.deletingPathExtension().lastPathComponent
                if let existing = byName[name], existing.scope >= scope { continue }
                byName[name] = WorkflowLocation(name: name, scope: scope, url: url)
            }
        }
        return byName.values.sorted { $0.name < $1.name }
    }

    public func locate(name: String) -> WorkflowLocation? {
        list().first { $0.name == name }
    }

    private func yamlFiles(in dir: URL) -> [URL] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return []
        }
        return items.filter { $0.pathExtension == "yaml" || $0.pathExtension == "yml" }
    }
}
