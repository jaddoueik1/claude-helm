# Editor macOS Hosts Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Bring the editor to the two macOS surfaces — a native `WKWebView` editor tab (served entirely in-process, no TCP server) and an "Editor" button on each macOS PWA project card.

**Architecture:** The native tab loads the shared editor web app in a `WKWebView` backed by a custom `WKURLSchemeHandler` (`helmeditor://`). The handler answers the editor's request surface in-process: `/editor` → `EditorWebApp.html`; `/vs/<rel>` → `RemoteAssets.monacoAsset` (reusing `RemoteServer.monacoRelOk`/`monacoCT`); `/api/file/*` → `FileService` (scoped to the tab's project root); `/api/state` → a minimal sessions blob. No server runs, nothing is exposed on the network. The macOS PWA button just navigates to the already-served `/editor`.

**Tech Stack:** Swift (`WebKit`, `WKURLSchemeHandler`, `NSViewRepresentable`), the existing `FileService`/`RemoteAssets`/`RemoteServer` helpers; verified by `swift build` + a manual in-app smoke test. macOS 14+ (custom schemes fully supported).

**Plan scope note:** This is **Plan 4 of 5** for the in-app editor. The native host needs **no `RemoteServer`** (in-process scheme handler). Task 1 makes one change to the *shared* editor app (the Monaco worker URL) that touches both repos' copies to keep them byte-identical — it's a prerequisite for workers under the custom scheme and is also correct for the PWA. Windows hosts are Plan 5.

---

## Task 1: Make the Monaco worker URL origin-independent (shared editor app, BOTH repos)

The editor's current `getWorkerUrl` builds the worker URL from `location.origin`, which is unreliable/opaque under a custom `WKURLSchemeHandler` scheme. Switch to a path-absolute URL, which resolves same-origin in BOTH the PWA (HTTP) and the native scheme. This keeps the two editor copies byte-identical.

**Files:**
- Modify: `helm-windows/src-tauri/remote-assets/editor.html`
- Modify: `Helm/Sources/Helm/EditorWebApp.swift` (the `EditorWebApp.html` string)

- [ ] **Step 1: Change the worker config in `editor.html`**

In `~/Workspace/personal/helm-windows/src-tauri/remote-assets/editor.html`, replace the `window.MonacoEnvironment={…}` line:

```javascript
  window.MonacoEnvironment={ getWorkerUrl:function(){ return 'data:text/javascript;charset=utf-8,'+encodeURIComponent("self.MonacoEnvironment={baseUrl:'"+location.origin+"/'};importScripts('"+location.origin+"/vs/base/worker/workerMain.js');"); } };
```

with:

```javascript
  window.MonacoEnvironment={ getWorkerUrl:function(){ return '/vs/base/worker/workerMain.js'; } };
```

(Still backslash-free. The browser resolves `/vs/...` against the page base — `http://host/vs/...` for the PWA, `helmeditor://editor/vs/...` for the native scheme — both same-origin, served by the respective `/vs/` handler.)

- [ ] **Step 2: Mirror into the macOS Swift string**

Copy the updated `editor.html` bytes verbatim into `~/Workspace/personal/Helm/Sources/Helm/EditorWebApp.swift`'s `"""` string (overwrite), so the two stay identical.

- [ ] **Step 3: Build both + verify identical & backslash-free**

```bash
cd ~/Workspace/personal/helm-windows && cargo build && ! grep -q '\\\\' src-tauri/remote-assets/editor.html && echo "win OK"
cd ~/Workspace/personal/Helm && swift build && \
  awk 'f&&/^"""$/{exit} f{print} /static let html = """$/{f=1}' Sources/Helm/EditorWebApp.swift > /tmp/ed.html && \
  diff /tmp/ed.html ~/Workspace/personal/helm-windows/src-tauri/remote-assets/editor.html && echo "IDENTICAL"
```
Expected: `win OK`, build succeeds, `IDENTICAL`.

- [ ] **Step 4: Commit (both repos)**

