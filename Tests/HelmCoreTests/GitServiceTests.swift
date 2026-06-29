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
