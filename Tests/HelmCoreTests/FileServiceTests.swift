import XCTest
@testable import HelmCore

final class FileServiceTests: XCTestCase {
    private func tmpRoot() throws -> String {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("helm-fs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.path
    }

    func testResolveInRootContainsPaths() {
        let root = "/Users/x/proj"
        XCTAssertEqual(FileService.resolveInRoot(root: root, rel: ""), "/Users/x/proj")
        XCTAssertEqual(FileService.resolveInRoot(root: root, rel: "src/main.swift"), "/Users/x/proj/src/main.swift")
        XCTAssertEqual(FileService.resolveInRoot(root: root, rel: "./a/./b"), "/Users/x/proj/a/b")
        XCTAssertNil(FileService.resolveInRoot(root: root, rel: "../etc/passwd"))
        XCTAssertNil(FileService.resolveInRoot(root: root, rel: "a/../../b"))
        XCTAssertNil(FileService.resolveInRoot(root: root, rel: "/etc/passwd"))
        XCTAssertNil(FileService.resolveInRoot(root: root, rel: "a\u{0}b"))
    }

    func testWriteReadRoundTripAndListing() async throws {
        let root = try tmpRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let w = await FileService.write(root: root, rel: "dir/a.txt", content: "hello")
        XCTAssertTrue(w.ok, w.stderr)
        let r = await FileService.read(root: root, rel: "dir/a.txt")
        XCTAssertTrue(r.ok); XCTAssertFalse(r.binary); XCTAssertFalse(r.tooLarge)
        XCTAssertEqual(r.content, "hello")
        XCTAssertGreaterThan(r.mtime, 0)
        let entries = await FileService.listDir(root: root, rel: "")
        XCTAssertTrue(entries.contains { $0.name == "dir" && $0.isDir && $0.path == "dir" })
        let sub = await FileService.listDir(root: root, rel: "dir")
        XCTAssertTrue(sub.contains { $0.name == "a.txt" && !$0.isDir && $0.path == "dir/a.txt" })
    }

    func testRefusesBinaryAndOversize() async throws {
        let root = try tmpRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        try Data([0, 1, 2, 3]).write(to: URL(fileURLWithPath: "\(root)/bin"))
        let b = await FileService.read(root: root, rel: "bin")
        XCTAssertTrue(b.binary); XCTAssertFalse(b.ok); XCTAssertEqual(b.content, "")
        // Over the view cap (10 MiB) → tooLarge; between edit cap and view cap → readOnly (tested separately)
        let big = Data(repeating: 97, count: FileService.maxViewBytes + 1)
        try big.write(to: URL(fileURLWithPath: "\(root)/big"))
        let r = await FileService.read(root: root, rel: "big")
        XCTAssertTrue(r.tooLarge); XCTAssertFalse(r.ok); XCTAssertEqual(r.content, "")
    }

    func testReadMarksLargeFilesReadOnly() async throws {
        let root = try tmpRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        try Data(repeating: 97, count: 3 * 1024 * 1024).write(to: URL(fileURLWithPath: "\(root)/big.txt"))
        let r = await FileService.read(root: root, rel: "big.txt")
        XCTAssertTrue(r.ok); XCTAssertTrue(r.readOnly); XCTAssertFalse(r.tooLarge)
        XCTAssertEqual(r.content.count, 3 * 1024 * 1024)
        try Data(repeating: 97, count: FileService.maxViewBytes + 1).write(to: URL(fileURLWithPath: "\(root)/huge.txt"))
        let h = await FileService.read(root: root, rel: "huge.txt")
        XCTAssertTrue(h.tooLarge); XCTAssertFalse(h.ok); XCTAssertEqual(h.content, "")
    }

    func testReadBytesBase64AndEscape() async throws {
        let root = try tmpRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        try Data([0, 1, 2, 3]).write(to: URL(fileURLWithPath: "\(root)/p.png"))
        let r = await FileService.readBytes(root: root, rel: "p.png")
        XCTAssertTrue(r.ok); XCTAssertEqual(r.mime, "image/png")
        XCTAssertEqual(Data(base64Encoded: r.base64), Data([0, 1, 2, 3]))
        let bad = await FileService.readBytes(root: root, rel: "../escape")
        XCTAssertFalse(bad.ok)
    }

    func testListAllWalksAndExcludes() async throws {
        let root = try tmpRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let fm = FileManager.default
        try fm.createDirectory(atPath: "\(root)/src", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: "\(root)/node_modules/pkg", withIntermediateDirectories: true)
        try "x".write(toFile: "\(root)/src/main.swift", atomically: true, encoding: .utf8)
        try "x".write(toFile: "\(root)/README.md", atomically: true, encoding: .utf8)
        try "x".write(toFile: "\(root)/node_modules/pkg/index.js", atomically: true, encoding: .utf8)
        let r = await FileService.listAll(root: root)
        XCTAssertTrue(r.paths.contains("src/main.swift"))
        XCTAssertTrue(r.paths.contains("README.md"))
        XCTAssertFalse(r.paths.contains { $0.contains("node_modules") })
    }

    func testListAllDoesNotFollowSymlinkedDirs() async throws {
        let root = try tmpRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let fm = FileManager.default
        try fm.createDirectory(atPath: "\(root)/a", withIntermediateDirectories: true)
        try "x".write(toFile: "\(root)/a/f.txt", atomically: true, encoding: .utf8)
        // self-referential symlink: a/loop -> a. If followed, the walk recurses/duplicates.
        try fm.createSymbolicLink(atPath: "\(root)/a/loop", withDestinationPath: "\(root)/a")
        let r = await FileService.listAll(root: root)
        XCTAssertTrue(r.paths.contains("a/f.txt"))
        XCTAssertFalse(r.paths.contains { $0.contains("loop/loop") })
    }

    func testListAllGitPreservesUnicodeFilenames() async throws {
        let root = try tmpRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let git = "/usr/bin/git"
        guard FileManager.default.isExecutableFile(atPath: git) else { return }
        func run(_ args: [String]) {
            _ = ProcessRunner.run(executable: git, arguments: ["-C", root] + args, currentDirectory: root)
        }
        run(["init"])
        run(["config", "user.email", "t@example.com"])
        run(["config", "user.name", "Test"])
        try "x".write(toFile: "\(root)/café.txt", atomically: true, encoding: .utf8)
        run(["add", "-A"])
        let r = await FileService.listAll(root: root)
        XCTAssertTrue(r.paths.contains("café.txt"), "paths = \(r.paths)")
    }

    func testCreateRenameDeleteAndEscapeBlocked() async throws {
        let root = try tmpRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let mkDir = await FileService.create(root: root, rel: "newdir", kind: "dir")
        XCTAssertTrue(mkDir.ok)
        let mkFile = await FileService.create(root: root, rel: "newdir/f.txt", kind: "file")
        XCTAssertTrue(mkFile.ok)
        let mv = await FileService.rename(root: root, from: "newdir/f.txt", to: "newdir/g.txt")
        XCTAssertTrue(mv.ok)
        let readG = await FileService.read(root: root, rel: "newdir/g.txt")
        XCTAssertTrue(readG.ok)
        let del = await FileService.delete(root: root, rel: "newdir/g.txt")
        XCTAssertTrue(del.ok)
        let readGone = await FileService.read(root: root, rel: "newdir/g.txt")
        XCTAssertFalse(readGone.ok)
        let readEscape = await FileService.read(root: root, rel: "../escape")
        XCTAssertFalse(readEscape.ok)
        let writeEscape = await FileService.write(root: root, rel: "../escape", content: "x")
        XCTAssertFalse(writeEscape.ok)
    }

    func testBuiltinSearchFindsLiteral() async throws {
        let root = try tmpRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        try "hello world\nsecond HELLO line\n".write(toFile: "\(root)/a.txt", atomically: true, encoding: .utf8)
        try Data([0, 104, 101]).write(to: URL(fileURLWithPath: "\(root)/bin")) // binary, skipped
        let r = FileService.builtinSearch(root: root, query: "hello", caseInsensitive: false)
        XCTAssertEqual(r.matches.count, 1)
        XCTAssertEqual(r.matches[0].path, "a.txt")
        XCTAssertEqual(r.matches[0].line, 1)
        let ci = FileService.builtinSearch(root: root, query: "hello", caseInsensitive: true)
        XCTAssertEqual(ci.matches.count, 2)
    }

    func testSearchFindsMatchesEndToEnd() async throws {
        let root = try tmpRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        try "needle here\n".write(toFile: "\(root)/x.txt", atomically: true, encoding: .utf8)
        let r = await FileService.search(root: root, query: "needle", regex: false, caseInsensitive: false)
        XCTAssertTrue(r.matches.contains { $0.path == "x.txt" && $0.line == 1 && $0.text.contains("needle") })
        let empty = await FileService.search(root: root, query: "", regex: false, caseInsensitive: false)
        XCTAssertTrue(empty.matches.isEmpty)
    }

    func testSymlinkEscapeBlocked() async throws {
        let root = try tmpRoot()
        let outside = try tmpRoot()
        defer { try? FileManager.default.removeItem(atPath: root)
                try? FileManager.default.removeItem(atPath: outside) }
        try "secret".write(toFile: "\(outside)/secret.txt", atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: "\(root)/link", withDestinationPath: outside)
        let r = await FileService.read(root: root, rel: "link/secret.txt")
        XCTAssertFalse(r.ok)
        XCTAssertEqual(r.content, "")
    }

    func testFormatterArgvAllowlist() {
        XCTAssertEqual(FileService.formatterArgv(ext: "js", abs: "/p/a.js"), ["prettier", "--stdin-filepath", "/p/a.js"])
        XCTAssertEqual(FileService.formatterArgv(ext: "py", abs: "/p/a.py"), ["black", "-q", "-"])
        XCTAssertEqual(FileService.formatterArgv(ext: "rs", abs: "/p/a.rs"), ["rustfmt", "--emit", "stdout"])
        XCTAssertEqual(FileService.formatterArgv(ext: "cpp", abs: "/p/a.cpp"), ["clang-format", "--assume-filename=/p/a.cpp"])
        XCTAssertNil(FileService.formatterArgv(ext: "txt", abs: "/p/a.txt"))
        XCTAssertNil(FileService.formatterArgv(ext: "", abs: "/p/a"))
    }

    func testFormatUnknownExtensionIsNotOk() async throws {
        let root = try tmpRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let r = await FileService.format(root: root, rel: "notes.txt", content: "hello")
        XCTAssertFalse(r.ok)
        XCTAssertEqual(r.formatted, "")
        XCTAssertFalse(r.stderr.isEmpty)
        let esc = await FileService.format(root: root, rel: "../escape.rs", content: "fn x(){}")
        XCTAssertFalse(esc.ok)
    }

    func testFormatRunsRustfmtWhenAvailable() async throws {
        // rustfmt resolves via the inherited shell PATH (Rust toolchain). Skip if unavailable.
        let probe = ProcessRunner.run(executable: "/usr/bin/env", arguments: ["rustfmt", "--version"], currentDirectory: NSTemporaryDirectory())
        guard probe.exitCode == 0 else { return }
        let root = try tmpRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let r = await FileService.format(root: root, rel: "a.rs", content: "fn  main( ){let x=1;}")
        XCTAssertTrue(r.ok, r.stderr)
        XCTAssertTrue(r.formatted.contains("fn main()"))
        XCTAssertNotEqual(r.formatted, "fn  main( ){let x=1;}")
    }

    func testDeleteMovesFileToTrash() async throws {
        let root = try tmpRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let name = "gone-\(UUID().uuidString).txt"
        try "bye".write(toFile: "\(root)/\(name)", atomically: true, encoding: .utf8)
        let r = await FileService.delete(root: root, rel: name)
        XCTAssertTrue(r.ok, r.stderr)
        XCTAssertTrue(r.trashed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: "\(root)/\(name)"))
        // root + escape still refused
        let bad = await FileService.delete(root: root, rel: "/etc/passwd")
        XCTAssertFalse(bad.ok)
    }

    func testFormatRefusesOversizeContent() async throws {
        let root = try tmpRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let big = String(repeating: "a", count: FileService.maxFileBytes + 1)
        let r = await FileService.format(root: root, rel: "a.rs", content: big)
        XCTAssertFalse(r.ok)
        XCTAssertTrue(r.stderr.contains("too large"), r.stderr)
    }
}
