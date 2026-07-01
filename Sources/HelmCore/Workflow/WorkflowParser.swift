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
        guard !doc.name.isEmpty else { throw WorkflowError.validation("workflow name is required") }
        var ids = Set<String>()
        for node in doc.nodes {
            guard !node.id.isEmpty else { throw WorkflowError.validation("node id is required") }
            guard ids.insert(node.id).inserted else {
                throw WorkflowError.validation("duplicate node id: \(node.id)")
            }
            guard node.recipe.skill != nil || node.recipe.promptTemplate != nil else {
                throw WorkflowError.validation("node \(node.id) needs a skill or prompt")
            }
        }
        for node in doc.nodes {
            for dep in node.needs where !ids.contains(dep) {
                throw WorkflowError.validation("node \(node.id) needs unknown node: \(dep)")
            }
        }
        // Phase 1A supports only session nodes with auto/manual gates, and every
        // input binding must resolve to a real "<nodeId>.<declaredOutput>".
        let outputsByNode = Dictionary(uniqueKeysWithValues: doc.nodes.map { ($0.id, Set($0.outputs.keys)) })
        for node in doc.nodes {
            guard node.type == .session else {
                throw WorkflowError.validation("node \(node.id): node type '\(node.type.rawValue)' is not supported in this version")
            }
            guard node.gate != .conditional else {
                throw WorkflowError.validation("node \(node.id): 'conditional' gate is not supported in this version")
            }
            for (inputName, binding) in node.inputs {
                let parts = binding.from.split(separator: ".", maxSplits: 1).map(String.init)
                guard parts.count == 2, let outs = outputsByNode[parts[0]], outs.contains(parts[1]) else {
                    throw WorkflowError.validation("node \(node.id) input '\(inputName)' binds to unknown output: \(binding.from)")
                }
            }
        }
    }
}
