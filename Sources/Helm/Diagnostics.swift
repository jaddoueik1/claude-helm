import Foundation

/// Appends diagnostic lines to `/tmp/helm-debug.log`. Temporary instrumentation
/// to pin down transcript/session issues from the running app.
enum Diagnostics {
    private static let url = URL(fileURLWithPath: "/tmp/helm-debug.log")

    static func log(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date()))  \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url, options: .atomic)
        }
    }
}
