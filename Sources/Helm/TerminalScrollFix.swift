import AppKit
import SwiftTerm

/// Makes the local SwiftTerm terminals scrollable while a mouse-aware TUI is running.
///
/// SwiftTerm's `scrollWheel` only ever scrolls its *local* scrollback buffer — which
/// is empty in the alternate screen buffer — and never forwards the wheel to the
/// application. So while Claude's full-screen TUI runs (alternate screen + mouse
/// reporting) the wheel does nothing. SwiftTerm seals `scrollWheel` (`public override`,
/// not `open`), so we can't subclass it; instead we intercept scroll-wheel events with
/// a local event monitor.
///
/// When the wheel is over a terminal whose app has enabled mouse reporting, we forward
/// it as mouse-wheel button events (which `Terminal.sendEvent` routes to the PTY) and
/// swallow the event. Otherwise we let it through untouched, so a plain shell keeps
/// SwiftTerm's normal local scrollback. Non-terminal scroll areas are never affected.
enum TerminalScrollFix {
    private static var monitor: Any?

    /// Installs the process-wide scroll-wheel monitor once. Idempotent; call on the main thread.
    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            handle(event) ? nil : event
        }
    }

    /// Returns true if the event was handled (forwarded to a terminal) and should be swallowed.
    private static func handle(_ event: NSEvent) -> Bool {
        guard event.deltaY != 0,
              let window = event.window,
              let hit = window.contentView?.hitTest(event.locationInWindow)
        else { return false }

        // Find the SwiftTerm view in the hit view's ancestry.
        var view: NSView? = hit
        var termView: TerminalView?
        while let cur = view {
            if let t = cur as? TerminalView { termView = t; break }
            view = cur.superview
        }
        guard let termView, termView.allowMouseReporting, let term = termView.terminal else { return false }

        // Plain shell / no mouse reporting → leave it to SwiftTerm's local scrollback.
        if case .off = term.mouseMode { return false }

        // Forward as mouse-wheel button events (4 = up, 5 = down). `encodeButton` maps
        // those to 64/65 and `sendEvent` emits the app's negotiated mouse protocol,
        // routing the bytes to the PTY via the terminal's delegate.
        let button = event.deltaY > 0 ? 4 : 5
        let flags = term.encodeButton(
            button: button, release: false,
            shift: event.modifierFlags.contains(.shift),
            meta: event.modifierFlags.contains(.option),
            control: event.modifierFlags.contains(.control))

        // Report the wheel at the cell under the pointer (clamped into range).
        let p = termView.convert(event.locationInWindow, from: nil)
        let cols = max(1, term.cols)
        let rows = max(1, term.rows)
        let cw = termView.bounds.width / CGFloat(cols)
        let ch = termView.bounds.height / CGFloat(rows)
        let col = min(max(0, cw > 0 ? Int(p.x / cw) : 0), cols - 1)
        let row = min(max(0, ch > 0 ? Int((termView.bounds.height - p.y) / ch) : 0), rows - 1)

        let notches = max(1, min(4, Int(abs(event.deltaY).rounded(.up))))
        for _ in 0 ..< notches {
            term.sendEvent(buttonFlags: flags, x: col, y: row)
        }
        return true
    }
}
