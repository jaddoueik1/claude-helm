import SwiftUI
import HelmCore

/// Maps engine status enums + provenance to the app's visual language.
enum WorkflowStatus {
    static func color(_ s: NodeRunStatus) -> Color {
        switch s {
        case .succeeded: return Theme.running          // green
        case .running:   return Theme.accent           // violet
        case .awaitingGate, .proposed: return Theme.warn   // amber
        case .failed:    return Theme.danger           // red
        case .pending, .blocked, .skipped: return Theme.textTertiary
        }
    }

    static func label(_ s: NodeRunStatus) -> String {
        switch s {
        case .succeeded: return "done"
        case .running: return "running"
        case .awaitingGate: return "awaiting gate"
        case .proposed: return "proposed"
        case .failed: return "failed"
        case .pending: return "pending"
        case .blocked: return "blocked"
        case .skipped: return "skipped"
        }
    }

    static func runColor(_ s: RunStatus) -> Color {
        switch s {
        case .running: return Theme.accent
        case .paused: return Theme.warn
        case .succeeded: return Theme.running
        case .failed: return Theme.danger
        case .cancelled: return Theme.textTertiary
        case .completedWithSkips: return Theme.warn
        }
    }

    static func runLabel(_ s: RunStatus) -> String {
        switch s {
        case .running: return "running"
        case .paused: return "paused"
        case .succeeded: return "done"
        case .failed: return "failed"
        case .cancelled: return "cancelled"
        case .completedWithSkips: return "done · skips"
        }
    }

    static func badge(_ l: ParamLayer) -> String {
        switch l { case .node: return "·node"; case .workflow: return "·wf"; case .builtIn: return "·default" }
    }
}
