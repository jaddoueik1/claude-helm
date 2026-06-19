import Foundation

/// Watches a project's transcript directory and fires a callback whenever its
/// contents change (a new session file appears, or an active session's file
/// grows). Implemented as a lightweight signature poll: it hashes the directory
/// listing plus each file's size and modification date, and notifies on change.
///
/// A poll is used rather than FSEvents because it reliably catches in-place
/// appends to the active session file (the common case for live review) without
/// the concurrency hazards of the FSEvents C callback.
public final class TranscriptWatcher: @unchecked Sendable {
    private let directory: URL
    private let interval: TimeInterval
    private let onChange: @Sendable () -> Void
    private let queue = DispatchQueue(label: "com.helm.transcriptwatcher")
    private var timer: DispatchSourceTimer?
    private var lastSignature: String = ""

    public init(directory: URL, interval: TimeInterval = 1.5, onChange: @escaping @Sendable () -> Void) {
        self.directory = directory
        self.interval = interval
        self.onChange = onChange
    }

    public func start() {
        queue.async { [weak self] in
            guard let self else { return }
            self.lastSignature = self.currentSignature()
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now() + self.interval, repeating: self.interval)
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                let signature = self.currentSignature()
                if signature != self.lastSignature {
                    self.lastSignature = signature
                    self.onChange()
                }
            }
            self.timer = timer
            timer.resume()
        }
    }

    public func stop() {
        queue.async { [weak self] in
            self?.timer?.cancel()
            self?.timer = nil
        }
    }

    deinit {
        timer?.cancel()
    }

    /// A cheap fingerprint of the directory's transcript files.
    private func currentSignature() -> String {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]
        ) else {
            return "missing"
        }
        let parts = entries
            .filter { $0.pathExtension == "jsonl" }
            .map { url -> String in
                let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                let size = values?.fileSize ?? 0
                let mtime = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
                return "\(url.lastPathComponent):\(size):\(mtime)"
            }
            .sorted()
        return parts.joined(separator: "|")
    }
}
