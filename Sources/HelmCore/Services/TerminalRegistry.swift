import Foundation

/// A keyed registry of long-lived reference objects (used to own terminal views
/// and their running processes outside the SwiftUI view lifecycle).
///
/// The contract that fixes the "new session on every navigation" bug:
/// `getOrCreate` runs its `make` closure **at most once per key**. Re-hosting a
/// terminal after navigating away and back reuses the existing instance — and
/// therefore the already-running process — instead of starting a new one.
@MainActor
public final class TerminalRegistry<Value: AnyObject> {
    private var storage: [String: Value] = [:]

    public init() {}

    public func get(_ key: String) -> Value? { storage[key] }

    /// Returns the existing value for `key`, or creates and stores one. `make`
    /// is invoked only when no value exists yet for the key.
    @discardableResult
    public func getOrCreate(_ key: String, make: () -> Value) -> Value {
        if let existing = storage[key] { return existing }
        let value = make()
        storage[key] = value
        return value
    }

    /// Removes and returns the value for `key`, if any.
    @discardableResult
    public func remove(_ key: String) -> Value? {
        let value = storage[key]
        storage[key] = nil
        return value
    }

    public func contains(_ key: String) -> Bool { storage[key] != nil }
    public var count: Int { storage.count }
    public var keys: [String] { Array(storage.keys) }
}
