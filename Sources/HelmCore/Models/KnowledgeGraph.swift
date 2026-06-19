import Foundation

/// State of a space's knowledge graph.
public struct KGStatus: Sendable, Equatable {
    public var nodes: Int
    public var edges: Int
    public var projectCount: Int
    public var builtAt: Date?

    public init(nodes: Int = 0, edges: Int = 0, projectCount: Int = 0, builtAt: Date? = nil) {
        self.nodes = nodes
        self.edges = edges
        self.projectCount = projectCount
        self.builtAt = builtAt
    }

    public var isBuilt: Bool { builtAt != nil && nodes > 0 }
}

/// Outcome of a build attempt.
public struct KGBuildResult: Sendable {
    public var success: Bool
    public var status: KGStatus
    public var message: String

    public init(success: Bool, status: KGStatus, message: String) {
        self.success = success
        self.status = status
        self.message = message
    }
}
