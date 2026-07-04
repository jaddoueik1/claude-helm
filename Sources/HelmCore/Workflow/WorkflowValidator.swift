import Foundation

/// Pure validation for a ``WorkflowDocument``. Returns *all* problems (the parser
/// throws only the first). Extracted from `WorkflowParser.validate`, preserving its
/// rules and message strings so the authoring form and the parser enforce identical rules.
public enum WorkflowValidator {
    public static func validate(_ doc: WorkflowDocument) -> [WorkflowError] {
        var errors: [WorkflowError] = []

        if doc.name.isEmpty { errors.append(.validation("workflow name is required")) }

        var ids = Set<String>()
        for node in doc.nodes {
            if node.id.isEmpty {
                // Skip this node's other per-node rules so we never interpolate a
                // blank id (which would render as "node  needs a skill or prompt").
                errors.append(.validation("node id is required"))
                continue
            }
            if !ids.insert(node.id).inserted {
                errors.append(.validation("duplicate node id: \(node.id)"))
            }
            if node.type == .session && node.recipe.skill == nil && node.recipe.promptTemplate == nil {
                errors.append(.validation("node \(node.id) needs a skill or prompt"))
            }
        }

        for node in doc.nodes where !node.id.isEmpty {
            for dep in node.needs where !ids.contains(dep) {
                errors.append(.validation("node \(node.id) needs unknown node: \(dep)"))
            }
        }

        // Build defensively with `uniquingKeysWith` — duplicate ids must not trap here.
        let outputsByNode = Dictionary(
            doc.nodes.map { ($0.id, Set($0.outputs.keys)) },
            uniquingKeysWith: { first, _ in first }
        )
        for node in doc.nodes where !node.id.isEmpty {
            if node.type == .orchestrator {
                errors.append(.validation("node \(node.id): node type '\(node.type.rawValue)' is not supported in this version"))
            }
            if node.type == .workflow && (node.workflowRef ?? "").isEmpty {
                errors.append(.validation("node \(node.id): a workflow node needs a 'workflow' name"))
            }
            if node.type != .workflow && node.workflowRef != nil {
                errors.append(.validation("node \(node.id): 'workflow' is only valid on a workflow node"))
            }
            if node.gate == .conditional {
                errors.append(.validation("node \(node.id): 'conditional' gate is not supported in this version"))
            }
            for (inputName, binding) in node.inputs {
                let parts = binding.from.split(separator: ".", maxSplits: 1).map(String.init)
                if parts.count != 2 || outputsByNode[parts[0]]?.contains(parts[1]) != true {
                    errors.append(.validation("node \(node.id) input '\(inputName)' binds to unknown output: \(binding.from)"))
                }
            }
        }

        return errors
    }
}
