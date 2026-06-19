import Foundation

/// Manages an ngrok tunnel that exposes the local Helm server to a public HTTPS
/// URL. The tunnel connects OUTBOUND from this Mac to ngrok, then forwards to
/// localhost — so it bypasses the inbound firewall entirely and works from
/// anywhere (over HTTPS, so the pairing token is encrypted in transit).
@MainActor
final class NgrokTunnel {
    private var process: Process?
    private(set) var publicURL: String?
    private(set) var lastError: String?

    /// Path to the `ngrok` binary, if found.
    var ngrokPath: String?

    var isRunning: Bool { process?.isRunning ?? false }

    /// Starts `ngrok http <port>` and resolves the public URL via ngrok's local
    /// API. Calls `completion` with the URL (or nil on failure).
    func start(port: UInt16, environment: [String: String], completion: @escaping (String?) -> Void) {
        guard let ngrok = ngrokPath else {
            lastError = "ngrok not found"
            completion(nil); return
        }
        stop()

        Task.detached(priority: .userInitiated) {
            // ngrok's free tier allows only ONE agent session — kill any strays
            // (orphaned from prior runs) so ours can establish a tunnel.
            NgrokTunnel.killStrayAgents()

            let process = Process()
            process.executableURL = URL(fileURLWithPath: ngrok)
            process.arguments = ["http", "\(port)", "--log=stdout"]
            process.environment = environment
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                await MainActor.run {
                    self.lastError = "could not launch ngrok: \(error.localizedDescription)"
                    completion(nil)
                }
                return
            }
            await MainActor.run { self.process = process }

            for _ in 0..<40 {
                if let url = NgrokTunnel.fetchPublicURL() {
                    await MainActor.run { self.publicURL = url; completion(url) }
                    return
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            await MainActor.run {
                self.lastError = "ngrok started but no tunnel URL appeared (authtoken set?)"
                completion(nil)
            }
        }
    }

    func stop() {
        process?.terminate()
        process = nil
        publicURL = nil
    }

    /// Kills any ngrok agents (including orphans from prior runs) so only one
    /// session exists. Blocking but fast.
    nonisolated static func killStrayAgents() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        p.arguments = ["-f", "ngrok http"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
        // Give ngrok's cloud a moment to release the old session.
        Thread.sleep(forTimeInterval: 1.5)
    }

    /// Reads the public URL from ngrok's local agent API (127.0.0.1:4040).
    nonisolated static func fetchPublicURL() -> String? {
        guard let url = URL(string: "http://127.0.0.1:4040/api/tunnels"),
              let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tunnels = obj["tunnels"] as? [[String: Any]] else { return nil }
        let https = tunnels.first { ($0["public_url"] as? String)?.hasPrefix("https") == true }
        return (https ?? tunnels.first)?["public_url"] as? String
    }
}
