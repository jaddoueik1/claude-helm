import Foundation

public enum RunStatus: String, Codable, Sendable {
    case running, paused, succeeded, failed, cancelled, completedWithSkips
}

public enum NodeRunStatus: String, Codable, Sendable {
    case pending, blocked, running, awaitingGate, proposed, succeeded, failed, skipped
}

/// The execution of a single node within a run.
public struct NodeRun: Codable, Sendable, Equatable {
    public var nodeID: String
    public var status: NodeRunStatus
    public var resolvedParams: ParamSet
    public var sessionIDs: [String]
    public var artifacts: [String: String]   // output name -> absolute path
    public var attempts: Int
    public var startedAt: Date?
    public var endedAt: Date?
    public var error: String?
    public var completionToken: String?
    public var childRunID: UUID?             // the nested run a .workflow node launched (or attempted to)
    public var rejectionFeedback: String?    // latest Revise feedback (orchestrator re-prompt)

    public init(nodeID: String, status: NodeRunStatus = .pending,
                resolvedParams: ParamSet = ParamSet(), sessionIDs: [String] = [],
                artifacts: [String: String] = [:], attempts: Int = 0,
                startedAt: Date? = nil, endedAt: Date? = nil, error: String? = nil,
                completionToken: String? = nil, childRunID: UUID? = nil,
                rejectionFeedback: String? = nil) {
        self.nodeID = nodeID; self.status = status; self.resolvedParams = resolvedParams
        self.sessionIDs = sessionIDs; self.artifacts = artifacts; self.attempts = attempts
        self.startedAt = startedAt; self.endedAt = endedAt; self.error = error
        self.completionToken = completionToken; self.childRunID = childRunID
        self.rejectionFeedback = rejectionFeedback
    }
}

/// A live execution of a workflow.
public struct WorkflowRun: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var workflowName: String
    public var workflowVersion: Int
    /// Absolute path of `.helm/runs/<id>/`.
    public var runDir: String
    public var inputs: [String: String]
    public var status: RunStatus
    public var nodeRuns: [NodeRun]
    public var startedAt: Date
    public var error: String?            // run-level failure reason (e.g. budget exceeded)

    public init(id: UUID, workflowName: String, workflowVersion: Int, runDir: String,
                inputs: [String: String], status: RunStatus = .running,
                nodeRuns: [NodeRun] = [], startedAt: Date = Date(), error: String? = nil) {
        self.id = id; self.workflowName = workflowName; self.workflowVersion = workflowVersion
        self.runDir = runDir; self.inputs = inputs; self.status = status
        self.nodeRuns = nodeRuns; self.startedAt = startedAt; self.error = error
    }

    public func nodeRun(id: String) -> NodeRun? { nodeRuns.first { $0.nodeID == id } }

    public mutating func update(_ nodeID: String, _ mutate: (inout NodeRun) -> Void) {
        guard let idx = nodeRuns.firstIndex(where: { $0.nodeID == nodeID }) else { return }
        mutate(&nodeRuns[idx])
    }
}
