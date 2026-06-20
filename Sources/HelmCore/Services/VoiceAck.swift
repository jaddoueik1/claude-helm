// Sources/HelmCore/Services/VoiceAck.swift
import Foundation

/// Pure mapping from a (resolved) `VoiceIntent` plus its outcome to a short
/// spoken confirmation. Keeps acknowledgment wording out of the UI/voice layer
/// so it can be unit-tested in isolation.
public enum VoiceAck {
    /// A brief spoken confirmation for `intent`. `ok` is whether the action
    /// succeeded; `detail` is an optional override message for some failures.
    /// Returns "" when nothing should be spoken (e.g. `repeatLast`, which speaks
    /// itself).
    public static func confirm(_ intent: VoiceIntent, ok: Bool, detail: String = "") -> String {
        switch intent {
        case .app(let cmd):
            switch cmd {
            case .openDashboard:
                return "Here's the dashboard."
            case .openOscar:
                return "Opening Oscar."
            case .openProject(let n):
                return ok ? "Opening \(n)." : "I couldn't find a project called \(n)."
            case .openSpace(let n):
                return ok ? "Opening the \(n) space." : "I couldn't find a space called \(n)."
            case .newSpace(let n):
                return ok ? "Created the space \(n)." : "I couldn't create that space."
            case .addProject:
                return ok ? "Added the project." : (detail.isEmpty ? "I couldn't add that folder." : detail)
            case .startSession:
                return ok ? "Starting a new session." : "Open a project first."
            case .stopReading:
                return "Okay, I'll stop."
            case .repeatLast:
                return ""   // the repeat itself speaks
            }
        case .prompt:
            return ok ? "Sent." : "There's no active session. Say, chat with Oscar."
        case .answer:
            return ok ? "Done." : "I don't see a question to answer right now."
        case .none:
            return "Sorry, I didn't catch that."
        }
    }
}
