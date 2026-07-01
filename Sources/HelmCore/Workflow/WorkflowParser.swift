import Foundation
import Yams

public enum WorkflowError: Error, Equatable {
    case parse(String)
    case validation(String)
}

public enum WorkflowParser {
    /// Parse a YAML string into a ``WorkflowDocument``.
    public static func parse(yaml: String) throws -> WorkflowDocument {
        let decoder = YAMLDecoder()
        let doc: WorkflowDocument
        do {
            doc = try decoder.decode(WorkflowDocument.self, from: yaml)
        } catch {
            throw WorkflowError.parse(String(describing: error))
        }
        try validate(doc)
        return doc
    }

    private static func validate(_ doc: WorkflowDocument) throws {
        if let first = WorkflowValidator.validate(doc).first { throw first }
    }
}
