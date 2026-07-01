import XCTest
@testable import HelmCore

final class ArtifactStoreTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("helm-art-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("docs/specs"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func touch(_ relative: String, modified: Date) throws -> URL {
        let url = root.appendingPathComponent(relative)
        try Data().write(to: url)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        return url
    }

    func testResolvesNewestFileMatchingGlobWithinWindow() throws {
        let windowStart = Date()
        _ = try touch("docs/specs/old.md", modified: windowStart.addingTimeInterval(-100))
        let newer = try touch("docs/specs/2026-07-01-x-design.md",
                              modified: windowStart.addingTimeInterval(10))
        let store = ArtifactStore(projectRoot: root)
        let resolved = try store.resolveOutputs(
            ["spec": "docs/specs/*-design.md"], since: windowStart)
        XCTAssertEqual(resolved["spec"], newer.path)
    }

    func testMissingOutputThrows() {
        let store = ArtifactStore(projectRoot: root)
        XCTAssertThrowsError(
            try store.resolveOutputs(["spec": "docs/specs/*-design.md"], since: Date()))
    }

    func testFileOlderThanWindowIsIgnored() throws {
        let windowStart = Date()
        _ = try touch("docs/specs/2026-06-01-old-design.md",
                      modified: windowStart.addingTimeInterval(-50))
        let store = ArtifactStore(projectRoot: root)
        XCTAssertThrowsError(
            try store.resolveOutputs(["spec": "docs/specs/*-design.md"], since: windowStart))
    }
}
