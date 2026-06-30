import Foundation

public enum FileService {
    public static let maxFileBytes: Int = 2 * 1024 * 1024

    /// Lexical join + containment (reject absolute, drive letter, `..`). Mirrors the Rust `resolve_in_root`.
    public static func resolveInRoot(root: String, rel: String) -> String? {
        if rel.contains(":") { return nil }
        if rel.hasPrefix("/") || rel.hasPrefix("\\") { return nil } // absolute — API is project-relative only
        if rel.contains("\u{0}") { return nil }
        let base = String(root.reversed().drop(while: { $0 == "/" }).reversed())
        var parts: [String] = []
        for seg in rel.split(whereSeparator: { $0 == "/" || $0 == "\\" }) {
            switch seg {
            case "", ".": continue
            case "..": return nil
            default: parts.append(String(seg))
            }
        }
        if parts.isEmpty { return base }
        return base + "/" + parts.joined(separator: "/")
    }

    /// Symlink-escape guard: the deepest existing ancestor of `joined`, with symlinks resolved,
    /// must remain inside the symlink-resolved `root`.
    private static func canonicalContained(root: String, joined: String) -> Bool {
        let fm = FileManager.default
        let rootResolved = URL(fileURLWithPath: root).resolvingSymlinksInPath().path
        var p = URL(fileURLWithPath: joined)
        while !fm.fileExists(atPath: p.path) {
            let parent = p.deletingLastPathComponent()
            if parent.path == p.path { return false }
            p = parent
        }
        let resolved = p.resolvingSymlinksInPath().path
        return resolved == rootResolved || resolved.hasPrefix(rootResolved + "/")
    }

    private static func opErr(_ m: String) -> FileOpResult { FileOpResult(ok: false, stderr: m) }
    private static func readErr(_ m: String) -> FileReadResult { FileReadResult(ok: false, stderr: m) }

    private static func mtime(_ path: String) -> Int {
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let date = (attrs?[.modificationDate] as? Date) ?? Date(timeIntervalSince1970: 0)
        return Int(date.timeIntervalSince1970)
    }

    private static func sync<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async { cont.resume(returning: work()) }
        }
    }

    public static func listDir(root: String, rel: String) async -> [FileEntry] {
        await sync {
            guard let joined = resolveInRoot(root: root, rel: rel), canonicalContained(root: root, joined: joined) else { return [] }
            let relPrefix = rel.trimmingCharacters(in: CharacterSet(charactersIn: "/\\"))
            let fm = FileManager.default
            guard let names = try? fm.contentsOfDirectory(atPath: joined) else { return [] }
            var out: [FileEntry] = []
            for name in names {
                var isDir: ObjCBool = false
                _ = fm.fileExists(atPath: "\(joined)/\(name)", isDirectory: &isDir)
                let path = relPrefix.isEmpty ? name : "\(relPrefix)/\(name)"
                out.append(FileEntry(name: name, path: path, isDir: isDir.boolValue))
            }
            out.sort { a, b in a.isDir == b.isDir ? a.name.lowercased() < b.name.lowercased() : a.isDir && !b.isDir }
            return out
        }
    }

    public static func read(root: String, rel: String) async -> FileReadResult {
        await sync {
            guard let joined = resolveInRoot(root: root, rel: rel), canonicalContained(root: root, joined: joined) else {
                return readErr("path escapes project root")
            }
            let attrs = try? FileManager.default.attributesOfItem(atPath: joined)
            let size = (attrs?[.size] as? Int) ?? 0
            if size > maxFileBytes { return FileReadResult(tooLarge: true) }
            guard let data = FileManager.default.contents(atPath: joined) else { return readErr("cannot read file") }
            if data.contains(0) { return FileReadResult(binary: true) }
            guard let content = String(data: data, encoding: .utf8) else { return FileReadResult(binary: true) }
            return FileReadResult(ok: true, content: content, mtime: mtime(joined))
        }
    }

    public static func write(root: String, rel: String, content: String) async -> FileOpResult {
        await sync {
            guard let joined = resolveInRoot(root: root, rel: rel), canonicalContained(root: root, joined: joined) else {
                return opErr("path escapes project root")
            }
            let parent = URL(fileURLWithPath: joined).deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            do {
                try content.write(toFile: joined, atomically: true, encoding: .utf8)
                return FileOpResult(ok: true, mtime: mtime(joined))
            } catch { return opErr(error.localizedDescription) }
        }
    }

    public static func create(root: String, rel: String, kind: String) async -> FileOpResult {
        await sync {
            guard let joined = resolveInRoot(root: root, rel: rel), canonicalContained(root: root, joined: joined) else {
                return opErr("path escapes project root")
            }
            let fm = FileManager.default
            do {
                if kind == "dir" {
                    try fm.createDirectory(atPath: joined, withIntermediateDirectories: true)
                } else {
                    let parent = URL(fileURLWithPath: joined).deletingLastPathComponent()
                    try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                    if !fm.fileExists(atPath: joined) { fm.createFile(atPath: joined, contents: Data()) }
                }
                return FileOpResult(ok: true)
            } catch { return opErr(error.localizedDescription) }
        }
    }

    public static func rename(root: String, from: String, to: String) async -> FileOpResult {
        await sync {
            guard let f = resolveInRoot(root: root, rel: from), let t = resolveInRoot(root: root, rel: to),
                  canonicalContained(root: root, joined: f), canonicalContained(root: root, joined: t) else {
                return opErr("path escapes project root")
            }
            do { try FileManager.default.moveItem(atPath: f, toPath: t); return FileOpResult(ok: true) }
            catch { return opErr(error.localizedDescription) }
        }
    }

    public static func delete(root: String, rel: String) async -> FileOpResult {
        await sync {
            guard let joined = resolveInRoot(root: root, rel: rel), canonicalContained(root: root, joined: joined) else {
                return opErr("path escapes project root")
            }
            if resolveInRoot(root: root, rel: rel) == resolveInRoot(root: root, rel: "") { return opErr("refusing to delete project root") }
            do { try FileManager.default.removeItem(atPath: joined); return FileOpResult(ok: true) }
            catch { return opErr(error.localizedDescription) }
        }
    }
}
