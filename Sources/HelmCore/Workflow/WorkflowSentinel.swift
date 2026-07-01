import Foundation

/// Single source of truth for the per-node completion sentinel. The engine injects
/// `instruction(token:)` into a node's prompt; the host matches `line(token:)` in the
/// session's assistant output. Keeping both here guarantees they never drift.
public enum WorkflowSentinel {
    public static func line(token: String) -> String {
        "Task completed, uuid: \(token)"
    }
    public static func instruction(token: String) -> String {
        "When this task is fully complete, end your final message with exactly this "
        + "line and nothing after it:\n" + line(token: token)
    }
}
