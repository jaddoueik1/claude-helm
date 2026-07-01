import Foundation

/// Discovers and reads a project's superpowers specs/plans.
public enum SuperpowersService {
    static let specsRel = "docs/superpowers/specs"
    static let plansRel = "docs/superpowers/plans"

    /// Sort a group: date descending, dated before undated, then title ascending.
    public static func sorted(_ docs: [SuperDoc]) -> [SuperDoc] {
        docs.sorted { a, b in
            switch (a.date, b.date) {
            case let (x?, y?):
                if x != y { return x > y }
                return a.title.lowercased() < b.title.lowercased()
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return a.title.lowercased() < b.title.lowercased()
            }
        }
    }

    /// List a project's specs and plans. Never throws; a missing folder yields `available: false`.
    public static func list(projectPath: String) async -> SuperpowersListing {
        let specs = await docs(projectPath: projectPath, dirRel: specsRel, kind: .spec)
        let plans = await docs(projectPath: projectPath, dirRel: plansRel, kind: .plan)
        return SuperpowersListing(available: !specs.isEmpty || !plans.isEmpty, specs: specs, plans: plans)
    }

    private static func docs(projectPath: String, dirRel: String, kind: SuperDoc.Kind) async -> [SuperDoc] {
        let entries = await FileService.listDir(root: projectPath, rel: dirRel)
        var out: [SuperDoc] = []
        for e in entries where !e.isDir && e.name.lowercased().hasSuffix(".md") {
            out.append(SuperDoc.make(kind: kind, fileName: e.name, dirRelPath: dirRel,
                                     sizeBytes: fileSize(projectPath: projectPath, rel: "\(dirRel)/\(e.name)")))
        }
        return sorted(out)
    }

    private static func fileSize(projectPath: String, rel: String) -> Int {
        guard let joined = FileService.resolveInRoot(root: projectPath, rel: rel),
              let attrs = try? FileManager.default.attributesOfItem(atPath: joined) else { return 0 }
        return (attrs[.size] as? Int) ?? 0
    }

    /// Read a doc's UTF-8 contents. The `relPath` must stay inside `docs/superpowers/` and end in `.md`.
    public static func read(projectPath: String, relPath: String) async -> Result<String, SuperpowersError> {
        guard relPath.hasSuffix(".md"),
              relPath.hasPrefix("docs/superpowers/"),
              !relPath.contains("..") else { return .failure(.invalidPath) }

        let res = await FileService.read(root: projectPath, rel: relPath)
        if res.ok { return .success(res.content) }
        if res.tooLarge { return .failure(.tooLarge) }
        return .failure(.unreadable)
    }
}
