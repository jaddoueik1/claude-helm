import XCTest
@testable import HelmCore

@MainActor
final class WorkspaceStoreTests: XCTestCase {
    private func tempURL() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("helm-ws-\(UUID().uuidString).json")
    }

    func testAddSpaceAndProjectPersistAcrossReload() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }

        let store = WorkspaceStore(fileURL: url)
        let space = store.addSpace(name: "Freelance", symbol: "briefcase")
        store.addProject(path: "/tmp/proj-a", toSpace: space.id, name: "Proj A")

        // Reload from the same file: data should survive.
        let reloaded = WorkspaceStore(fileURL: url)
        XCTAssertEqual(reloaded.spaces.count, 1)
        XCTAssertEqual(reloaded.spaces.first?.name, "Freelance")
        XCTAssertEqual(reloaded.spaces.first?.symbol, "briefcase")
        XCTAssertEqual(reloaded.spaces.first?.projects.first?.name, "Proj A")
        XCTAssertEqual(reloaded.spaces.first?.projects.first?.path, "/tmp/proj-a")
    }

    func testProjectNameDefaultsToLastPathComponent() {
        let store = WorkspaceStore(fileURL: tempURL())
        let space = store.addSpace(name: "S")
        let project = store.addProject(path: "/Users/x/Workspace/medryx", toSpace: space.id)
        XCTAssertEqual(project?.name, "medryx")
    }

    func testDuplicatePathInSameSpaceRejected() {
        let store = WorkspaceStore(fileURL: tempURL())
        let space = store.addSpace(name: "S")
        XCTAssertNotNil(store.addProject(path: "/tmp/dup", toSpace: space.id))
        XCTAssertNil(store.addProject(path: "/tmp/dup", toSpace: space.id))
        XCTAssertEqual(store.spaces.first?.projects.count, 1)
    }

    func testRemoveProject() {
        let store = WorkspaceStore(fileURL: tempURL())
        let space = store.addSpace(name: "S")
        let project = store.addProject(path: "/tmp/p", toSpace: space.id)!
        store.removeProject(id: project.id)
        XCTAssertEqual(store.allProjects.count, 0)
    }

    func testRemoveSpaceRemovesItsProjects() {
        let store = WorkspaceStore(fileURL: tempURL())
        let space = store.addSpace(name: "S")
        store.addProject(path: "/tmp/p", toSpace: space.id)
        store.removeSpace(id: space.id)
        XCTAssertTrue(store.spaces.isEmpty)
        XCTAssertTrue(store.allProjects.isEmpty)
    }

    func testUpdateSpaceSetsNameAndDescription() {
        let store = WorkspaceStore(fileURL: tempURL())
        let space = store.addSpace(name: "S")
        store.updateSpace(id: space.id, name: "Renamed", description: "A longer note about this space.")
        XCTAssertEqual(store.spaces.first?.name, "Renamed")
        XCTAssertEqual(store.spaces.first?.description, "A longer note about this space.")
    }

    func testUpdateSpaceTrimsAndNilsEmptyDescription() {
        let store = WorkspaceStore(fileURL: tempURL())
        let space = store.addSpace(name: "S")
        store.updateSpace(id: space.id, name: "  Renamed  ", description: "   ")
        XCTAssertEqual(store.spaces.first?.name, "Renamed")
        XCTAssertNil(store.spaces.first?.description)
    }

    func testUpdateSpaceIsNoOpForUnknownID() {
        let store = WorkspaceStore(fileURL: tempURL())
        store.updateSpace(id: UUID(), name: "X", description: nil)
        XCTAssertTrue(store.spaces.isEmpty)
    }

    func testUpdateProjectSetsNameAndDescription() {
        let store = WorkspaceStore(fileURL: tempURL())
        let space = store.addSpace(name: "S")
        let project = store.addProject(path: "/tmp/p", toSpace: space.id)!
        store.updateProject(id: project.id, name: "Renamed", description: "Notes here.")
        XCTAssertEqual(store.allProjects.first?.name, "Renamed")
        XCTAssertEqual(store.allProjects.first?.description, "Notes here.")
    }

    func testUpdateProjectTrimsAndNilsEmptyDescription() {
        let store = WorkspaceStore(fileURL: tempURL())
        let space = store.addSpace(name: "S")
        let project = store.addProject(path: "/tmp/p", toSpace: space.id)!
        store.updateProject(id: project.id, name: "  Renamed  ", description: "  \n  ")
        XCTAssertEqual(store.allProjects.first?.name, "Renamed")
        XCTAssertNil(store.allProjects.first?.description)
    }

    func testUpdateProjectIsNoOpForUnknownID() {
        let store = WorkspaceStore(fileURL: tempURL())
        let space = store.addSpace(name: "S")
        store.addProject(path: "/tmp/p", toSpace: space.id)
        store.updateProject(id: UUID(), name: "X", description: nil)
        XCTAssertEqual(store.allProjects.first?.name, "p")
    }

    func testEmptyFileLoadsEmpty() {
        let store = WorkspaceStore(fileURL: tempURL())
        XCTAssertTrue(store.spaces.isEmpty)
    }

    func testAddProjectRunsPlatformDetection() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("helm-ws-proj-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try? "".write(to: dir.appendingPathComponent("settings.gradle"), atomically: true, encoding: .utf8)
        try? "".write(to: dir.appendingPathComponent("build.gradle"), atomically: true, encoding: .utf8)

        let store = WorkspaceStore(fileURL: tempURL())
        let space = store.addSpace(name: "S")
        let project = store.addProject(path: dir.path, toSpace: space.id)
        XCTAssertEqual(project?.detectedPlatforms, [.android])
        XCTAssertNotNil(project?.platformDetectedAt)
    }

    func testRescanPlatformUpdatesExistingProject() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("helm-ws-rescan-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = WorkspaceStore(fileURL: tempURL())
        let space = store.addSpace(name: "S")
        let project = store.addProject(path: dir.path, toSpace: space.id)!
        XCTAssertEqual(project.detectedPlatforms, [])

        // Markers appear after the project was already added to Helm.
        try? FileManager.default.createDirectory(
            at: dir.appendingPathComponent("App.xcodeproj"), withIntermediateDirectories: true)

        store.rescanPlatform(id: project.id)
        XCTAssertEqual(store.spaces.first?.projects.first?.detectedPlatforms, [.ios])
    }

    func testBackfillPlatformDetectionFillsNeverScannedProjects() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("helm-ws-backfill-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(
            at: dir.appendingPathComponent("App.xcodeproj"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Hand-write a workspace.json in the pre-feature shape: no detectedPlatforms key at all.
        let json = """
        {
            "version": 1,
            "spaces": [
                {
                    "id": "11111111-1111-1111-1111-111111111111",
                    "name": "S",
                    "symbol": "folder",
                    "projects": [
                        {
                            "id": "22222222-2222-2222-2222-222222222222",
                            "name": "Proj",
                            "path": "\(dir.path)",
                            "addedAt": "2026-01-01T00:00:00Z"
                        }
                    ]
                }
            ]
        }
        """
        let url = tempURL()
        try json.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        let store = WorkspaceStore(fileURL: url)
        XCTAssertNil(store.spaces.first?.projects.first?.detectedPlatforms)

        store.backfillPlatformDetection()
        XCTAssertEqual(store.spaces.first?.projects.first?.detectedPlatforms, [.ios])
    }

    func testBackfillPlatformDetectionSkipsAlreadyScannedProjects() throws {
        // Directory now has Android markers, but the saved project already has an EMPTY
        // (not nil) detectedPlatforms — i.e. it was already scanned once and found nothing.
        // Backfill must leave it alone; that's what rescan is for.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("helm-ws-backfill-skip-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? "".write(to: dir.appendingPathComponent("settings.gradle"), atomically: true, encoding: .utf8)
        try? "".write(to: dir.appendingPathComponent("build.gradle"), atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: dir) }

        let json = """
        {
            "version": 1,
            "spaces": [
                {
                    "id": "11111111-1111-1111-1111-111111111111",
                    "name": "S",
                    "symbol": "folder",
                    "projects": [
                        {
                            "id": "22222222-2222-2222-2222-222222222222",
                            "name": "Proj",
                            "path": "\(dir.path)",
                            "addedAt": "2026-01-01T00:00:00Z",
                            "detectedPlatforms": [],
                            "platformDetectedAt": "2026-01-01T00:00:00Z"
                        }
                    ]
                }
            ]
        }
        """
        let url = tempURL()
        try json.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        let store = WorkspaceStore(fileURL: url)
        store.backfillPlatformDetection()
        XCTAssertEqual(store.spaces.first?.projects.first?.detectedPlatforms, [])
    }

    func testBackfillPlatformDetectionSkipsMissingDirectories() throws {
        // Never-scanned project whose directory doesn't currently exist (e.g. an unmounted
        // drive) — backfill must leave it `nil` so a later launch can retry.
        let missingPath = "/tmp/helm-does-not-exist-\(UUID().uuidString)"
        let json = """
        {
            "version": 1,
            "spaces": [
                {
                    "id": "11111111-1111-1111-1111-111111111111",
                    "name": "S",
                    "symbol": "folder",
                    "projects": [
                        {
                            "id": "22222222-2222-2222-2222-222222222222",
                            "name": "Proj",
                            "path": "\(missingPath)",
                            "addedAt": "2026-01-01T00:00:00Z"
                        }
                    ]
                }
            ]
        }
        """
        let url = tempURL()
        try json.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        let store = WorkspaceStore(fileURL: url)
        store.backfillPlatformDetection()
        XCTAssertNil(store.spaces.first?.projects.first?.detectedPlatforms)
    }
}