```bash
cd ~/Workspace/personal/helm-windows && git add src-tauri/remote-assets/editor.html && \
git commit -m "fix(editor): origin-independent Monaco worker URL (works under custom scheme)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
cd ~/Workspace/personal/Helm && git add Sources/Helm/EditorWebApp.swift && \
git commit -m "fix(editor): origin-independent Monaco worker URL (works under custom scheme)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 2: macOS native editor tab (WKURLSchemeHandler)

**Files:**
- Create: `Helm/Sources/Helm/Views/EditorSchemeHandler.swift`
- Create: `Helm/Sources/Helm/Views/EditorTabView.swift`
- Modify: `Helm/Sources/Helm/AppState.swift` (add the `.editor` `DetailTab` case)
- Modify: `Helm/Sources/Helm/Views/ProjectDetailView.swift` (render the editor tab)

- [ ] **Step 1: Create the in-process scheme handler**

`Sources/Helm/Views/EditorSchemeHandler.swift`:

```swift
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
            if RemoteServer.monacoRelOk(rel), let d = RemoteAssets.monacoAsset(rel) {
                return (d, RemoteServer.monacoCT(rel))
            }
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
        default:
            return (Data("not found".utf8), "text/plain")
        }
        return (json, "application/json")
    }
}
```

- [ ] **Step 2: Create the SwiftUI WKWebView wrapper**

`Sources/Helm/Views/EditorTabView.swift`:

```swift
import SwiftUI
import WebKit
import HelmCore

struct EditorTabView: NSViewRepresentable {
    let project: Project
    let isLive: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let handler = EditorSchemeHandler(root: project.path, projectId: project.id.uuidString, isLive: isLive)
        context.coordinator.handler = handler            // retain alongside the web view
        config.setURLSchemeHandler(handler, forURLScheme: "helmeditor")
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.load(URLRequest(url: URL(string: "helmeditor://editor/editor?projectId=\(project.id.uuidString)")!))
        return webView
    }

    // No-op: the view is keyed by project.id in ProjectDetailView (`.id(project.id)`), so SwiftUI
    // recreates it (fresh makeNSView) when the project changes — avoiding any re-registration of the
    // scheme handler (which throws if set twice on one configuration).
    func updateNSView(_ webView: WKWebView, context: Context) {}

    final class Coordinator {
        var handler: EditorSchemeHandler?
    }
}
```

> The `.id(project.id)` keying (Task 4) is what makes this safe: a `setURLSchemeHandler` may only be registered once per scheme per configuration, so re-using one `WKWebView` across projects would throw. Recreating per project sidesteps it entirely; `makeNSView` alone handles the one-project-per-tab case.

- [ ] **Step 3: Add the `.editor` DetailTab case**

In `Sources/Helm/AppState.swift`, add to the `DetailTab` enum (and its `symbol`):

```swift
    case editor = "Editor"
```
and in `var symbol`:
```swift
        case .editor: return "pencil.and.outline"
```

- [ ] **Step 4: Render the editor tab**

In `Sources/Helm/Views/ProjectDetailView.swift`, add to the `content` switch:

```swift
        case .editor:
            EditorTabView(project: project, isLive: !app.runningSessions(forProject: project.id).filter { $0.state == .running }.isEmpty)
                .id(project.id)
```

The `.id(project.id)` is required (see the `EditorTabView` note — it forces a fresh web view per project, avoiding double scheme-handler registration). For `isLive`, use whatever running-session accessor `AppState` already exposes for the remote state JSON; adapt the predicate to the real API if `runningSessions(forProject:)`/`.state` differ.

- [ ] **Step 5: Build**

Run: `cd ~/Workspace/personal/Helm && swift build`
Expected: Build succeeds.

- [ ] **Step 6: Commit**

```bash
cd ~/Workspace/personal/Helm
git add Sources/Helm/Views/EditorSchemeHandler.swift Sources/Helm/Views/EditorTabView.swift Sources/Helm/AppState.swift Sources/Helm/Views/ProjectDetailView.swift
git commit -m "feat(editor): native macOS editor tab via in-process WKURLSchemeHandler

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 3: macOS PWA "Editor" button

