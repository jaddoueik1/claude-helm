import XCTest
@testable import HelmCore

final class GitServiceTests: XCTestCase {
    func testParseStatusBranchAheadBehind() {
        let output = """
        ## main...origin/main [ahead 1, behind 2]
         M src/App.swift
        ?? new.txt
        A  staged.swift
        """
        let status = GitService.parseStatus(output)
        XCTAssertTrue(status.isRepository)
        XCTAssertEqual(status.branch, "main")
        XCTAssertEqual(status.ahead, 1)
        XCTAssertEqual(status.behind, 2)
        XCTAssertEqual(status.changes.count, 3)
    }

    func testParseStatusClassifiesChanges() {
        let output = """
        ## feature/x
         M modified.txt
        ?? untracked.txt
        A  added.txt
        """
        let status = GitService.parseStatus(output)
        XCTAssertEqual(status.branch, "feature/x")
        XCTAssertEqual(status.ahead, 0)
        XCTAssertEqual(status.behind, 0)

        let untracked = status.changes.first { $0.path == "untracked.txt" }
        XCTAssertEqual(untracked?.statusLabel, "Untracked")
        XCTAssertEqual(untracked?.staged, false)

        let added = status.changes.first { $0.path == "added.txt" }
        XCTAssertEqual(added?.staged, true)
    }

    func testParseStatusRenamedKeepsNewPath() {
        let output = """
        ## main
        R  old.txt -> new.txt
        """
        let status = GitService.parseStatus(output)
        XCTAssertEqual(status.changes.first?.path, "new.txt")
    }

    func testParseBranchesMarksCurrent() {
        // Format: "%(HEAD)\t%(refname:short)" — "*" marks the checked-out branch.
        let output = "*\tmain\n \tfeature/x\n \trelease\n"
        let branches = GitService.parseBranches(output)
        XCTAssertEqual(branches.count, 3)
        XCTAssertEqual(branches[0].name, "main")
        XCTAssertTrue(branches[0].isCurrent)
        XCTAssertEqual(branches[1].name, "feature/x")
        XCTAssertFalse(branches[1].isCurrent)
    }

    func testParseLogSplitsFields() {
        // Fields separated by US (0x1f) so subjects may contain spaces/tabs safely.
        let us = "\u{1f}"
        let output = "abc123def\(us)abc123\(us)Ada\(us)2026-06-29\(us)Add login screen\n"
        let commits = GitService.parseLog(output)
        XCTAssertEqual(commits.count, 1)
        XCTAssertEqual(commits[0].sha, "abc123def")
        XCTAssertEqual(commits[0].shortSha, "abc123")
        XCTAssertEqual(commits[0].author, "Ada")
        XCTAssertEqual(commits[0].date, "2026-06-29")
        XCTAssertEqual(commits[0].subject, "Add login screen")
    }

    func testParseStashesExtractsIndex() {
        let us = "\u{1f}"
        let output = "stash@{0}\(us)WIP on main: abc Add login\nstash@{2}\(us)On feature/x: spike\n"
        let stashes = GitService.parseStashes(output)
        XCTAssertEqual(stashes.count, 2)
        XCTAssertEqual(stashes[0].index, 0)
        XCTAssertEqual(stashes[0].message, "WIP on main: abc Add login")
        XCTAssertEqual(stashes[1].index, 2)
    }

    func testParsersIgnoreMalformedInput() {
        XCTAssertTrue(GitService.parseBranches("").isEmpty)
        XCTAssertEqual(GitService.parseLog("garbage no separators\n").count, 0)
        // A stash ref with no digits yields no entry.
        XCTAssertTrue(GitService.parseStashes("nodigits\u{1f}msg").isEmpty)
    }

