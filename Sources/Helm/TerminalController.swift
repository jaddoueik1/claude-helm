import Foundation
import AppKit
import SwiftTerm
import HelmCore

/// Owns the live `claude` sessions (each a `SessionIO` wrapping a PTY), keyed by
/// session id, OUTSIDE the SwiftUI view lifecycle.
///
/// `view(for:)` starts the process exactly once per session and returns the same
/// terminal view thereafter (so re-hosting the pane never spawns a second
/// `claude`). `sessionIO(for:)` exposes the session to the remote server so a
/// phone can attach to the same live PTY.
@MainActor
final class TerminalController {
    private let registry = TerminalRegistry<SessionIO>()

    /// Invoked (on the main actor) when a tracked session's process exits.
    var onProcessTerminated: ((String, Int32) -> Void)?
    /// Invoked (on the main actor) when a session's terminal link is clicked.
    var onOpenLink: ((UUID /* projectID */, URL) -> Void)?
    /// Invoked (on the main actor) when a session emits a new dev-server URL.
    var onDetectServer: ((UUID /* projectID */, URL) -> Void)?

    /// The live session for an id (for the remote server to attach to).
    func sessionIO(for sessionID: String) -> SessionIO? { registry.get(sessionID) }

    /// Returns the live terminal view for a session, creating and starting the
    /// process the first time it's requested.
    func view(for launch: SessionLaunch) -> NSView {
        sessionIO(launch: launch).terminalView
    }

    /// Returns (creating if needed) the SessionIO for a launch.
    @discardableResult
    func sessionIO(launch: SessionLaunch) -> SessionIO {
        registry.getOrCreate(launch.sessionID) {
            let io = SessionIO(launch: launch)
            io.onTerminated = { [weak self] code in
                self?.onProcessTerminated?(launch.sessionID, code)
            }
            io.onOpenLink = { [weak self] url in
                self?.onOpenLink?(launch.projectID, url)
            }
            io.onDetectServer = { [weak self] url in
                self?.onDetectServer?(launch.projectID, url)
            }
            return io
        }
    }

    func hasView(for sessionID: String) -> Bool { registry.contains(sessionID) }

    /// Terminates and discards a session (used when closing a tab).
    func terminate(sessionID: String) {
        registry.remove(sessionID)?.terminate()
    }
}
