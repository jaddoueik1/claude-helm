import Foundation
import WebKit
import HelmCore

/// Serves the editor web app, Monaco assets, and the file API entirely in-process for the
/// native WKWebView — no TCP server, nothing exposed on the network. Scoped to one project root.
final class EditorSchemeHandler: NSObject, WKURLSchemeHandler {
    private let root: String
    private let projectId: String
    private let isLive: Bool
    private let lock = NSLock()
    private var activeTasks = Set<ObjectIdentifier>()

    init(root: String, projectId: String, isLive: Bool) {
        self.root = root; self.projectId = projectId; self.isLive = isLive
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let id = ObjectIdentifier(task)
        lock.lock(); activeTasks.insert(id); lock.unlock()

        let url = task.request.url
        let path = url?.path ?? ""
        let query = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        let body = Self.readBody(task.request)   // capture synchronously (httpBody may be a stream)

        Task {
            let (data, ct) = await self.respond(path: path, query: query, body: body)
            self.finish(task, id: id, url: url, data: data, contentType: ct)
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        let id = ObjectIdentifier(task)
        lock.lock(); activeTasks.remove(id); lock.unlock()
    }

    private func finish(_ task: WKURLSchemeTask, id: ObjectIdentifier, url: URL?, data: Data, contentType: String) {
        DispatchQueue.main.async {
            self.lock.lock(); let live = self.activeTasks.contains(id); self.lock.unlock()
            guard live else { return }   // task was stopped — do not message it
            let resp = HTTPURLResponse(url: url ?? URL(string: "helmeditor://editor/")!,
                                       statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": contentType, "Content-Length": "\(data.count)"])!
            task.didReceive(resp)
            task.didReceive(data)
            task.didFinish()
            self.lock.lock(); self.activeTasks.remove(id); self.lock.unlock()
        }
    }

    /// WKURLSchemeHandler sometimes delivers POST bodies via a stream rather than `httpBody`.
    private static func readBody(_ req: URLRequest) -> Data {
        if let b = req.httpBody { return b }
        guard let stream = req.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var data = Data(); var buf = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buf, maxLength: buf.count)
            if n <= 0 { break }
            data.append(buf, count: n)
        }
        return data
    }

    private func respond(path: String, query: [URLQueryItem], body: Data) async -> (Data, String) {
        func q(_ name: String) -> String { query.first { $0.name == name }?.value ?? "" }
        let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        func b(_ key: String) -> String { obj[key] as? String ?? "" }

        if path == "/editor" || path == "/" {
            return (Data(EditorWebApp.html.utf8), "text/html; charset=utf-8")
        }
        if path.hasPrefix("/vs/") {
            var rel = String(path.dropFirst(4))
            while rel.hasPrefix("/") { rel = String(rel.dropFirst()) }
            guard RemoteServer.monacoRelOk(rel) else { return (Data("not found".utf8), "text/plain") }
            let data: Data? = await withCheckedContinuation { (cont: CheckedContinuation<Data?, Never>) in
                DispatchQueue.global(qos: .userInitiated).async { cont.resume(returning: RemoteAssets.monacoAsset(rel)) }
            }
            if let d = data { return (d, RemoteServer.monacoCT(rel)) }
            return (Data("not found".utf8), "text/plain")
        }
        if path == "/api/state" {
            let sessions = isLive ? "[{\"projectId\":\"\(projectId)\",\"running\":true}]" : "[]"
            return (Data("{\"sessions\":\(sessions)}".utf8), "application/json")
        }
        // File API — all scoped to this tab's `root` (the request's projectId is ignored on purpose).
        let json: Data
        switch path {
        case "/api/file/tree":
            json = FileJSON.encode(await FileService.listDir(root: root, rel: q("path")))
        case "/api/file/read":
            var r = await FileService.read(root: root, rel: q("path")); r.stderr = RemoteServer.sanitize(r.stderr, root: root)
            json = FileJSON.encode(r)
        case "/api/file/write":
            var r = await FileService.write(root: root, rel: b("path"), content: b("content")); r.stderr = RemoteServer.sanitize(r.stderr, root: root)
            json = FileJSON.encode(r)
        case "/api/file/create":
            var r = await FileService.create(root: root, rel: b("path"), kind: b("kind")); r.stderr = RemoteServer.sanitize(r.stderr, root: root)
            json = FileJSON.encode(r)
        case "/api/file/rename":
            var r = await FileService.rename(root: root, from: b("from"), to: b("to")); r.stderr = RemoteServer.sanitize(r.stderr, root: root)
            json = FileJSON.encode(r)
        case "/api/file/delete":
            var r = await FileService.delete(root: root, rel: b("path")); r.stderr = RemoteServer.sanitize(r.stderr, root: root)
            json = FileJSON.encode(r)
        case "/api/file/list-all":
            json = FileJSON.encode(await FileService.listAll(root: root))
        case "/api/file/read-bytes":
            var r = await FileService.readBytes(root: root, rel: q("path")); r.stderr = RemoteServer.sanitize(r.stderr, root: root)
            json = FileJSON.encode(r)
        case "/api/file/search":
            json = FileJSON.encode(await FileService.search(root: root, query: b("query"), regex: (obj["regex"] as? Bool) ?? false, caseInsensitive: (obj["caseInsensitive"] as? Bool) ?? false))
        case "/api/file/format":
            var r = await FileService.format(root: root, rel: b("path"), content: b("content")); r.stderr = RemoteServer.sanitize(r.stderr, root: root)
            json = FileJSON.encode(r)
        default:
            return (Data("not found".utf8), "text/plain")
        }
        return (json, "application/json")
    }
}
