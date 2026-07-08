import Foundation

/// A concrete request to start one node's Claude session. The app layer maps this
/// to `SessionManager.makeNewSessionLaunch` + `TerminalController.getOrCreate`.
public struct NodeLaunch: Sendable, Equatable {
    public var nodeID: String
    public var sessionID: String          // pre-assigned UUID string
    public var prompt: String
    public var systemPrompt: String       // appended via `--append-system-prompt`
    public var params: ParamSet           // fully resolved
    public var workingDirectory: String
    public var completionToken: String

    public init(nodeID: String, sessionID: String, prompt: String, systemPrompt: String = "",
                params: ParamSet, workingDirectory: String, completionToken: String) {
        self.nodeID = nodeID; self.sessionID = sessionID; self.prompt = prompt
        self.systemPrompt = systemPrompt
        self.params = params; self.workingDirectory = workingDirectory
        self.completionToken = completionToken
    }
}

/// A concrete request to start one node's nested workflow run.
public struct SubRunLaunch: Sendable, Equatable {
    public var parentNodeID: String
    public var childRunID: UUID
    public var workflowRef: String
    public var inputs: [String: String]     // resolved `with:` values -> child run inputs
    public var depth: Int                    // this child's depth (parent depth + 1)
    public var chain: [String]              // workflow names root→this child (incl. target)
    public var workingDirectory: String     // = parent run's project root

    public init(parentNodeID: String, childRunID: UUID, workflowRef: String,
                inputs: [String: String], depth: Int, chain: [String], workingDirectory: String) {
        self.parentNodeID = parentNodeID; self.childRunID = childRunID
        self.workflowRef = workflowRef; self.inputs = inputs
        self.depth = depth; self.chain = chain; self.workingDirectory = workingDirectory
    }
}

/// Side effects the engine asks the host to perform.
public enum EngineEffect: Sendable, Equatable {
    case launch(NodeLaunch)
    case startSubRun(SubRunLaunch)
    /// `depth`/`chain` are the ORCHESTRATOR's OWN (unincremented); the manager adds 1 / appends the
    /// team name when it starts the child — unlike `.startSubRun`, which carries the child's values.
    case proposeTeam(nodeID: String, path: String, depth: Int, chain: [String])
    case startProposedRun(nodeID: String, childRunID: UUID, depth: Int, chain: [String])
    case awaitGate(nodeID: String)
    case nodeFailed(nodeID: String, reason: String)
    case finished(success: Bool)
}

/// Events the host feeds back into the engine.
public enum EngineEvent: Sendable, Equatable {
    case sessionCompleted(sessionID: String)
    case subRunFinished(childRunID: UUID, success: Bool)
    case teamProposed(nodeID: String, childRunID: UUID)
    case teamInvalid(nodeID: String, reason: String)
    case reviseTeam(nodeID: String, feedback: String)
    case rejectTeam(nodeID: String)
    case gateApproved(nodeID: String)
    case gateRejected(nodeID: String)
}

/// The seam the app implements to actually run a launch. Defined here so the
/// engine stays pure; the app's concrete launcher lives in a later phase.
public protocol SessionLauncher: AnyObject {
    func launch(_ launch: NodeLaunch)
}

extension WorkflowPermissionMode {
    /// The equivalent live-session ``PermissionMode``. The workflow enum's cases
    /// are a subset of the session enum's, so this is a total, lossless mapping.
    /// Both a real launcher and the test launcher map through here so the two
    /// permission enums never drift apart in more than one place.
    public var sessionMode: PermissionMode {
        switch self {
        case .default: return .default
        case .acceptEdits: return .acceptEdits
        case .plan: return .plan
        case .bypassPermissions: return .bypassPermissions
        }
    }
}
