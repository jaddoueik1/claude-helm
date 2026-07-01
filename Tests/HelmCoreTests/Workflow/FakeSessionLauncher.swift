import Foundation
@testable import HelmCore

/// Records launches and, on demand, writes a fake artifact for a node so the
/// engine's output validation can pass.
final class FakeSessionLauncher {
    private(set) var launches: [NodeLaunch] = []
    let projectRoot: URL
    /// nodeID -> [relativePath] to create when that node launches.
    var artifactsToWrite: [String: [String]] = [:]

    init(projectRoot: URL) { self.projectRoot = projectRoot }

    func record(_ launch: NodeLaunch) {
        launches.append(launch)
        for rel in artifactsToWrite[launch.nodeID] ?? [] {
            let url = projectRoot.appendingPathComponent(rel)
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data("done".utf8).write(to: url)
        }
    }

    func sessionID(forNode nodeID: String) -> String? {
        launches.first { $0.nodeID == nodeID }?.sessionID
    }
}

extension FakeSessionLauncher: SessionLauncher {
    /// The manager launches through the protocol; forward to `record` so the
    /// fake still writes its configured artifacts.
    func launch(_ launch: NodeLaunch) { record(launch) }
}
