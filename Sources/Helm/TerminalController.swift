import Foundation
import AppKit
import SwiftTerm
import HelmCore

/// Owns the live `claude` terminal views and their running processes, keyed by
/// session id, OUTSIDE the SwiftUI view lifecycle.
///
/// This is what keeps a session alive when you navigate away from a project and
/// back: `view(for:)` starts the process exactly once per session and returns
/// the same `LocalProcessTerminalView` thereafter, so re-hosting the pane never
/// spawns a second `claude`.
@MainActor
final class TerminalController {
    private let registry = TerminalRegistry<LocalProcessTerminalView>()
    private var delegates: [String: ProcessDelegate] = [:]

    /// Invoked (on the main actor) when a tracked session's process exits.
    var onProcessTerminated: ((String, Int32) -> Void)?

    /// Returns the live terminal view for a session, creating and starting the
    /// process the first time it's requested.
    func view(for launch: SessionLaunch) -> LocalProcessTerminalView {
        registry.getOrCreate(launch.sessionID) {
            let terminal = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 480))
            let delegate = ProcessDelegate(sessionID: launch.sessionID) { [weak self] code in
                self?.onProcessTerminated?(launch.sessionID, code)
            }
            terminal.processDelegate = delegate
            self.delegates[launch.sessionID] = delegate
            terminal.startProcess(
                executable: launch.executable,
                args: launch.arguments,
                environment: launch.environmentArray,
                execName: nil,
                currentDirectory: launch.workingDirectory
            )
            return terminal
        }
    }

    func hasView(for sessionID: String) -> Bool { registry.contains(sessionID) }

    /// Terminates and discards a session's terminal (used when closing a tab).
    func terminate(sessionID: String) {
        if let terminal = registry.remove(sessionID) {
            terminal.terminate()
        }
        delegates[sessionID] = nil
    }

    private final class ProcessDelegate: NSObject, LocalProcessTerminalViewDelegate {
        let sessionID: String
        let onTerminated: (Int32) -> Void
        private var fired = false

        init(sessionID: String, onTerminated: @escaping (Int32) -> Void) {
            self.sessionID = sessionID
            self.onTerminated = onTerminated
        }

        func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
        func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

        func processTerminated(source: TerminalView, exitCode: Int32?) {
            guard !fired else { return }
            fired = true
            let code = exitCode ?? 0
            DispatchQueue.main.async { [onTerminated] in onTerminated(code) }
        }
    }
}
