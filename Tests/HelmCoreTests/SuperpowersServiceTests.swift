import XCTest
@testable import HelmCore

final class SuperpowersServiceTests: XCTestCase {

    // MARK: - Parsing

    func testSpecTitleDateAndDesignSuffix() {
        let d = SuperDoc.make(kind: .spec,
                              fileName: "2026-05-29-owner-portal-edit-pet-ios-design.md",
                              dirRelPath: "docs/superpowers/specs", sizeBytes: 10)
        XCTAssertEqual(d.kind, .spec)
        XCTAssertEqual(d.date, "2026-05-29")
        XCTAssertEqual(d.title, "Owner portal edit pet ios")
        XCTAssertEqual(d.relPath, "docs/superpowers/specs/2026-05-29-owner-portal-edit-pet-ios-design.md")
        XCTAssertEqual(d.id, d.relPath)
    }

    func testPlanKeepsDesignWordAndParsesDate() {
        let d = SuperDoc.make(kind: .plan,
                              fileName: "2026-05-30-android-parity-07-request-appointment.md",
                              dirRelPath: "docs/superpowers/plans", sizeBytes: 5)
        XCTAssertEqual(d.date, "2026-05-30")
        XCTAssertEqual(d.title, "Android parity 07 request appointment")
    }

    func testUndatedFilename() {
        let d = SuperDoc.make(kind: .plan, fileName: "owner_portal-backend.md",
                              dirRelPath: "docs/superpowers/plans", sizeBytes: 5)
        XCTAssertNil(d.date)
        XCTAssertEqual(d.title, "Owner portal backend")
    }

    // MARK: - Sorting

    func testSortDateDescThenTitleThenUndatedLast() {
        let a = SuperDoc.make(kind: .spec, fileName: "2026-05-01-bbb.md", dirRelPath: "x", sizeBytes: 0)
        let b = SuperDoc.make(kind: .spec, fileName: "2026-05-10-aaa.md", dirRelPath: "x", sizeBytes: 0)
        let sameDay = SuperDoc.make(kind: .spec, fileName: "2026-05-10-zzz.md", dirRelPath: "x", sizeBytes: 0)
        let undated = SuperDoc.make(kind: .spec, fileName: "manual.md", dirRelPath: "x", sizeBytes: 0)
        let result = SuperpowersService.sorted([a, undated, sameDay, b])
        XCTAssertEqual(result.map(\.fileName),
            ["2026-05-10-aaa.md", "2026-05-10-zzz.md", "2026-05-01-bbb.md", "manual.md"])
    }

    // MARK: - Listing

    func testListGroupsSortsAndSetsAvailable() async throws {
        let root = try makeTempProject()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let listing = await SuperpowersService.list(projectPath: root)
        XCTAssertTrue(listing.available)
        XCTAssertEqual(listing.specs.count, 2)
        XCTAssertEqual(listing.plans.count, 1)
        XCTAssertEqual(listing.specs.first?.date, "2026-05-10")
        XCTAssertFalse(listing.specs.contains { $0.fileName == "notes.txt" })
    }

    func testListMissingFolderIsUnavailable() async {
        let listing = await SuperpowersService.list(projectPath: NSTemporaryDirectory() + "nope-\(UUID().uuidString)")
        XCTAssertFalse(listing.available)
        XCTAssertTrue(listing.specs.isEmpty)
        XCTAssertTrue(listing.plans.isEmpty)
    }

    // MARK: - Helpers

    func makeTempProject() throws -> String {
        let fm = FileManager.default
        let root = NSTemporaryDirectory() + "helm-sp-\(UUID().uuidString)"
        let specs = root + "/docs/superpowers/specs"
        let plans = root + "/docs/superpowers/plans"
        try fm.createDirectory(atPath: specs, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: plans, withIntermediateDirectories: true)
        try "# Alpha\n\nbody".write(toFile: specs + "/2026-05-01-alpha-design.md", atomically: true, encoding: .utf8)
        try "# Beta\n\nbody".write(toFile: specs + "/2026-05-10-beta-design.md", atomically: true, encoding: .utf8)
        try "# Gamma\n\nbody".write(toFile: plans + "/2026-05-05-gamma.md", atomically: true, encoding: .utf8)
        try "ignore".write(toFile: specs + "/notes.txt", atomically: true, encoding: .utf8)
        return root
    }

    // MARK: - Reading

    func testReadRejectsTraversal() async {
        let r = await SuperpowersService.read(projectPath: NSTemporaryDirectory(),
                                              relPath: "docs/superpowers/../secret.md")
        XCTAssertEqual(r, .failure(.invalidPath))
    }

    func testReadRejectsNonMarkdownOrOutsideFolder() async {
        let bad1 = await SuperpowersService.read(projectPath: NSTemporaryDirectory(),
                                                 relPath: "docs/superpowers/specs/x.txt")
        XCTAssertEqual(bad1, .failure(.invalidPath))
        let bad2 = await SuperpowersService.read(projectPath: NSTemporaryDirectory(), relPath: "README.md")
        XCTAssertEqual(bad2, .failure(.invalidPath))
    }

    func testReadReturnsContent() async throws {
        let root = try makeTempProject()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let listing = await SuperpowersService.list(projectPath: root)
        let doc = try XCTUnwrap(listing.specs.first)
        let r = await SuperpowersService.read(projectPath: root, relPath: doc.relPath)
        guard case .success(let text) = r else { return XCTFail("expected success, got \(r)") }
        XCTAssertTrue(text.contains("# Beta"))
    }
}
