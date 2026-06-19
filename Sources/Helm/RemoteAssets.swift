import Foundation
import HelmCore

/// Vendors the xterm.js library (terminal emulator for the phone web app) by
/// downloading pinned versions once to app support, then caching. Served by
/// RemoteServer to the phone — no per-load CDN dependency.
enum RemoteAssets {
    private static var vendorDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Helm/vendor", isDirectory: true)
    }

    static let xtermJS = load("xterm.js", "https://cdn.jsdelivr.net/npm/xterm@5.3.0/lib/xterm.js")
    static let xtermCSS = load("xterm.css", "https://cdn.jsdelivr.net/npm/xterm@5.3.0/css/xterm.css")
    static let xtermFitJS = load("xterm-addon-fit.js", "https://cdn.jsdelivr.net/npm/xterm-addon-fit@0.8.0/lib/xterm-addon-fit.js")

    private static func load(_ name: String, _ url: String) -> String? {
        let path = vendorDir.appendingPathComponent(name)
        if let data = try? Data(contentsOf: path), !data.isEmpty,
           let s = String(data: data, encoding: .utf8) { return s }
        try? FileManager.default.createDirectory(at: vendorDir, withIntermediateDirectories: true)
        let curl = ["/usr/bin/curl", "/opt/homebrew/bin/curl"]
            .first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/curl"
        _ = ProcessRunner.run(executable: curl, arguments: ["-fsSL", url, "-o", path.path])
        guard let data = try? Data(contentsOf: path), !data.isEmpty,
              let s = String(data: data, encoding: .utf8) else { return nil }
        return s
    }
}
