import Foundation

/// A node's cell in the layered-DAG grid. Column = dependency depth (roots at 0);
/// row = stable index among nodes sharing a column.
public struct GridPosition: Equatable, Sendable {
    public let column: Int
    public let row: Int
    public init(column: Int, row: Int) { self.column = column; self.row = row }
}

/// Pure left-to-right layered layout for a workflow DAG. No SwiftUI, no I/O —
/// same input always yields the same positions.
public enum WorkflowGraphLayout {
    public static func layout(nodes: [NodeDef]) -> [String: GridPosition] {
        let needsByID = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0.needs) })

        // column = 1 + max(column of needs); roots = 0. Memoized; cycle-safe via `visiting`.
        var columnByID: [String: Int] = [:]
        var visiting: Set<String> = []
        func column(_ id: String) -> Int {
            if let c = columnByID[id] { return c }
            if visiting.contains(id) { return 0 }   // defensive: parser already rejects cycles
            visiting.insert(id)
            let deps = needsByID[id] ?? []
            let c = deps.isEmpty ? 0 : (deps.map { column($0) }.max() ?? -1) + 1
            visiting.remove(id)
            columnByID[id] = c
            return c
        }

        // row = order of appearance within a column, following `nodes` order for stability.
        var nextRow: [Int: Int] = [:]
        var result: [String: GridPosition] = [:]
        for node in nodes {
            let col = column(node.id)
            let row = nextRow[col, default: 0]
            nextRow[col] = row + 1
            result[node.id] = GridPosition(column: col, row: row)
        }
        return result
    }

    /// The bounding grid (columns × rows) a `layout` occupies. `(0, 0)` for no nodes.
    public static func gridSize(nodes: [NodeDef]) -> (columns: Int, rows: Int) {
        let pos = layout(nodes: nodes)
        guard !pos.isEmpty else { return (0, 0) }
        let columns = (pos.values.map(\.column).max() ?? -1) + 1
        let rows = (pos.values.map(\.row).max() ?? -1) + 1
        return (columns, rows)
    }
}