**Files:**
- Modify: `Helm/Sources/Helm/RemoteWebApp.swift`

- [ ] **Step 1: Add the button to each project card**

In `RemoteWebApp.swift`, immediately after the line that appends the "Source Control" button (`acts.appendChild(mk('Source Control',…))`), add:

```javascript
        acts.appendChild(mk('Editor','soft',()=>openEditor(p.id)));
```

- [ ] **Step 2: Add the `openEditor` function**

After the `openGit` function definition, add:

```javascript
    function openEditor(pid){ location.href='/editor?projectId='+encodeURIComponent(pid)+'#'+encodeURIComponent(token); }
```

(`token` is the existing PWA global; `/editor` is already served by `RemoteServer`. The editor opens full-page; the browser Back button returns to the dashboard.)

- [ ] **Step 3: Build**

Run: `cd ~/Workspace/personal/Helm && swift build`
Expected: Build succeeds.

- [ ] **Step 4: Commit**

```bash
cd ~/Workspace/personal/Helm
git add Sources/Helm/RemoteWebApp.swift
git commit -m "feat(editor): add Editor button to the macOS PWA project cards

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Manual smoke test (the user runs — needs the running macOS app)

**Native tab:** open a project → the new **Editor** tab → Monaco loads (first load downloads+caches `/vs/` via the in-process handler; no server is running). Browse the tree, open files (syntax highlighting works), edit + ⌘S save (writes to disk), create/rename/delete, find/replace (⌘F/⌘H). Confirm it works with **Remote access OFF** (proves no server dependency / no exposure). If Monaco's language workers fail to load under the custom scheme, the editor should still highlight + edit (main-thread degrade) — note whether workers load.

**macOS PWA:** enable Remote, open the PWA, tap **Editor** on a project card → navigates to the full editor; same checks. (This path uses the HTTP server + `/api/file/*`, already shipped.)

---

## Self-Review

**Spec coverage (macOS-hosts slice):** native `WKWebView` editor tab (`DetailTab.editor`) served in-process by `EditorSchemeHandler` (no server, no LAN exposure — honoring the spec's "exposes nothing" intent that swifter's 0.0.0.0 binding couldn't), plus the macOS PWA Editor button. The handler answers the full editor request surface (`/editor`, `/vs/*`, `/api/file/*`, `/api/state`).

**Security:** the native handler is in-process (no network); it scopes ALL file ops to the tab's `root` and ignores the request's `projectId` (so the page can't reach another project), reuses the tested `FileService` sandbox + `monacoRelOk` validation, and sanitizes `stderr`. The PWA button reaches the already-token-gated HTTP routes; the token travels only in the `#hash`.

**Placeholder scan:** none — complete code. The two "adapt to the real API" notes (the running-session predicate; the `updateNSView` reload caveat) point at real, existing conventions and are guarded with explicit fallbacks.

**Type consistency:** the handler calls the real `FileService.{listDir,read,write,create,rename,delete}` signatures, `FileJSON.encode`, `RemoteAssets.monacoAsset`, and `RemoteServer.{monacoRelOk,monacoCT,sanitize}` (all confirmed to exist and `nonisolated static` where needed). The editor app's request surface (`/editor`, `/vs/...`, `/api/file/*`, `/api/state`) is exactly what the handler answers.

**Known WebKit caveats (verify in smoke test, not blockers):** (1) Monaco web workers under a custom scheme — mitigated by the Task 1 path-absolute worker URL; degrades to main-thread highlighting/editing if they still don't load. (2) `WKURLSchemeTask` POST bodies may arrive via `httpBodyStream` — handled by `readBody`. (3) `WKURLSchemeTask` must not be messaged after stop — guarded by the `activeTasks` set on the main queue.

**Deliberate scope limits:** Windows hosts are Plan 5; the native `/api/state` reports only this project's live flag (sampled at tab creation, matching the editor's once-at-boot sampling); no AI features.
