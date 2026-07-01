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
    /// Rolling buffer of the current (incomplete) output line, scanned for dev-server URLs.
    private var lineBuffer = [UInt8]()
    private let lineBufferCap = 8192
    /// URLs already reported this session, so we don't re-announce on every reprint.
    private var reportedServers = Set<String>()

    var onTerminated: ((Int32) -> Void)?
    /// Routes a clicked terminal link (set by TerminalController). When unset,
    /// SessionIO falls back to opening the link in the system browser.
    var onOpenLink: ((URL) -> Void)?
    /// Invoked (on the main actor) when a new localhost dev-server URL is seen in output.
    var onDetectServer: ((URL) -> Void)?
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

        scanForServers(bytes)

        DispatchQueue.main.async { [weak self] in
            self?.terminalView.feed(byteArray: bytes[...])
        }
        for sub in subs { sub(bytes[...]) }
    }

    /// Accumulate output into lines; on each completed line, detect dev-server
    /// URLs and report new ones on the main actor.
    private func scanForServers(_ bytes: [UInt8]) {
        var found: [URL] = []
        lock.lock()
        for b in bytes {
            if b == 0x0A || b == 0x0D {        // LF or CR ends a line
                if !lineBuffer.isEmpty {
                    let line = String(decoding: lineBuffer, as: UTF8.self)
                    lineBuffer.removeAll(keepingCapacity: true)
                    for url in LinkClassifier.detectServerURLs(in: line) {
                        if reportedServers.insert(url.absoluteString).inserted {
                            found.append(url)
                        }
                    }
                }
            } else {
                lineBuffer.append(b)
                if lineBuffer.count > lineBufferCap { lineBuffer.removeAll(keepingCapacity: true) }
            }
        }
        lock.unlock()
        guard !found.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            for url in found { self?.onDetectServer?(url) }
        }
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
        guard let url = URL(string: link) else { return }
        if let onOpenLink {
            onOpenLink(url)            // SwiftTerm delegate callbacks arrive on the main thread
        } else {
            NSWorkspace.shared.open(url)
        }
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
