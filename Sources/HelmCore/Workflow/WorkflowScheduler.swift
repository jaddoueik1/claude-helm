import Foundation

/// Pure DAG logic over a node list.
public enum WorkflowScheduler {
    /// Nodes whose dependencies are all complete and which are not themselves complete.
    /// Throws ``WorkflowError.validation`` if the graph contains a cycle.
    public static func runnable(nodes: [NodeDef], completed: Set<String>) throws -> [NodeDef] {
        try assertAcyclic(nodes)
        return nodes.filter { node in
            !completed.contains(node.id) && node.needs.allSatisfy { completed.contains($0) }
        }
    }

    private static func assertAcyclic(_ nodes: [NodeDef]) throws {
        let deps = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0.needs) })
        var state: [String: Int] = [:]   // 0 = visiting, 1 = done

        func visit(_ id: String) throws {
            if state[id] == 1 { return }
            if state[id] == 0 { throw WorkflowError.validation("cycle detected at node: \(id)") }
            state[id] = 0
            for dep in deps[id] ?? [] { try visit(dep) }
            state[id] = 1
        }
        for node in nodes { try visit(node.id) }
    }
}
