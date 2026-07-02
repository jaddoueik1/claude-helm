import Foundation
import Security
import Swifter
import HelmCore

/// Holds an async result so a synchronous Swifter handler can wait on it.
private final class GitResultBox<T>: @unchecked Sendable { var value: T? }

/// Embedded HTTP + WebSocket server that lets a phone control this Mac's Helm
/// over the network (paired by a token, reachable securely via Tailscale).
/// Serves a mobile web app, a state API, session-start, and a live terminal
/// bridge to `SessionIO`.
@MainActor
final class RemoteServer {
    weak var app: AppState?
    private let server = HttpServer()
    private(set) var isRunning = false
    private(set) var port: UInt16 = 8765

    /// Pairing token the phone must present.
    let token: String

    /// Maps a websocket connection → (sessionID, subscription token) for cleanup.
    private var attachments: [WebSocketSession: (sid: String, sub: UUID)] = [:]
    /// Connections that have authenticated via their first message.
    private var authedWS = Set<WebSocketSession>()
    /// Authenticated event-stream listeners (the PWA's notification channel).
    private var eventSockets = Set<WebSocketSession>()
    private let attachLock = NSLock()
    private let wsWriteQueue = DispatchQueue(label: "com.helm.ws.write")

    init(app: AppState) {
        self.app = app
        // Reuse a stored token only if it's already strong; otherwise regenerate.
        if let saved = UserDefaults.standard.string(forKey: "helm.remote.token"), saved.count >= 24 {
            token = saved
        } else {
            token = RemoteServer.randomToken()
            UserDefaults.standard.set(token, forKey: "helm.remote.token")
        }
        routes()
    }

