import Foundation
import AppKit
import Darwin
import SwiftTerm
import HelmCore

/// Owns one `claude` session's PTY headlessly and fans its output to both the
/// local on-screen terminal AND any remote (phone) subscribers, while accepting
/// input from either side. This is what lets a phone share a live session.
final class SessionIO: NSObject, LocalProcessDelegate, TerminalViewDelegate {
    let sessionID: String
    /// The local renderer (hosted by TerminalPane).
    let terminalView: TerminalView

    private var process: LocalProcess!
    private let lock = NSLock()
    private var subscribers: [UUID: (ArraySlice<UInt8>) -> Void] = [:]
    private var ring = [UInt8]()
    private let ringCap = 256 * 1024
    private var cols: UInt16 = 80
    private var rows: UInt16 = 24
    /// The local macOS terminal view's size — restored to the PTY when no phone
    /// is attached, so the Mac display is never left at a phone's dimensions.
    private var localCols: UInt16 = 80
    private var localRows: UInt16 = 24

    var onTerminated: ((Int32) -> Void)?
    private(set) var isRunning = true

    init(launch: SessionLaunch) {
        sessionID = launch.sessionID
        terminalView = TerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 480))
        super.init()
        terminalView.terminalDelegate = self
        process = LocalProcess(delegate: self)
        process.startProcess(
            executable: launch.executable,
            args: launch.arguments,
            environment: launch.environmentArray,
            execName: nil,
            currentDirectory: launch.workingDirectory
        )
    }

    // MARK: - Remote subscribers

    /// Subscribes a remote client. Immediately replays recent output so a phone
    /// joining mid-session sees context. Returns a token to unsubscribe with.
    func subscribe(_ onBytes: @escaping (ArraySlice<UInt8>) -> Void) -> UUID {
        let id = UUID()
        lock.lock()
        let snapshot = ring
        subscribers[id] = onBytes
        lock.unlock()
        if !snapshot.isEmpty { onBytes(snapshot[...]) }
        return id
    }

    func unsubscribe(_ id: UUID) {
        lock.lock(); subscribers[id] = nil; let empty = subscribers.isEmpty; lock.unlock()
        // Last phone left → give the Mac its own size back.
        if empty { applyPTYSize(cols: localCols, rows: localRows) }
    }

    /// Input arriving from a remote client (phone keystrokes).
    func writeRemote(_ text: String) {
        process.send(data: ArraySlice(Array(text.utf8)))
    }

    func terminate() {
        process.terminate()
    }

    /// Recent PTY output as text (ANSI escape codes removed), for prompt
    /// detection / read-aloud cues. Snapshots the ring under the lock.
    func recentText(maxBytes: Int = 8192) -> String {
        lock.lock()
        let bytes = Array(ring.suffix(maxBytes))
        lock.unlock()
        let raw = String(decoding: bytes, as: UTF8.self)
        return Self.stripANSI(raw)
    }

    /// Removes ANSI CSI and OSC escape sequences from terminal output.
    /// (Mirrors `HelmCore.UsageService.stripANSI`, which is module-internal.)
    private static func stripANSI(_ string: String) -> String {
        var result = string
        for pattern in ["\u{1B}\\[[0-9;?]*[ -/]*[@-~]", "\u{1B}\\][^\u{07}]*\u{07}"] {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(result.startIndex..., in: result)
                result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "")
            }
        }
        return result
    }

    /// Resizes the PTY to match a phone's xterm (while it's attached) so Claude's
    /// TUI reflows to the phone width instead of wrapping/garbling.
    func resize(cols: Int, rows: Int) {
        applyPTYSize(cols: UInt16(max(1, min(cols, 1000))), rows: UInt16(max(1, min(rows, 1000))))
    }

    private func applyPTYSize(cols: UInt16, rows: UInt16) {
        self.cols = max(1, cols)
        self.rows = max(1, rows)
        var size = winsize(ws_row: self.rows, ws_col: self.cols, ws_xpixel: 0, ws_ypixel: 0)
        let fd = process.childfd
        if fd >= 0 { _ = ioctl(fd, TIOCSWINSZ, &size) }
    }

    // MARK: - LocalProcessDelegate (PTY output)

    func dataReceived(slice: ArraySlice<UInt8>) {
        let bytes = Array(slice)
        lock.lock()
        ring.append(contentsOf: bytes)
        if ring.count > ringCap { ring.removeFirst(ring.count - ringCap) }
        let subs = Array(subscribers.values)
        lock.unlock()

        DispatchQueue.main.async { [weak self] in
            self?.terminalView.feed(byteArray: bytes[...])
        }
        for sub in subs { sub(bytes[...]) }
    }

    func getWindowSize() -> winsize {
        winsize(ws_row: rows, ws_col: cols, ws_xpixel: 0, ws_ypixel: 0)
    }

    func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        isRunning = false
        let code = exitCode ?? 0
        DispatchQueue.main.async { [weak self] in self?.onTerminated?(code) }
    }

    // MARK: - TerminalViewDelegate (local input + lifecycle)

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        process.send(data: data)
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        localCols = UInt16(max(1, newCols))
        localRows = UInt16(max(1, newRows))
        // The Mac view drives the PTY only when no phone is attached; while a
        // phone is viewing, it owns the size (restored on detach).
        lock.lock(); let hasRemote = !subscribers.isEmpty; lock.unlock()
        if !hasRemote { applyPTYSize(cols: localCols, rows: localRows) }
    }

    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        if let url = URL(string: link) { NSWorkspace.shared.open(url) }
    }
    func bell(source: TerminalView) {}
    func clipboardCopy(source: TerminalView, content: Data) {
        if let s = String(data: content, encoding: .utf8) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(s, forType: .string)
        }
    }
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
