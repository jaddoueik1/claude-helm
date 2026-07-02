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
}