    /// 26-char token from a CSPRNG (~130 bits of entropy), Crockford-style
    /// alphabet (no ambiguous I/L/O/U) so it's still typeable once.
    static func randomToken() -> String {
        let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ") // 32 chars
        var bytes = [UInt8](repeating: 0, count: 26)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) }
        }
        return String(bytes.map { alphabet[Int($0 & 0x1F)] })
    }

    /// Constant-time string compare to avoid leaking prefix/length via timing.
    static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let ab = Array(a.utf8), bb = Array(b.utf8)
        guard ab.count == bb.count else { return false }
        var diff: UInt8 = 0
        for i in ab.indices { diff |= ab[i] ^ bb[i] }
        return diff == 0
    }

    // MARK: - Lifecycle

    func start(port: UInt16 = 8765) {
        guard !isRunning else { return }
        self.port = port
        do {
            try server.start(port, forceIPv4: false, priority: .userInitiated)
            isRunning = true
        } catch {
            isRunning = false
        }
    }

    func stop() {
        server.stop()
        isRunning = false
    }

    // MARK: - Routes

    /// Builds a response that always sends `Connection: close` + an explicit
    /// Content-Length. Swifter only honors keep-alive when the request sends
    /// `Connection: keep-alive` (Safari omits it), so without this the server
    /// closes the socket while Safari assumes it's reusable → "network
    /// connection lost". `Connection: close` tells the browser to open a fresh
    /// connection per request.
    /// Lightweight request log to diagnose remote/phone issues.
    static func rlog(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date()))  \(message)\n"
        let url = URL(fileURLWithPath: "/tmp/helm-remote-requests.log")
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
        } else { try? Data(line.utf8).write(to: url) }
    }

    /// Runs an async git op to completion from a synchronous Swifter handler.
    /// Safe here: Swifter handlers run off the main thread and GitService dispatches
    /// its work to a background queue, so the wait cannot deadlock the main actor.
    nonisolated static func blocking<T: Sendable>(_ op: @escaping @Sendable () async -> T) -> T {
        let sem = DispatchSemaphore(value: 0)
        let box = GitResultBox<T>()
        Task.detached { box.value = await op(); sem.signal() }
        sem.wait()
        return box.value!
    }

    static func http(_ data: Data, _ contentType: String, status: Int = 200, reason: String = "OK") -> HttpResponse {
        rlog("RESP \(status) \(contentType) \(data.count)b")
        return .raw(status, reason, [
            "Content-Type": contentType,
            "Content-Length": "\(data.count)",
            "Connection": "close",
            "Cache-Control": "no-store",
        ]) { writer in try writer.write(data) }
    }

    private func routes() {
        server.middleware.append { request in
            guard request.path.hasPrefix("/vs/") else { return nil }
            var rel = String(request.path.dropFirst(4))
            if let q = rel.firstIndex(of: "?") { rel = String(rel[..<q]) }
            while rel.hasPrefix("/") { rel = String(rel.dropFirst()) }
            guard RemoteServer.monacoRelOk(rel), let data = RemoteAssets.monacoAsset(rel) else {
                return RemoteServer.http(Data("not found".utf8), "text/plain", status: 404, reason: "Not Found")
            }
            return .raw(200, "OK", [
                "Content-Type": RemoteServer.monacoCT(rel),
                "Content-Length": "\(data.count)",
                "Connection": "close",
                "Cache-Control": "public, max-age=31536000",
            ]) { writer in try writer.write(data) }
        }

        server["/"] = { [weak self] _ in
            RemoteServer.http(Data((self?.pageHTML ?? "").utf8), "text/html; charset=utf-8")
        }
        server["/manifest.webmanifest"] = { _ in
            RemoteServer.http(Data(RemoteServer.manifest.utf8), "application/manifest+json")
        }
        // App icons (same artwork as the macOS app). Rendered on the main thread
        // (AppKit) and cached.
        let icon: (Int) -> ((HttpRequest) -> HttpResponse) = { px in
            { _ in RemoteServer.http(DispatchQueue.main.sync { RemoteIcon.png(size: px) }, "image/png") }
        }
        server["/apple-touch-icon.png"] = icon(180)
        server["/apple-touch-icon-precomposed.png"] = icon(180)
        server["/icon-192.png"] = icon(192)
        server["/icon-512.png"] = icon(512)
        server["/xterm.js"] = { _ in
            RemoteServer.http(Data((RemoteAssets.xtermJS ?? "").utf8), "application/javascript")
        }
        server["/xterm.css"] = { _ in
            RemoteServer.http(Data((RemoteAssets.xtermCSS ?? "").utf8), "text/css")
        }
        server["/xterm-fit.js"] = { _ in
            RemoteServer.http(Data((RemoteAssets.xtermFitJS ?? "").utf8), "application/javascript")
        }
        server["/sw.js"] = { _ in
            RemoteServer.http(Data(RemoteServer.serviceWorkerJS.utf8), "application/javascript")
        }

        server["/api/vapid"] = { [weak self] request in
            guard let self, self.authorized(request) else { return RemoteServer.http(Data("forbidden".utf8), "text/plain", status: 403, reason: "Forbidden") }
            let pub = DispatchQueue.main.sync { self.app?.vapidPublicKeyB64 ?? "" }
            return RemoteServer.http(Data("{\"publicKey\":\"\(pub)\"}".utf8), "application/json")
        }
        server["/api/push/subscribe"] = { [weak self] request in
            guard let self, self.authorized(request) else { return RemoteServer.http(Data("forbidden".utf8), "text/plain", status: 403, reason: "Forbidden") }
            let d = ((try? JSONSerialization.jsonObject(with: Data(request.body))) as? [String: Any]) ?? [:]
            guard let endpoint = d["endpoint"] as? String,
                  let keys = d["keys"] as? [String: Any],
                  let p = keys["p256dh"] as? String, let a = keys["auth"] as? String else {
                return RemoteServer.http(Data("{\"ok\":false}".utf8), "application/json", status: 400, reason: "Bad Request")
            }
            DispatchQueue.main.sync { self.app?.addPushSubscription(PushSubscription(endpoint: endpoint, p256dh: p, auth: a)) }
            return RemoteServer.http(Data("{\"ok\":true}".utf8), "application/json")
        }

        server["/api/state"] = { [weak self] request in
            guard let self, self.authorized(request) else { return RemoteServer.http(Data("forbidden".utf8), "text/plain", status: 403, reason: "Forbidden") }
            let data = DispatchQueue.main.sync { self.app?.remoteStateJSON() ?? Data("{}".utf8) }
            return RemoteServer.http(data, "application/json")
        }

        server["/api/session/new"] = { [weak self] request in
            guard let self, self.authorized(request) else { return RemoteServer.http(Data("forbidden".utf8), "text/plain", status: 403, reason: "Forbidden") }
            let body = String(bytes: request.body, encoding: .utf8) ?? ""
            guard let projectID = RemoteServer.jsonString(body, key: "projectId").flatMap(UUID.init) else {
                return RemoteServer.http(Data("missing projectId".utf8), "text/plain", status: 400, reason: "Bad Request")
            }
            let sid = DispatchQueue.main.sync { self.app?.remoteStartSession(projectID: projectID) }
            guard let sid else {
                return RemoteServer.http(Data("could not start session".utf8), "text/plain", status: 400, reason: "Bad Request")
            }
            return RemoteServer.http(Data("{\"sessionId\":\"\(sid)\"}".utf8), "application/json")
        }

        // Start (or join) a "Chat with Oscar" assistant session in the home dir.
        server["/api/assistant"] = { [weak self] request in
            guard let self, self.authorized(request) else {
                return RemoteServer.http(Data("forbidden".utf8), "text/plain", status: 403, reason: "Forbidden")
            }
            let sid = DispatchQueue.main.sync { self.app?.remoteStartAssistant() }
            guard let sid else {
                return RemoteServer.http(Data("could not start Oscar".utf8), "text/plain", status: 400, reason: "Bad Request")
            }
            return RemoteServer.http(Data("{\"sessionId\":\"\(sid)\"}".utf8), "application/json")
        }

        // Filesystem browser (folders only) for picking a project directory.
        server["/api/browse"] = { [weak self] request in
            guard let self, self.authorized(request) else {
                return RemoteServer.http(Data("forbidden".utf8), "text/plain", status: 403, reason: "Forbidden")
            }
            // Swifter does not percent-decode query values, so decode it here
            // (the client encodeURIComponent()s the path → slashes become %2F).
            let raw = request.queryParams.first { $0.0 == "path" }?.1
            let decoded = raw?.removingPercentEncoding ?? raw
            let path = (decoded?.isEmpty == false) ? decoded! : FileManager.default.homeDirectoryForCurrentUser.path
            return RemoteServer.http(RemoteServer.browseJSON(path: path), "application/json")
        }

        // Workspace management
        server["/api/space/new"] = mutationRoute {  app, b in app.remoteCreateSpace(name: b["name"] as? String ?? "", symbol: b["symbol"] as? String) }
        server["/api/space/rename"] = mutationRoute {  app, b in app.remoteRenameSpace(id: b["id"] as? String ?? "", name: b["name"] as? String ?? "") }
        server["/api/space/delete"] = mutationRoute {  app, b in app.remoteDeleteSpace(id: b["id"] as? String ?? "") }
        server["/api/project/add"] = mutationRoute {  app, b in app.remoteAddProject(spaceID: b["spaceId"] as? String ?? "", path: b["path"] as? String ?? "", name: b["name"] as? String) }
        server["/api/project/remove"] = mutationRoute {  app, b in app.remoteRemoveProject(id: b["id"] as? String ?? "") }

        // Create a folder (single validated component) inside the browsed dir.
        server["/api/mkdir"] = { [weak self] request in
            guard let self, self.authorized(request) else {
                return RemoteServer.http(Data("forbidden".utf8), "text/plain", status: 403, reason: "Forbidden")
            }
            let d = ((try? JSONSerialization.jsonObject(with: Data(request.body))) as? [String: Any]) ?? [:]
            let path = d["path"] as? String ?? ""
            let name = d["name"] as? String ?? ""
            guard !path.isEmpty, RemoteServer.isSafeDirName(name) else {
                return RemoteServer.http(Data("{\"ok\":false}".utf8), "application/json")
            }
            let url = URL(fileURLWithPath: path).appendingPathComponent(name)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            var isDir: ObjCBool = false
            let ok = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
            let obj: [String: Any] = ["ok": ok, "path": url.path]
            let body = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{\"ok\":false}".utf8)
            return RemoteServer.http(body, "application/json")
        }

        // The session id is in the path (not secret). The token is NOT in the
        // URL — the client must send it as the FIRST websocket message, so it
        // never lands in URLs, proxy logs, or browser history.
        server["/ws/term/:id"] = { [weak self] request in
            let sid = request.params[":id"] ?? ""
            let handler = websocket(
                text: { [weak self] ws, text in self?.handleWSText(ws, sessionID: sid, text: text) },
                binary: { _, _ in },
                pong: { _, _ in },
                connected: { _ in },
                disconnected: { [weak self] ws in self?.detach(ws) }
            )
            return handler(request)
        }

        // Foreground notification channel: PWA connects, sends token as first
        // message, then receives attention events as JSON text frames.
        server["/ws/events"] = { [weak self] request in
            let handler = websocket(
                text: { [weak self] ws, text in self?.handleEventsText(ws, text: text) },
                binary: { _, _ in },
                pong: { _, _ in },
                connected: { _ in },
                disconnected: { [weak self] ws in
                    self?.attachLock.lock(); self?.eventSockets.remove(ws); self?.attachLock.unlock()
                }
            )
            return handler(request)
        }

        // Called by the hook when a session needs attention (Notification/Stop).
        server["/internal/attention"] = { [weak self] request in
            guard let self, self.authorized(request) else {
                return RemoteServer.http(Data("forbidden".utf8), "text/plain", status: 403, reason: "Forbidden")
            }
            let d = ((try? JSONSerialization.jsonObject(with: Data(request.body))) as? [String: Any]) ?? [:]
            let event = d["event"] as? String ?? ""
            let cwd = d["cwd"] as? String ?? ""
            let (title, body) = RemoteServer.attentionText(
                event: event, cwd: cwd, message: d["message"] as? String ?? "", last: d["last"] as? String ?? "")
            let payload: [String: Any] = ["type": "attention", "title": title, "body": body,
                                          "event": event, "sessionId": d["session_id"] as? String ?? ""]
            if let json = try? JSONSerialization.data(withJSONObject: payload),
               let str = String(data: json, encoding: .utf8) {
                self.broadcastEvent(str)
            }
            DispatchQueue.main.async {
                self.app?.deliverAttention(title: title, body: body)
            }
            return RemoteServer.http(Data("{\"ok\":true}".utf8), "application/json")
        }

        // Called by the helm_complete MCP tool when a node's task is done.
        server["/internal/complete"] = { [weak self] request in
            guard let self, self.authorized(request) else {
                return RemoteServer.http(Data("forbidden".utf8), "text/plain", status: 403, reason: "Forbidden")
            }
            let d = ((try? JSONSerialization.jsonObject(with: Data(request.body))) as? [String: Any]) ?? [:]
            let token = d["token"] as? String ?? ""
            DispatchQueue.main.async { self.app?.handleWorkflowComplete(token: token) }
            return RemoteServer.http(Data("{\"ok\":true}".utf8), "application/json")
        }

        gitRoutes()
        fileRoutes()
    }

    private func handleEventsText(_ ws: WebSocketSession, text: String) {
        attachLock.lock(); let authed = eventSockets.contains(ws); attachLock.unlock()
        guard !authed else { return }
        if RemoteServer.constantTimeEqual(text, token) {
            attachLock.lock(); eventSockets.insert(ws); attachLock.unlock()
        }
    }

    private func broadcastEvent(_ json: String) {
        attachLock.lock(); let socks = eventSockets; attachLock.unlock()
        for ws in socks { wsWriteQueue.async { ws.writeText(json) } }
    }

    static func attentionText(event: String, cwd: String, message: String, last: String) -> (String, String) {
        let project = cwd.isEmpty ? "Claude" : URL(fileURLWithPath: cwd).lastPathComponent
        if event == "Notification" {
            return (project, message.isEmpty ? "Needs your input" : message)
        }
        let snippet = last.replacingOccurrences(of: "\n", with: " ").prefix(110)
        return (project, snippet.isEmpty ? "Finished — your turn" : "Done: \(snippet)")
    }

    private func gitForbidden() -> HttpResponse {
        RemoteServer.http(Data("forbidden".utf8), "text/plain", status: 403, reason: "Forbidden")
    }

    nonisolated static func monacoRelOk(_ rel: String) -> Bool {
        if rel.isEmpty || rel.hasPrefix("/") || rel.contains("\\") || rel.contains(":") { return false }
        for seg in rel.split(separator: "/", omittingEmptySubsequences: false) {
            if seg.isEmpty || seg == ".." || seg == "." { return false }
            if !seg.allSatisfy({ ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "." || $0 == "_" || $0 == "-" }) { return false }
        }
        return true
    }

    nonisolated static func monacoCT(_ rel: String) -> String {
        if rel.hasSuffix(".js") { return "application/javascript" }
        if rel.hasSuffix(".css") { return "text/css" }
        if rel.hasSuffix(".ttf") { return "font/ttf" }
        if rel.hasSuffix(".json") { return "application/json" }
        if rel.hasSuffix(".svg") { return "image/svg+xml" }
        return "application/octet-stream"
    }

    nonisolated static func sanitize(_ s: String, root: String) -> String {
        guard !root.isEmpty else { return s }
        var out = s.replacingOccurrences(of: root, with: "<project>")
        let canon = URL(fileURLWithPath: root).resolvingSymlinksInPath().path
        if canon != root { out = out.replacingOccurrences(of: canon, with: "<project>") }
        return out
    }

    /// Resolve a project path from its id, on the main actor.
    private func gitPath(_ id: String?) -> String? {
        guard let id, !id.isEmpty else { return nil }
        return DispatchQueue.main.sync { self.app?.remoteProjectPath(id: id) }
    }

    /// Token-gated GET: resolves the project path from `?projectId=` and returns the
    /// JSON produced by `make(path)` (already snake_case-encoded).
    private func gitReadRoute(_ make: @escaping @Sendable (String) async -> Data) -> (HttpRequest) -> HttpResponse {
        return { [weak self] request in
            guard let self else { return RemoteServer.http(Data("forbidden".utf8), "text/plain", status: 403, reason: "Forbidden") }
            guard self.authorized(request) else { return self.gitForbidden() }
            let raw = request.queryParams.first { $0.0 == "projectId" }?.1
            let pid = raw?.removingPercentEncoding ?? raw
            guard let path = self.gitPath(pid) else {
                return RemoteServer.http(Data("{}".utf8), "application/json", status: 404, reason: "Not Found")
            }
            return RemoteServer.http(RemoteServer.blocking { await make(path) }, "application/json")
        }
    }

    /// Token-gated POST: parses the JSON body, resolves the path from `projectId`,
    /// runs `op(path, body)`, returns the GitOpResult as JSON.
    private func gitOpRoute(_ op: @escaping @Sendable (String, [String: Any]) async -> GitOpResult) -> (HttpRequest) -> HttpResponse {
        return { [weak self] request in
            guard let self else { return RemoteServer.http(Data("forbidden".utf8), "text/plain", status: 403, reason: "Forbidden") }
            guard self.authorized(request) else { return self.gitForbidden() }
            let body = ((try? JSONSerialization.jsonObject(with: Data(request.body))) as? [String: Any]) ?? [:]
            guard let path = self.gitPath(body["projectId"] as? String) else {
                return RemoteServer.http(Data("{\"ok\":false,\"stderr\":\"unknown project\"}".utf8), "application/json", status: 404, reason: "Not Found")
            }
            if let f = body["file"] as? String, !GitArg.isSafe(f, isPath: true) {
                return RemoteServer.http(Data("{\"ok\":false,\"stderr\":\"invalid file argument\"}".utf8), "application/json", status: 400, reason: "Bad Request")
            }
            if let n = body["name"] as? String, !GitArg.isSafe(n) {
                return RemoteServer.http(Data("{\"ok\":false,\"stderr\":\"invalid branch name\"}".utf8), "application/json", status: 400, reason: "Bad Request")
            }
            let result = RemoteServer.blocking { await op(path, body) }
            return RemoteServer.http(GitJSON.encode(result), "application/json")
        }
    }

    private func fileReadRoute(_ make: @escaping @Sendable (String, String) async -> Data) -> (HttpRequest) -> HttpResponse {
        return { [weak self] request in
            guard let self else { return RemoteServer.http(Data("forbidden".utf8), "text/plain", status: 403, reason: "Forbidden") }
            guard self.authorized(request) else { return self.gitForbidden() }
            let raw = request.queryParams.first { $0.0 == "projectId" }?.1
            let pid = raw?.removingPercentEncoding ?? raw
            guard let path = self.gitPath(pid) else {
                return RemoteServer.http(Data("{}".utf8), "application/json", status: 404, reason: "Not Found")
            }
            let relRaw = request.queryParams.first { $0.0 == "path" }?.1
            let rel = relRaw?.removingPercentEncoding ?? relRaw ?? ""
            return RemoteServer.http(RemoteServer.blocking { await make(path, rel) }, "application/json")
        }
    }

    private func fileOpRoute(_ op: @escaping @Sendable (String, [String: Any]) async -> FileOpResult) -> (HttpRequest) -> HttpResponse {
        return { [weak self] request in
            guard let self else { return RemoteServer.http(Data("forbidden".utf8), "text/plain", status: 403, reason: "Forbidden") }
            guard self.authorized(request) else { return self.gitForbidden() }
            let body = ((try? JSONSerialization.jsonObject(with: Data(request.body))) as? [String: Any]) ?? [:]
            guard let path = self.gitPath(body["projectId"] as? String) else {
                return RemoteServer.http(Data("{\"ok\":false,\"stderr\":\"unknown project\"}".utf8), "application/json", status: 404, reason: "Not Found")
            }
            var result = RemoteServer.blocking { await op(path, body) }
            result.stderr = RemoteServer.sanitize(result.stderr, root: path)
            return RemoteServer.http(FileJSON.encode(result), "application/json")
        }
    }

    private func fileBodyRoute(_ make: @escaping @Sendable (String, [String: Any]) async -> Data) -> (HttpRequest) -> HttpResponse {
        return { [weak self] request in
            guard let self else { return RemoteServer.http(Data("forbidden".utf8), "text/plain", status: 403, reason: "Forbidden") }
            guard self.authorized(request) else { return self.gitForbidden() }
            let body = ((try? JSONSerialization.jsonObject(with: Data(request.body))) as? [String: Any]) ?? [:]
            guard let path = self.gitPath(body["projectId"] as? String) else {
                return RemoteServer.http(Data("{\"ok\":false,\"stderr\":\"unknown project\"}".utf8), "application/json", status: 404, reason: "Not Found")
            }
            return RemoteServer.http(RemoteServer.blocking { await make(path, body) }, "application/json")
        }
    }

    private func fileRoutes() {
        server["/editor"] = { _ in RemoteServer.http(Data(EditorWebApp.html.utf8), "text/html; charset=utf-8") }
        server["/api/file/tree"] = fileReadRoute { FileJSON.encode(await FileService.listDir(root: $0, rel: $1)) }
        server["/api/file/read"] = fileReadRoute { p, rel in
            var r = await FileService.read(root: p, rel: rel)
            r.stderr = RemoteServer.sanitize(r.stderr, root: p)
            return FileJSON.encode(r)
        }
        server["/api/file/write"] = fileOpRoute { await FileService.write(root: $0, rel: $1["path"] as? String ?? "", content: $1["content"] as? String ?? "") }
        server["/api/file/create"] = fileOpRoute { await FileService.create(root: $0, rel: $1["path"] as? String ?? "", kind: $1["kind"] as? String ?? "file") }
        server["/api/file/rename"] = fileOpRoute { await FileService.rename(root: $0, from: $1["from"] as? String ?? "", to: $1["to"] as? String ?? "") }
        server["/api/file/delete"] = fileOpRoute { await FileService.delete(root: $0, rel: $1["path"] as? String ?? "") }
        server["/api/file/list-all"] = fileReadRoute { p, _ in FileJSON.encode(await FileService.listAll(root: p)) }
        server["/api/file/read-bytes"] = fileReadRoute { p, rel in
            var r = await FileService.readBytes(root: p, rel: rel)
            r.stderr = RemoteServer.sanitize(r.stderr, root: p)
            return FileJSON.encode(r)
        }
        server["/api/file/search"] = fileBodyRoute { p, b in
            FileJSON.encode(await FileService.search(root: p, query: b["query"] as? String ?? "", regex: b["regex"] as? Bool ?? false, caseInsensitive: b["caseInsensitive"] as? Bool ?? false))
        }
        server["/api/file/format"] = fileBodyRoute { p, b in
            var r = await FileService.format(root: p, rel: b["path"] as? String ?? "", content: b["content"] as? String ?? "")
            r.stderr = RemoteServer.sanitize(r.stderr, root: p)
            return FileJSON.encode(r)
        }
    }

    private func gitRoutes() {
        server["/api/git/status"]   = gitReadRoute { GitJSON.encode(await GitService.status(at: $0)) }
        server["/api/git/branches"] = gitReadRoute { GitJSON.encode(await GitService.branches(at: $0)) }
        server["/api/git/log"]      = gitReadRoute { GitJSON.encode(await GitService.log(at: $0, limit: 50)) }
        server["/api/git/stashes"]  = gitReadRoute { GitJSON.encode(await GitService.stashes(at: $0)) }

        // Diff: ?projectId=&file=&staged=1  OR  ?projectId=&sha=…  → {"diff":"…"}
        server["/api/git/diff"] = { [weak self] request in
            guard let self else { return RemoteServer.http(Data("forbidden".utf8), "text/plain", status: 403, reason: "Forbidden") }
            guard self.authorized(request) else { return self.gitForbidden() }
            func q(_ k: String) -> String? { let r = request.queryParams.first { $0.0 == k }?.1; return r?.removingPercentEncoding ?? r }
            guard let path = self.gitPath(q("projectId")) else {
                return RemoteServer.http(Data("{}".utf8), "application/json", status: 404, reason: "Not Found")
            }
            let file = q("file"); let staged = q("staged") == "1"; let sha = q("sha")
            if let f = file, !f.isEmpty, !GitArg.isSafe(f, isPath: true) {
                return RemoteServer.http(Data("{}".utf8), "application/json", status: 400, reason: "Bad Request")
            }
            if let s = sha, !s.isEmpty, !GitArg.isSafe(s) {
                return RemoteServer.http(Data("{}".utf8), "application/json", status: 400, reason: "Bad Request")
            }
            let diff: String = RemoteServer.blocking {
                if let sha, !sha.isEmpty { return await GitService.commitDiff(at: path, sha: sha) }
                return await GitService.diff(at: path, file: file, staged: staged)
            }
            let data = (try? JSONSerialization.data(withJSONObject: ["diff": diff])) ?? Data("{\"diff\":\"\"}".utf8)
            return RemoteServer.http(data, "application/json")
        }

        server["/api/git/stage"]         = gitOpRoute { await GitService.stage(at: $0, file: $1["file"] as? String ?? "") }
        server["/api/git/unstage"]       = gitOpRoute { await GitService.unstage(at: $0, file: $1["file"] as? String ?? "") }
        server["/api/git/stage-all"]     = gitOpRoute { p, _ in await GitService.stageAll(at: p) }
        server["/api/git/unstage-all"]   = gitOpRoute { p, _ in await GitService.unstageAll(at: p) }
        server["/api/git/commit"]        = gitOpRoute { await GitService.commit(at: $0, message: $1["message"] as? String ?? "") }
        server["/api/git/fetch"]         = gitOpRoute { p, _ in await GitService.fetch(at: p) }
        server["/api/git/pull"]          = gitOpRoute { p, _ in await GitService.pull(at: p) }
        server["/api/git/push"]          = gitOpRoute { p, _ in await GitService.push(at: p) }
        server["/api/git/branch/create"] = gitOpRoute { await GitService.createBranch(at: $0, name: $1["name"] as? String ?? "") }
        server["/api/git/branch/switch"] = gitOpRoute { await GitService.switchBranch(at: $0, name: $1["name"] as? String ?? "") }
        server["/api/git/branch/delete"] = gitOpRoute { await GitService.deleteBranch(at: $0, name: $1["name"] as? String ?? "") }
        server["/api/git/stash/save"]    = gitOpRoute { await GitService.stashSave(at: $0, message: $1["message"] as? String) }
        server["/api/git/stash/pop"]     = gitOpRoute { await GitService.stashPop(at: $0, index: $1["index"] as? Int ?? 0) }
        server["/api/git/stash/drop"]    = gitOpRoute { await GitService.stashDrop(at: $0, index: $1["index"] as? Int ?? 0) }
        server["/api/git/discard"]       = gitOpRoute { await GitService.discard(at: $0, file: $1["file"] as? String ?? "", untracked: ($1["untracked"] as? Bool) ?? false) }
        server["/api/git/discard-all"]   = gitOpRoute { p, _ in await GitService.discardAll(at: p) }
        server["/api/git/init"]          = gitOpRoute { p, _ in await GitService.initRepo(at: p) }
    }

    /// Builds a token-gated POST handler that parses the JSON body and runs a
    /// workspace mutation on the main actor, returning `{"ok":true|false}`.
    private func mutationRoute(_ action: @escaping (AppState, [String: Any]) -> Bool) -> (HttpRequest) -> HttpResponse {
        return { [weak self] request in
            guard let self, self.authorized(request) else {
                return RemoteServer.http(Data("forbidden".utf8), "text/plain", status: 403, reason: "Forbidden")
            }
            let dict = ((try? JSONSerialization.jsonObject(with: Data(request.body))) as? [String: Any]) ?? [:]
            let ok = DispatchQueue.main.sync { self.app.map { action($0, dict) } ?? false }
            return RemoteServer.http(Data("{\"ok\":\(ok)}".utf8), "application/json")
        }
    }

    /// First message must be the pairing token; subsequent messages are input.
    private func handleWSText(_ ws: WebSocketSession, sessionID: String, text: String) {
        attachLock.lock(); let authed = authedWS.contains(ws); attachLock.unlock()
        if authed {
            // A resize control message (phone's xterm size) vs. plain input.
            if text.hasPrefix("{\"helm_resize\":"),
               let data = text.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let dims = obj["helm_resize"] as? [Int], dims.count == 2 {
                app?.resizeSession(sessionID: sessionID, cols: dims[0], rows: dims[1])
            } else {
                app?.terminalInput(sessionID: sessionID, text: text)
            }
            return
        }
        guard RemoteServer.constantTimeEqual(text, token) else {
            ws.writeText("unauthorized")
            return
        }
        attachLock.lock(); authedWS.insert(ws); attachLock.unlock()
        RemoteServer.rlog("WS authed + attach session=\(sessionID)")
        attach(ws, sessionID: sessionID)
    }

    // MARK: - WS terminal bridge

    private func attach(_ ws: WebSocketSession, sessionID: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let io = self.app?.ensureSessionIO(sessionID: sessionID) else { return }
            let sub = io.subscribe { [weak ws] bytes in
                guard let ws else { return }
                let arr = Array(bytes)
                self.wsWriteQueue.async { ws.writeBinary(arr) }
            }
            self.attachLock.lock(); self.attachments[ws] = (sessionID, sub); self.attachLock.unlock()
        }
    }

    private func detach(_ ws: WebSocketSession) {
        attachLock.lock()
        let entry = attachments[ws]
        attachments[ws] = nil
        authedWS.remove(ws)
        attachLock.unlock()
        guard let entry else { return }
        DispatchQueue.main.async { [weak self] in
            self?.app?.terminals.sessionIO(for: entry.sid)?.unsubscribe(entry.sub)
        }
    }

    // MARK: - Auth helpers

    /// HTTP auth via the `x-helm-token` header only — never a query string, so
    /// the token doesn't leak into URLs/logs. Constant-time comparison.
    private func authorized(_ request: HttpRequest) -> Bool {
        guard let header = request.headers["x-helm-token"] else { return false }
        return RemoteServer.constantTimeEqual(header, token)
    }

    /// Lists the sub-folders of a directory (folders only, hidden skipped) for
    /// the phone's project-folder picker.
    /// A directory name safe to create as a direct child (no traversal/separators).
    static func isSafeDirName(_ s: String) -> Bool {
        !s.isEmpty && s != "." && s != ".." && !s.contains("/") && !s.contains("\\") && !s.contains("\0")
    }

    static func browseJSON(path: String) -> Data {
        let fm = FileManager.default
        let dir = URL(fileURLWithPath: path).standardizedFileURL
        var entries: [[String: String]] = []
        if let contents = try? fm.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for url in contents {
                let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                if isDir { entries.append(["name": url.lastPathComponent, "path": url.path]) }
            }
        }
        entries.sort { ($0["name"] ?? "").localizedCaseInsensitiveCompare($1["name"] ?? "") == .orderedAscending }
        var obj: [String: Any] = ["path": dir.path, "entries": entries]
        if dir.path != "/" { obj["parent"] = dir.deletingLastPathComponent().path }
        return (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
    }

    static func jsonString(_ body: String, key: String) -> String? {
        guard let data = body.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj[key] as? String
    }

    // MARK: - Web app

    static let serviceWorkerJS = """
    self.addEventListener('install', e => self.skipWaiting());
    self.addEventListener('activate', e => e.waitUntil(self.clients.claim()));
    self.addEventListener('push', e => {
      let d = { title: 'Helm', body: 'A session needs you' };
      try { d = e.data.json(); } catch (_) {}
      e.waitUntil(self.registration.showNotification(d.title || 'Helm', {
        body: d.body || '', tag: 'helm-attention', renotify: true, data: { url: '/' }
      }));
    });
    self.addEventListener('notificationclick', e => {
      e.notification.close();
      e.waitUntil(self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then(cl => {
        for (const c of cl) { if ('focus' in c) return c.focus(); }
        return self.clients.openWindow('/');
      }));
    });
    """

    private static let manifest = """
    {"name":"Helm","short_name":"Helm","display":"standalone",
     "background_color":"#111116","theme_color":"#7866F5","start_url":"/",
     "icons":[
       {"src":"/icon-192.png","sizes":"192x192","type":"image/png","purpose":"any maskable"},
       {"src":"/icon-512.png","sizes":"512x512","type":"image/png","purpose":"any maskable"}
     ]}
    """

    private var pageHTML: String { RemoteWebApp.html }
}
