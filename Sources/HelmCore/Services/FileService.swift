import Foundation

public enum FileService {
    public static let maxFileBytes: Int = 2 * 1024 * 1024
    public static let maxViewBytes: Int = 10 * 1024 * 1024
    public static let maxList: Int = 20_000
    private static let excludeDirs: Set<String> = [".git", "node_modules", "target", "build", "dist", ".build"]

    /// Ignore SIGPIPE once so writing to a formatter that has already exited returns an error
    /// instead of terminating the process (Rust's runtime does this by default).
    private static let ignoreSigpipe: Void = { signal(SIGPIPE, SIG_IGN); return () }()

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
            if size > maxViewBytes { return FileReadResult(tooLarge: true) }
            let readOnly = size > maxFileBytes
            guard let data = FileManager.default.contents(atPath: joined) else { return readErr("cannot read file") }
            if data.contains(0) { return FileReadResult(binary: true) }
            guard let content = String(data: data, encoding: .utf8) else { return FileReadResult(binary: true) }
            return FileReadResult(ok: true, content: content, mtime: mtime(joined), readOnly: readOnly)
        }
    }

    private static func mimeFor(_ path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "svg": return "image/svg+xml"
        case "bmp": return "image/bmp"
        case "ico": return "image/x-icon"
        default: return "application/octet-stream"
        }
    }

    public static func readBytes(root: String, rel: String) async -> FileBytesResult {
        await sync {
            guard let joined = resolveInRoot(root: root, rel: rel), canonicalContained(root: root, joined: joined) else {
                return FileBytesResult(stderr: "path escapes project root")
            }
            let attrs = try? FileManager.default.attributesOfItem(atPath: joined)
            let size = (attrs?[.size] as? Int) ?? 0
            if size > maxViewBytes { return FileBytesResult(tooLarge: true) }
            guard let data = FileManager.default.contents(atPath: joined) else { return FileBytesResult(stderr: "cannot read file") }
            return FileBytesResult(ok: true, base64: data.base64EncodedString(), mime: mimeFor(rel))
        }
    }

    /// Runs a command capturing raw stdout bytes (not lossily decoded), for NUL-delimited output.
    private static func runData(_ exe: String, _ args: [String], cwd: String) -> (Data, Int32) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.currentDirectoryURL = URL(fileURLWithPath: cwd)
        let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return (Data(), -1) }
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (d, p.terminationStatus)
    }

    public static func listAll(root: String) async -> FileListResult {
        await sync {
            // git ls-files (honors .gitignore) when it's a git repo; `-z` keeps special filenames verbatim.
            let (data, code) = runData(gitExecutable(), ["-C", root, "ls-files", "-z", "--cached", "--others", "--exclude-standard"], cwd: root)
            if code == 0 {
                let paths = data.split(separator: 0, omittingEmptySubsequences: true).map { String(decoding: $0, as: UTF8.self) }
                return capList(paths)   // trust success even if empty (respects .gitignore)
            }
            // fallback: bounded recursive walk excluding heavy dirs
            let (paths, truncated) = walkNative(root: root)
            return FileListResult(paths: paths, truncated: truncated)
        }
    }

    /// Bounded, symlink-safe recursive walk of `root`, excluding heavy dirs; relative paths.
    /// A symlinked dir is treated as a non-dir (like Rust's `DirEntry::file_type`) so it's never descended.
    private static func walkNative(root: String) -> (paths: [String], truncated: Bool) {
        var out: [String] = []
        var truncated = false
        let fm = FileManager.default
        var stack: [(String, String)] = [(root, "")]
        while let (dir, rel) = stack.popLast() {
            if out.count >= maxList { truncated = true; break }
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for name in names {
                let childAbs = "\(dir)/\(name)"
                let childRel = rel.isEmpty ? name : "\(rel)/\(name)"
                let vals = try? URL(fileURLWithPath: childAbs).resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                let isDir = (vals?.isDirectory ?? false) && !(vals?.isSymbolicLink ?? false)
                if isDir { if !excludeDirs.contains(name) { stack.append((childAbs, childRel)) } }
                else if out.count < maxList { out.append(childRel) } else { truncated = true }
            }
        }
        return (out, truncated)
    }

    private static func gitExecutable() -> String {
        ["/usr/bin/git", "/opt/homebrew/bin/git", "/usr/local/bin/git"]
            .first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/git"
    }

    private static func capList(_ paths: [String]) -> FileListResult {
        var p = paths
        let truncated = p.count > maxList
        if truncated { p = Array(p.prefix(maxList)) }
        return FileListResult(paths: p, truncated: truncated)
    }

    public static let maxMatches: Int = 1000

    private static func parseGrep(_ out: String, stripPrefix: String) -> SearchResult {
        var matches: [SearchMatch] = []
        var truncated = false
        for line in out.split(separator: "\n", omittingEmptySubsequences: true) {
            if matches.count >= maxMatches { truncated = true; break }
            let parts = line.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, let ln = Int(parts[1]) else { continue }
            var p = String(parts[0])
            if !stripPrefix.isEmpty, p.hasPrefix(stripPrefix) { p = String(p.dropFirst(stripPrefix.count)) }
            matches.append(SearchMatch(path: p, line: ln, text: String(parts[2])))
        }
        return SearchResult(matches: matches, truncated: truncated)
    }

    /// Run a grep-style tool; (result, true) if it ran, (_, false) if missing/errored.
    private static func runGrep(_ exe: String, _ args: [String], cwd: String, stripPrefix: String) -> (SearchResult, Bool) {
        let (data, code) = runData(exe, args, cwd: cwd)
        if code == 0 || code == 1 {
            return (parseGrep(String(decoding: data, as: UTF8.self), stripPrefix: stripPrefix), true)
        }
        return (SearchResult(), false)
    }

    public static func builtinSearch(root: String, query: String, caseInsensitive: Bool) -> SearchResult {
        // reuse the same walk as listAll's fallback (excludes + cap)
        let (files, _) = walkNative(root: root)
        let fm = FileManager.default
        let needle = caseInsensitive ? query.lowercased() : query
        var matches: [SearchMatch] = []
        var truncated = false
        outer: for rel in files {
            guard let joined = resolveInRoot(root: root, rel: rel),
                  let data = fm.contents(atPath: joined), !data.contains(0),
                  let content = String(data: data, encoding: .utf8) else { continue }
            for (i, line) in content.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let hay = caseInsensitive ? line.lowercased() : String(line)
                if hay.contains(needle) {
                    if matches.count >= maxMatches { truncated = true; break outer }
                    matches.append(SearchMatch(path: rel, line: i + 1, text: String(line)))
                }
            }
        }
        return SearchResult(matches: matches, truncated: truncated)
    }

    public static func search(root: String, query: String, regex: Bool, caseInsensitive: Bool) async -> SearchResult {
        await sync {
            if query.isEmpty { return SearchResult() }
            let prefix = String(root.reversed().drop(while: { $0 == "/" }).reversed()) + "/"
            func rgArgs() -> [String] {
                var a = ["--line-number", "--no-heading", "--color", "never"]
                if !regex { a.append("-F") }; if caseInsensitive { a.append("-i") }
                a += ["-e", query, "--", root]; return a
            }
            func gitGrepArgs() -> [String] {
                var a = ["-C", root, "grep", "-n", "-I"]
                if !regex { a.append("-F") }; if caseInsensitive { a.append("-i") }
                a += ["-e", query]; return a
            }
            // ripgrep (absolute paths) → git grep (repo-relative) → built-in literal
            let (rg, rgRan) = runGrep("/usr/bin/env", ["rg"] + rgArgs(), cwd: root, stripPrefix: prefix)
            if rgRan { return rg }
            let (gg, ggRan) = runGrep(gitExecutable(), gitGrepArgs(), cwd: root, stripPrefix: "")
            if ggRan { return gg }
            return builtinSearch(root: root, query: query, caseInsensitive: caseInsensitive)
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
            do {
                try FileManager.default.trashItem(at: URL(fileURLWithPath: joined), resultingItemURL: nil)
                return FileOpResult(ok: true, trashed: true)
            } catch { return opErr("could not move to Trash: \(error.localizedDescription)") }
        }
    }

    /// Lower-cased extension of a relative path, or "" if none.
    private static func extOf(_ rel: String) -> String { (rel as NSString).pathExtension.lowercased() }

    /// Built-in extension → formatter argv allowlist (program first). `abs` is the sandbox-validated
    /// absolute path, used only as a filename hint where the formatter needs it. nil for unknown extensions.
    static func formatterArgv(ext: String, abs: String) -> [String]? {
        switch ext {
        case "js", "jsx", "ts", "tsx", "mjs", "cjs", "json", "css", "scss", "less",
             "html", "vue", "md", "markdown", "yaml", "yml":
            return ["prettier", "--stdin-filepath", abs]
        case "py": return ["black", "-q", "-"]
        case "rs": return ["rustfmt", "--emit", "stdout"]
        case "go": return ["gofmt"]
        case "c", "cc", "cpp", "cxx", "h", "hpp", "hh":
            return ["clang-format", "--assume-filename=\(abs)"]
        default: return nil
        }
    }

    /// Run a filter via `/usr/bin/env <argv>`, feeding `stdin` and capturing stdout/stderr.
    /// PATH is augmented with the project's node_modules/.bin and common bin dirs. nil if it can't launch.
    /// stdin is written and stderr read on background queues so a large buffer can't deadlock against stdout.
    private static func runFilter(argv: [String], stdin: Data, cwd: String, extraBin: String) -> (code: Int32, out: Data, err: String)? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = argv
        p.currentDirectoryURL = URL(fileURLWithPath: cwd)
        var env = ProcessInfo.processInfo.environment
        let path = env["PATH"] ?? "/usr/bin:/bin"
        env["PATH"] = "\(extraBin):/opt/homebrew/bin:/usr/local/bin:\(path)"
        p.environment = env
        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        p.standardInput = inPipe; p.standardOutput = outPipe; p.standardError = errPipe
        _ = ignoreSigpipe
        do { try p.run() } catch { return nil }
        DispatchQueue.global().async {
            try? inPipe.fileHandleForWriting.write(contentsOf: stdin)
            try? inPipe.fileHandleForWriting.close()
        }
        var errData = Data()
        let sem = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            sem.signal()
        }
        let out = outPipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        sem.wait()
        return (p.terminationStatus, out, String(decoding: errData, as: UTF8.self))
    }

    /// Format `content` with the language's formatter (chosen from the extension allowlist), feeding the
    /// buffer on stdin and returning the formatted text. Never reads or writes the file on disk.
    public static func format(root: String, rel: String, content: String) async -> FileFormatResult {
        await sync {
            guard let joined = resolveInRoot(root: root, rel: rel), canonicalContained(root: root, joined: joined) else {
                return FileFormatResult(ok: false, stderr: "path escapes project root")
            }
            if content.utf8.count > maxFileBytes { return FileFormatResult(ok: false, stderr: "file too large to format") }
            let ext = extOf(rel)
            guard let argv = formatterArgv(ext: ext, abs: joined) else {
                return FileFormatResult(ok: false, stderr: "no formatter for .\(ext)")
            }
            guard let r = runFilter(argv: argv, stdin: Data(content.utf8), cwd: root, extraBin: "\(root)/node_modules/.bin") else {
                return FileFormatResult(ok: false, stderr: "formatter not available")
            }
            // env exits 126/127 when the formatter binary is missing/not executable → distinct sentinel (matches Rust).
            if r.code == 126 || r.code == 127 {
                return FileFormatResult(ok: false, stderr: "formatter not available")
            }
            // Guard against a formatter that exits 0 but emits nothing on non-empty input.
            if r.code == 0 && (!r.out.isEmpty || content.isEmpty) {
                return FileFormatResult(ok: true, formatted: String(decoding: r.out, as: UTF8.self))
            }
            return FileFormatResult(ok: false, stderr: r.err.isEmpty ? "formatter failed" : r.err)
        }
    }
}
