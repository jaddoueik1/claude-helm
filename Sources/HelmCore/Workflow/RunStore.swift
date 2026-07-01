import Foundation

/// Persists a ``WorkflowRun`` to `<runDir>/run.json`. Mirrors `WorkspaceStore`'s
/// JSON + ISO-8601 + atomic-write conventions.
public struct RunStore {
    private let fileURL: URL
    public init(runDir: URL) { self.fileURL = runDir.appendingPathComponent("run.json") }

    public func save(_ run: WorkflowRun) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(run)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
    }

    public func load() throws -> WorkflowRun {
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(WorkflowRun.self, from: data)
    }
}
