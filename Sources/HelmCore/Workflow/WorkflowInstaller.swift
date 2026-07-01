import Foundation

/// Writes built-in workflows into the global workflows dir if they are absent.
/// Never overwrites a file the user has edited (idempotent, like `HookBridge`).
public struct WorkflowInstaller {
    private let globalDir: URL
    public init(globalDir: URL) { self.globalDir = globalDir }

    /// Returns the URLs it actually wrote this call (empty when all present).
    @discardableResult
    public func installIfNeeded() -> [URL] {
        var written: [URL] = []
        for (name, yaml) in BuiltInWorkflows.all {
            let url = globalDir.appendingPathComponent("\(name).yaml")
            guard !FileManager.default.fileExists(atPath: url.path) else { continue }
            try? FileManager.default.createDirectory(at: globalDir, withIntermediateDirectories: true)
            if (try? yaml.write(to: url, atomically: true, encoding: .utf8)) != nil {
                written.append(url)
            }
        }
        return written
    }
}
