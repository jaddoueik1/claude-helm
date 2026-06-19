import XCTest
@testable import HelmCore

final class TranscriptPathTests: XCTestCase {
    func testEncodeReplacesSlashesWithDashes() {
        XCTAssertEqual(
            TranscriptPath.encode(path: "/Users/jaddoueik/Workspace/personal"),
            "-Users-jaddoueik-Workspace-personal"
        )
    }

    func testEncodeLeadingSlashBecomesLeadingDash() {
        XCTAssertEqual(TranscriptPath.encode(path: "/a"), "-a")
    }

    func testTranscriptDirectoryUsesHomeAndProjectsRoot() {
        let home = URL(fileURLWithPath: "/Users/test")
        let dir = TranscriptPath.transcriptDirectory(forProjectPath: "/Users/test/proj", home: home)
        XCTAssertEqual(dir.path, "/Users/test/.claude/projects/-Users-test-proj")
    }

    func testTranscriptDirectoryStandardizesPath() {
        let home = URL(fileURLWithPath: "/Users/test")
        let dir = TranscriptPath.transcriptDirectory(forProjectPath: "/Users/test/proj/", home: home)
        // Trailing slash is standardized away before encoding.
        XCTAssertEqual(dir.lastPathComponent, "-Users-test-proj")
    }
}
