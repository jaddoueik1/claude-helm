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

/// Side effects the engine asks the host to perform.
public enum EngineEffect: Sendable, Equatable {
    case launch(NodeLaunch)
    case awaitGate(nodeID: String)
    case nodeFailed(nodeID: String, reason: String)
    case finished(success: Bool)
}

/// Events the host feeds back into the engine.
public enum EngineEvent: Sendable, Equatable {
    case sessionCompleted(sessionID: String)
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
