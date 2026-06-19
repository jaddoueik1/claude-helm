import XCTest
@testable import HelmCore

private final class FakeTerminal {
    let id: Int
    init(id: Int) { self.id = id }
}

@MainActor
final class TerminalRegistryTests: XCTestCase {
    /// The core invariant behind the navigation bug fix: re-requesting the same
    /// session reuses the existing instance and does NOT start a new process.
    func testGetOrCreateRunsMakeOncePerKey() {
        let registry = TerminalRegistry<FakeTerminal>()
        var makeCount = 0
        let first = registry.getOrCreate("session-1") { makeCount += 1; return FakeTerminal(id: makeCount) }
        let second = registry.getOrCreate("session-1") { makeCount += 1; return FakeTerminal(id: makeCount) }

        XCTAssertTrue(first === second, "same key must return the same instance")
        XCTAssertEqual(makeCount, 1, "process must be created only once per session")
    }

    func testDifferentKeysGetDifferentInstances() {
        let registry = TerminalRegistry<FakeTerminal>()
        let a = registry.getOrCreate("a") { FakeTerminal(id: 1) }
        let b = registry.getOrCreate("b") { FakeTerminal(id: 2) }
        XCTAssertFalse(a === b)
        XCTAssertEqual(registry.count, 2)
    }

    func testRemoveAllowsRecreation() {
        let registry = TerminalRegistry<FakeTerminal>()
        var makeCount = 0
        _ = registry.getOrCreate("s") { makeCount += 1; return FakeTerminal(id: makeCount) }
        XCTAssertTrue(registry.contains("s"))

        let removed = registry.remove("s")
        XCTAssertNotNil(removed)
        XCTAssertFalse(registry.contains("s"))

        // After removal (closing the tab), a fresh request creates anew.
        _ = registry.getOrCreate("s") { makeCount += 1; return FakeTerminal(id: makeCount) }
        XCTAssertEqual(makeCount, 2)
    }
}
