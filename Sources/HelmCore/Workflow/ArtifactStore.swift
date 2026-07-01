import Foundation

/// Resolves a node's declared output globs to concrete files, and binds inputs.
public struct ArtifactStore {
    private let projectRoot: URL
    public init(projectRoot: URL) { self.projectRoot = projectRoot }

    /// For each `name -> glob`, find the newest matching file modified at or after
    /// `since`. Throws ``WorkflowError.validation`` if any output has no match.
    public func resolveOutputs(_ outputs: [String: String], since: Date) throws -> [String: String] {
        var result: [String: String] = [:]
        for (name, glob) in outputs {
            let matches = filesMatching(glob: glob)
                .compactMap { url -> (URL, Date)? in
                    guard let date = modificationDate(url), date >= since.addingTimeInterval(-0.001)
                    else { return nil }
                    return (url, date)
                }
                .sorted { $0.1 > $1.1 }
            guard let newest = matches.first?.0 else {
                throw WorkflowError.validation("no file matched output '\(name)' glob: \(glob)")
            }
            result[name] = newest.path
        }
        return result
    }

    /// Like ``resolveOutputs`` but never throws: returns only the outputs that
    /// currently have a match. Used once a step is confirmed complete by its sentinel,
    /// where a missing declared output is not fatal — just an unbound artifact.
    public func resolveAvailableOutputs(_ outputs: [String: String], since: Date) -> [String: String] {
        var result: [String: String] = [:]
        for (name, glob) in outputs {
            let newest = filesMatching(glob: glob)
                .compactMap { url -> (URL, Date)? in
                    guard let d = modificationDate(url), d >= since.addingTimeInterval(-0.001) else { return nil }
                    return (url, d)
                }
                .sorted { $0.1 > $1.1 }.first?.0
            if let newest { result[name] = newest.path }
        }
        return result
    }

    private func filesMatching(glob: String) -> [URL] {
        // Only the last path component may contain a `*` wildcard (sufficient for
        // the spec's `dir/dir/*-suffix.md` patterns).
        let full = (glob as NSString).isAbsolutePath
            ? URL(fileURLWithPath: glob)
            : projectRoot.appendingPathComponent(glob)
        let dir = full.deletingLastPathComponent()
        let pattern = full.lastPathComponent
        let fm = FileManager.default
        // Use the string-based API and reconstruct URLs from `dir` (rather than the
        // URL-based API, which resolves symlinks in the directory's path, e.g.
        // /var -> /private/var on macOS) so returned paths stay consistent with
        // paths built by callers from the same, unresolved `projectRoot`.
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return [] }
        return names.filter { matches(name: $0, pattern: pattern) }
            .map { dir.appendingPathComponent($0) }
    }

    private func matches(name: String, pattern: String) -> Bool {
        guard pattern.contains("*") else { return name == pattern }
        let parts = pattern.components(separatedBy: "*")
        var idx = name.startIndex
        for (i, part) in parts.enumerated() where !part.isEmpty {
            guard let range = name.range(of: part, range: idx..<name.endIndex) else { return false }
            if i == 0 && range.lowerBound != name.startIndex { return false }
            idx = range.upperBound
        }
        if let last = parts.last, !last.isEmpty { return name.hasSuffix(last) }
        return true
    }

    private func modificationDate(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }
}
