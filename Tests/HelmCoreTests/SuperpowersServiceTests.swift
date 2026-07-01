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
}
