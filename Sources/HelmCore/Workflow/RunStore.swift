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

    /// `<runDir>/document.yaml` — the run's definition, persisted beside run.json.
    private var documentURL: URL {
        fileURL.deletingLastPathComponent().appendingPathComponent("document.yaml")
    }

    /// Persist the run's `WorkflowDocument` so rehydration never depends on a mutable, possibly-absent
    /// named workflow source. Creates the run dir if needed.
    public func saveDocument(_ doc: WorkflowDocument) throws {
        let yaml = try WorkflowYAML.encode(doc)
        try FileManager.default.createDirectory(
            at: documentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try yaml.write(to: documentURL, atomically: true, encoding: .utf8)
    }

    /// The run's persisted definition, or `nil` when there is no sidecar (a run predating this change)
    /// or it fails to parse.
    public func loadDocument() -> WorkflowDocument? {
        guard let yaml = try? String(contentsOf: documentURL, encoding: .utf8) else { return nil }
        return try? WorkflowParser.parse(yaml: yaml)
    }
}
