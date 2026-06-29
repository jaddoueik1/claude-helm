import Foundation

/// Reads git state for a project directory by shelling out to `git`.
public enum GitService {

    /// Resolves the `git` executable. Prefers the standard Command Line Tools
    /// path, then falls back to `/usr/bin/env git`.
    static func gitExecutable() -> String {
        let candidates = ["/usr/bin/git", "/opt/homebrew/bin/git", "/usr/local/bin/git"]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return "/usr/bin/git"
    }

    private static func git(_ args: [String], at path: String) -> ProcessResult {
        ProcessRunner.run(executable: gitExecutable(), arguments: args, currentDirectory: path)
    }

    public static func isRepository(at path: String) -> Bool {
        let result = git(["rev-parse", "--is-inside-work-tree"], at: path)
        return result.succeeded && result.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "true"
    }

    /// Returns branch, ahead/behind, and changed files. Off-main.
    public static func status(at path: String) async -> GitStatus {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: statusSync(at: path))
            }
        }
    }

    static func statusSync(at path: String) -> GitStatus {
        guard isRepository(at: path) else { return .notARepository }
        let result = git(["status", "--porcelain=v1", "-b", "--untracked-files=all"], at: path)
        guard result.succeeded else { return GitStatus(isRepository: true) }
        return parseStatus(result.stdout)
    }

    /// Parses `git branch --format=%(HEAD)%09%(refname:short)`.
    /// `%(HEAD)` is "*" for the current branch, a space otherwise; `%09` is a tab.
    static func parseBranches(_ output: String) -> [GitBranch] {
        var result: [GitBranch] = []
        for raw in output.split(separator: "\n", omittingEmptySubsequences: true) {
            let parts = raw.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            let name = parts[1].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            result.append(GitBranch(name: name, isCurrent: parts[0] == "*"))
        }
        return result
    }

    /// Parses `git log --format=%H%x1f%h%x1f%an%x1f%ad%x1f%s` (US-separated fields).
    static func parseLog(_ output: String) -> [GitCommit] {
        let us = "\u{1f}"
        var result: [GitCommit] = []
        for raw in output.split(separator: "\n", omittingEmptySubsequences: true) {
            let f = String(raw).components(separatedBy: us)
            guard f.count == 5 else { continue }
            result.append(GitCommit(sha: f[0], shortSha: f[1], author: f[2], date: f[3], subject: f[4]))
        }
        return result
    }

    /// Parses `git stash list --format=%gd%x1f%s` → "stash@{N}\u{1f}message".
    static func parseStashes(_ output: String) -> [GitStash] {
        let us = "\u{1f}"
        var result: [GitStash] = []
        for raw in output.split(separator: "\n", omittingEmptySubsequences: true) {
            let f = String(raw).components(separatedBy: us)
            guard f.count == 2 else { continue }
            let digits = f[0].drop { !($0.isASCII && $0.isNumber) }.prefix { $0.isASCII && $0.isNumber }
            guard let idx = Int(digits) else { continue }
            result.append(GitStash(index: idx, message: f[1]))
        }
        return result
    }

    /// Parses `git status --porcelain=v1 -b` output.
    static func parseStatus(_ output: String) -> GitStatus {
        var branch: String?
        var ahead = 0
        var behind = 0
        var changes: [GitFileChange] = []

        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if line.hasPrefix("## ") {
                let info = String(line.dropFirst(3))
                // e.g. "main...origin/main [ahead 1, behind 2]"
                let namePart = info.split(separator: " ").first.map(String.init) ?? info
                branch = namePart.components(separatedBy: "...").first
                if let range = info.range(of: "ahead "),
                   let n = Int(info[range.upperBound...].prefix { $0.isNumber }) {
                    ahead = n
                }
                if let range = info.range(of: "behind "),
                   let n = Int(info[range.upperBound...].prefix { $0.isNumber }) {
                    behind = n
                }
            } else if line.count >= 3 {
                let statusCode = String(line.prefix(2))
                var pathPart = String(line.dropFirst(3))
                // Renamed entries look like "old -> new"; keep the new path.
                if let arrow = pathPart.range(of: " -> ") {
                    pathPart = String(pathPart[arrow.upperBound...])
                }
                let staged = statusCode.first != " " && statusCode != "??"
                changes.append(GitFileChange(path: pathPart, statusCode: statusCode, staged: staged))
            }
        }
        return GitStatus(isRepository: true, branch: branch, ahead: ahead, behind: behind, changes: changes)
    }

    /// Runs an arbitrary git command off-main and returns a structured result.
    @discardableResult
    public static func run(_ args: [String], at path: String) async -> GitOpResult {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let r = git(args, at: path)
                cont.resume(returning: GitOpResult(ok: r.succeeded, stdout: r.stdout, stderr: r.stderr))
            }
        }
    }

    public static func stage(at p: String, file: String) async -> GitOpResult { await run(["add", "--", file], at: p) }
    public static func unstage(at p: String, file: String) async -> GitOpResult { await run(["restore", "--staged", "--", file], at: p) }
    public static func stageAll(at p: String) async -> GitOpResult { await run(["add", "-A"], at: p) }
    public static func unstageAll(at p: String) async -> GitOpResult { await run(["reset", "-q"], at: p) }
    public static func commit(at p: String, message: String) async -> GitOpResult { await run(["commit", "-m", message], at: p) }

    public static func fetch(at p: String) async -> GitOpResult { await run(["fetch"], at: p) }
    public static func pull(at p: String) async -> GitOpResult { await run(["pull"], at: p) }
    public static func push(at p: String) async -> GitOpResult { await run(["push"], at: p) }

    public static func createBranch(at p: String, name: String) async -> GitOpResult { await run(["switch", "-c", name], at: p) }
    public static func switchBranch(at p: String, name: String) async -> GitOpResult { await run(["switch", name], at: p) }
    public static func deleteBranch(at p: String, name: String) async -> GitOpResult { await run(["branch", "-d", name], at: p) }

    public static func stashSave(at p: String, message: String?) async -> GitOpResult {
        var args = ["stash", "push"]
        if let m = message, !m.isEmpty { args += ["-m", m] }
        return await run(args, at: p)
    }
    public static func stashPop(at p: String, index: Int) async -> GitOpResult { await run(["stash", "pop", "stash@{\(index)}"], at: p) }
    public static func stashDrop(at p: String, index: Int) async -> GitOpResult { await run(["stash", "drop", "stash@{\(index)}"], at: p) }

    /// Discard a single file. A tracked file is restored; an untracked file is removed
    /// via `git clean` (NOT FileManager) so the op routes through git on every backend.
    public static func discard(at p: String, file: String, untracked: Bool) async -> GitOpResult {
        if untracked { return await run(["clean", "-f", "--", file], at: p) }
        return await run(["restore", "--staged", "--worktree", "--", file], at: p)
    }
    /// Restore ALL tracked changes (staged + unstaged) to HEAD. Never removes untracked files.
    public static func discardAll(at p: String) async -> GitOpResult { await run(["reset", "--hard", "HEAD"], at: p) }

    public static func initRepo(at p: String) async -> GitOpResult { await run(["init"], at: p) }

    /// Unified diff (with the commit header) for a single commit. Used by the
    /// history view's "tap a commit → its diff". `git show` handles the root commit.
    public static func commitDiff(at path: String, sha: String) async -> String {
        await run(["show", "--no-color", sha], at: path).stdout
    }

    /// Lists branches. Returns `[]` on error or empty result.
    public static func branches(at p: String) async -> [GitBranch] {
        parseBranches(await run(["branch", "--format=%(HEAD)%09%(refname:short)"], at: p).stdout)
    }
    /// Lists recent commits. Returns `[]` on error or empty result.
    public static func log(at p: String, limit: Int = 50) async -> [GitCommit] {
        parseLog(await run(["log", "-n", "\(limit)", "--date=short",
                            "--format=%H%x1f%h%x1f%an%x1f%ad%x1f%s"], at: p).stdout)
    }
    /// Lists stash entries. Returns `[]` on error or empty result.
    public static func stashes(at p: String) async -> [GitStash] {
        parseStashes(await run(["stash", "list", "--format=%gd%x1f%s"], at: p).stdout)
    }

    /// Unified diff for the whole working tree, or a single file. Includes
    /// untracked files via an explicit intent-to-add-free fallback.
    public static func diff(at path: String, file: String? = nil, staged: Bool = false) async -> String {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var args = ["diff", "--no-color"]
                if staged { args.append("--cached") }
                if let file { args.append(contentsOf: ["--", file]) }
                let tracked = git(args, at: path).stdout

                // For an untracked file, `git diff` shows nothing; synthesize one.
                if let file, tracked.isEmpty, !staged {
                    let untracked = git(["diff", "--no-color", "--no-index", "/dev/null", file], at: path).stdout
                    continuation.resume(returning: untracked.isEmpty ? tracked : untracked)
                    return
                }
                continuation.resume(returning: tracked)
            }
        }
    }
}