    func testStageAndCommitRoundTrip() async throws {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("helm-git-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let git = GitService.gitExecutable()
        _ = ProcessRunner.run(executable: git, arguments: ["init"], currentDirectory: tmp.path)
        _ = ProcessRunner.run(executable: git, arguments: ["config", "user.email", "t@t.dev"], currentDirectory: tmp.path)
        _ = ProcessRunner.run(executable: git, arguments: ["config", "user.name", "Test"], currentDirectory: tmp.path)
        try "hello".write(to: tmp.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)

        let staged = await GitService.stageAll(at: tmp.path)
        XCTAssertTrue(staged.ok, staged.stderr)
        let committed = await GitService.commit(at: tmp.path, message: "init")
        XCTAssertTrue(committed.ok, committed.stderr)
        let status = GitService.statusSync(at: tmp.path)
        XCTAssertTrue(status.changes.isEmpty)
    }

    func testStatusSplitsStagedAndUnstaged() {
        let output = """
        ## main
        M  staged.txt
         M unstaged.txt
        ?? untracked.txt
        """
        let status = GitService.parseStatus(output)
        XCTAssertEqual(status.stagedChanges.map(\.path), ["staged.txt"])
        XCTAssertEqual(Set(status.unstagedChanges.map(\.path)), ["unstaged.txt", "untracked.txt"])
        XCTAssertTrue(status.hasStagedChanges)

        let cleanStaged = GitService.parseStatus("## main\n M only.txt\n")
        XCTAssertFalse(cleanStaged.hasStagedChanges)
    }

    static func seededRepo() throws -> String {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("helm-git-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let git = GitService.gitExecutable()
        func g(_ a: [String]) { _ = ProcessRunner.run(executable: git, arguments: a, currentDirectory: tmp.path) }
        g(["init"]); g(["config", "user.email", "t@t.dev"]); g(["config", "user.name", "Test"])
        try "seed".write(to: tmp.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        g(["add", "-A"]); g(["commit", "-m", "seed"])
        return tmp.path
    }

    func testCommitDiffShowsCommitContents() async throws {
        let tmp = try Self.seededRepo()
        defer { try? FileManager.default.removeItem(at: URL(fileURLWithPath: tmp)) }
        let head = await GitService.log(at: tmp, limit: 1)
        let sha = try XCTUnwrap(head.first?.sha)
        let diff = await GitService.commitDiff(at: tmp, sha: sha)
        XCTAssertTrue(diff.contains("a.txt"))
        XCTAssertTrue(diff.contains("seed"))
    }

    func testBranchCreateSwitchAndList() async throws {
        let tmp = try Self.seededRepo()
        defer { try? FileManager.default.removeItem(at: URL(fileURLWithPath: tmp)) }
        let created = await GitService.createBranch(at: tmp, name: "feature/x")
        XCTAssertTrue(created.ok, created.stderr)
        let branches = await GitService.branches(at: tmp)
        XCTAssertTrue(branches.contains { $0.name == "feature/x" && $0.isCurrent })
        let switchedMain = await GitService.switchBranch(at: tmp, name: "main")
        let switchedMaster = await GitService.switchBranch(at: tmp, name: "master")
        XCTAssertTrue(switchedMain.ok || switchedMaster.ok)
    }

    func testDiscardRestoresTrackedFile() async throws {
        let tmp = try Self.seededRepo()
        defer { try? FileManager.default.removeItem(at: URL(fileURLWithPath: tmp)) }
        let file = URL(fileURLWithPath: tmp).appendingPathComponent("a.txt")
        try "changed".write(to: file, atomically: true, encoding: .utf8)
        let discarded = await GitService.discard(at: tmp, file: "a.txt", untracked: false)
        XCTAssertTrue(discarded.ok, discarded.stderr)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "seed")
    }

    func testDiscardDeletesUntrackedFile() async throws {
        let tmp = try Self.seededRepo()
        defer { try? FileManager.default.removeItem(at: URL(fileURLWithPath: tmp)) }
        let file = URL(fileURLWithPath: tmp).appendingPathComponent("untracked.txt")
        try "new".write(to: file, atomically: true, encoding: .utf8)
        let discarded = await GitService.discard(at: tmp, file: "untracked.txt", untracked: true)
        XCTAssertTrue(discarded.ok, discarded.stderr)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testGitJSONUsesSnakeCaseKeys() {
        let commit = GitCommit(sha: "abc", shortSha: "ab", author: "A", date: "2026-06-29", subject: "s")
        let cj = String(data: GitJSON.encode(commit), encoding: .utf8) ?? ""
        XCTAssertTrue(cj.contains("\"short_sha\""))
        XCTAssertFalse(cj.contains("\"shortSha\""))

        let change = GitFileChange(path: "a.txt", statusCode: " M", staged: false)
        let fj = String(data: GitJSON.encode(change), encoding: .utf8) ?? ""
        XCTAssertTrue(fj.contains("\"status_code\""))

        let branch = GitBranch(name: "main", isCurrent: true)
        let bj = String(data: GitJSON.encode(branch), encoding: .utf8) ?? ""
        XCTAssertTrue(bj.contains("\"is_current\""))

        let status = GitStatus(isRepository: true, branch: "main", changes: [change])
        let sj = String(data: GitJSON.encode(status), encoding: .utf8) ?? ""
        XCTAssertTrue(sj.contains("\"is_repository\""))
    }

    func testGitArgRejectsFlagSmuggling() {
        XCTAssertTrue(GitArg.isSafe("main"))
        XCTAssertTrue(GitArg.isSafe("feature/x"))
        XCTAssertFalse(GitArg.isSafe("-D"))
        XCTAssertFalse(GitArg.isSafe(""))
        XCTAssertTrue(GitArg.isSafe("a/b.txt", isPath: true))
        XCTAssertFalse(GitArg.isSafe("../etc/passwd", isPath: true))
        XCTAssertFalse(GitArg.isSafe("/etc/passwd", isPath: true))
        XCTAssertFalse(GitArg.isSafe("a/../b", isPath: true))
    }

    func testRealRepoRoundTrip() throws {
        // Create a throwaway repo and confirm status reads back.
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("helm-git-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let git = GitService.gitExecutable()
        _ = ProcessRunner.run(executable: git, arguments: ["init"], currentDirectory: tmp.path)
        XCTAssertTrue(GitService.isRepository(at: tmp.path))

        try "hello".write(to: tmp.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        let status = GitService.statusSync(at: tmp.path)
        XCTAssertTrue(status.isRepository)
        XCTAssertTrue(status.changes.contains { $0.path == "file.txt" })
    }
}
