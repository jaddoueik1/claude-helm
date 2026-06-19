import SwiftUI
import AppKit
import SwiftTerm
import HelmCore

/// Hosts a live `claude` terminal in SwiftUI.
///
/// The terminal view and its process are owned by `AppState.terminals`, not by
/// this representable. `makeNSView` returns a fresh container and re-parents the
/// long-lived terminal into it, so navigating away and back re-hosts the SAME
/// running session instead of spawning a new one.
struct TerminalPane: NSViewRepresentable {
    @Environment(AppState.self) private var app
    let launch: SessionLaunch

    func makeNSView(context: Context) -> NSView {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 480))
        container.autoresizingMask = [.width, .height]
        host(terminalInto: container)
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        host(terminalInto: nsView)
    }

    private func host(terminalInto container: NSView) {
        let terminal = app.terminals.view(for: launch)
        if terminal.superview !== container {
            terminal.removeFromSuperview()
            terminal.frame = container.bounds
            terminal.autoresizingMask = [.width, .height]
            container.addSubview(terminal)
        }
        // A re-hosted terminal must repaint its existing buffer and reclaim focus,
        // otherwise navigating to a live session can show a blank, dead pane.
        terminal.needsDisplay = true
        DispatchQueue.main.async {
            terminal.window?.makeFirstResponder(terminal)
        }
    }
}
