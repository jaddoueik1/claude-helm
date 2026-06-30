# In-App Browser Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.
>
> **Commit trailer:** End every commit message with `Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>` (omitted from the example commands below for brevity).

**Goal:** Add a per-project Browser tab to Helm (macOS) that loads web pages in an embedded `WKWebView`, fed by terminal link clicks, auto-detected localhost dev servers, and its own address bar.

**Architecture:** Pure URL logic (`LinkClassifier`) lives in `HelmCore` and is unit-tested. A per-project `BrowserModel` owns the `WKWebView` (so pages survive tab switches). `AppState.openLink` is the single funnel that decides in-app vs. system browser. `SessionIO` reroutes terminal link clicks and scans output for dev-server URLs; `TerminalController` forwards both to `AppState`.

**Tech Stack:** Swift 6 (language mode v5), SwiftUI, WebKit (`WKWebView`), SwiftTerm, XCTest. Spec: `docs/superpowers/specs/2026-07-01-in-app-browser-design.md`.

---

## File Structure

| File | Responsibility | New/Edit |
|---|---|---|
| `Sources/HelmCore/Services/LinkClassifier.swift` | Pure URL detection / normalization / eligibility | New |
| `Tests/HelmCoreTests/LinkClassifierTests.swift` | Unit tests for the above | New |
| `Sources/Helm/BrowserModel.swift` | Per-project `WKWebView` owner + `WKNavigationDelegate`, observable nav state | New |
| `Sources/Helm/Views/BrowserPane.swift` | Browser chrome (address bar, nav) + `WebViewContainer` | New |
| `Sources/Helm/AppState.swift` | `DetailTab.browser`, `browsers`/`detectedServer` state, `openLink` router, callback wiring | Edit |
| `Sources/Helm/Views/ProjectDetailView.swift` | Render `BrowserPane` for `.browser`; dev-server banner | Edit |
| `Sources/Helm/SessionIO.swift` | `onOpenLink`/`onDetectServer` hooks, line-scan, reroute `requestOpenLink` | Edit |
| `Sources/Helm/TerminalController.swift` | Forward session link/detection events to `AppState` | Edit |
| `scripts/bundle.sh` | `NSAllowsLocalNetworking` ATS key in the generated Info.plist | Edit |

**Note on test strategy:** Tasks 1–3 are real TDD (`LinkClassifier` is pure). Tasks 4–9 touch WebKit/SwiftUI/AppKit, which isn't unit-testable here — those tasks are gated by `swift build` (compile) plus explicit **manual verification** steps. This is intentional, not a gap.

---

### Task 1: `LinkClassifier.isInAppEligible`

**Files:**
- Create: `Sources/HelmCore/Services/LinkClassifier.swift`
- Test: `Tests/HelmCoreTests/LinkClassifierTests.swift`

- [ ] **Step 1: Write the failing test**

Create `Tests/HelmCoreTests/LinkClassifierTests.swift`:

```swift
import XCTest
@testable import HelmCore

final class LinkClassifierTests: XCTestCase {
    func testIsInAppEligibleAllowsHTTPAndHTTPS() {
        XCTAssertTrue(LinkClassifier.isInAppEligible(URL(string: "http://example.com")!))
        XCTAssertTrue(LinkClassifier.isInAppEligible(URL(string: "https://example.com")!))
    }

    func testIsInAppEligibleRejectsOtherSchemes() {
        XCTAssertFalse(LinkClassifier.isInAppEligible(URL(string: "mailto:a@b.com")!))
        XCTAssertFalse(LinkClassifier.isInAppEligible(URL(string: "file:///tmp/x")!))
        XCTAssertFalse(LinkClassifier.isInAppEligible(URL(string: "tel:123")!))
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter LinkClassifierTests`
Expected: FAIL — compile error, `cannot find 'LinkClassifier' in scope`.

- [ ] **Step 3: Write minimal implementation**

Create `Sources/HelmCore/Services/LinkClassifier.swift`:

```swift
import Foundation

/// Pure, stateless helpers for classifying and normalizing URLs that flow into
/// the in-app browser. No AppKit/WebKit so it stays unit-testable in HelmCore.
public enum LinkClassifier {

    /// Whether a URL may be loaded inside the app's WKWebView. Only http(s);
    /// everything else (mailto:, tel:, file:, custom schemes) is handed to the OS.
    public static func isInAppEligible(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter LinkClassifierTests`
Expected: PASS (2 tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/HelmCore/Services/LinkClassifier.swift Tests/HelmCoreTests/LinkClassifierTests.swift
git commit -m "feat(browser): LinkClassifier.isInAppEligible"
```

---

### Task 2: `LinkClassifier.normalizeAddressBarInput`

**Files:**
- Modify: `Sources/HelmCore/Services/LinkClassifier.swift`
- Test: `Tests/HelmCoreTests/LinkClassifierTests.swift`

- [ ] **Step 1: Write the failing test**

Add these methods inside `LinkClassifierTests`:

```swift
    func testNormalizeFullURLPassesThrough() {
        XCTAssertEqual(LinkClassifier.normalizeAddressBarInput("https://react.dev/learn")?.absoluteString,
                       "https://react.dev/learn")
    }

    func testNormalizeLocalHostGetsHTTP() {
        XCTAssertEqual(LinkClassifier.normalizeAddressBarInput("localhost:3000")?.absoluteString,
                       "http://localhost:3000")
        XCTAssertEqual(LinkClassifier.normalizeAddressBarInput("127.0.0.1:8080")?.absoluteString,
                       "http://127.0.0.1:8080")
    }

    func testNormalizeDomainGetsHTTPS() {
        XCTAssertEqual(LinkClassifier.normalizeAddressBarInput("example.com")?.absoluteString,
                       "https://example.com")
    }

    func testNormalizeJunkReturnsNil() {
        XCTAssertNil(LinkClassifier.normalizeAddressBarInput(""))
        XCTAssertNil(LinkClassifier.normalizeAddressBarInput("hello world"))
        XCTAssertNil(LinkClassifier.normalizeAddressBarInput("justtext"))
    }
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter LinkClassifierTests`
Expected: FAIL — `cannot find 'normalizeAddressBarInput'`.

- [ ] **Step 3: Write minimal implementation**

Add this method to `LinkClassifier` in `Sources/HelmCore/Services/LinkClassifier.swift`:

```swift
    /// Turn raw address-bar text into a loadable http(s) URL, or nil if it isn't one.
    public static func normalizeAddressBarInput(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return nil }

        // Already a full URL with an explicit scheme (contains "://").
        if trimmed.range(of: #"^[a-zA-Z][a-zA-Z0-9+.\-]*://"#, options: .regularExpression) != nil {
            return URL(string: trimmed)
        }

        // Schemeless: must look like host:port or a dotted domain.
        let looksLikeHostPort = trimmed.range(of: #"^[^/\s:]+:\d+"#, options: .regularExpression) != nil
        let looksLikeDomain = trimmed.contains(".")
        guard looksLikeHostPort || looksLikeDomain else { return nil }

        let host = trimmed.split(separator: "/", maxSplits: 1).first.map(String.init) ?? trimmed
        let isLocal = host.hasPrefix("localhost") || host.hasPrefix("127.0.0.1") || host.hasPrefix("0.0.0.0")
        return URL(string: "\(isLocal ? "http" : "https")://\(trimmed)")
    }
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter LinkClassifierTests`
Expected: PASS (all tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/HelmCore/Services/LinkClassifier.swift Tests/HelmCoreTests/LinkClassifierTests.swift
git commit -m "feat(browser): LinkClassifier.normalizeAddressBarInput"
```

---

### Task 3: `LinkClassifier.detectServerURLs` (+ ANSI strip)

**Files:**
- Modify: `Sources/HelmCore/Services/LinkClassifier.swift`
- Test: `Tests/HelmCoreTests/LinkClassifierTests.swift`

- [ ] **Step 1: Write the failing test**

Add these methods inside `LinkClassifierTests`:

```swift
    func testDetectVitenWithANSIColorCodes() {
        let line = "\u{1B}[32m  ➜  \u{1B}[1mLocal\u{1B}[0m:   \u{1B}[36mhttp://localhost:5173/\u{1B}[0m"
        XCTAssertEqual(LinkClassifier.detectServerURLs(in: line).map(\.absoluteString),
                       ["http://localhost:5173/"])
    }

    func testDetectVariousHosts() {
        XCTAssertEqual(LinkClassifier.detectServerURLs(in: "  - Local:  http://localhost:3000").map(\.absoluteString),
                       ["http://localhost:3000"])
        XCTAssertEqual(LinkClassifier.detectServerURLs(in: "Network: http://127.0.0.1:8080/app").map(\.absoluteString),
                       ["http://127.0.0.1:8080/app"])
        XCTAssertEqual(LinkClassifier.detectServerURLs(in: "listening http://0.0.0.0:3000").map(\.absoluteString),
                       ["http://0.0.0.0:3000"])
        XCTAssertEqual(LinkClassifier.detectServerURLs(in: "serving http://[::1]:4000").map(\.absoluteString),
                       ["http://[::1]:4000"])
    }

    func testDetectTrimsTrailingPunctuation() {
        XCTAssertEqual(LinkClassifier.detectServerURLs(in: "Open http://localhost:9000.").map(\.absoluteString),
                       ["http://localhost:9000"])
    }

    func testDetectIgnoresNonLocalAndPortless() {
        XCTAssertTrue(LinkClassifier.detectServerURLs(in: "Listening on localhost").isEmpty)
        XCTAssertTrue(LinkClassifier.detectServerURLs(in: "See https://github.com/vitejs/vite").isEmpty)
        XCTAssertTrue(LinkClassifier.detectServerURLs(in: "restarting localhost dev").isEmpty)
    }
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter LinkClassifierTests`
Expected: FAIL — `cannot find 'detectServerURLs'`.

- [ ] **Step 3: Write minimal implementation**

Add these methods to `LinkClassifier` in `Sources/HelmCore/Services/LinkClassifier.swift`:

```swift
    /// Extract localhost dev-server URLs (a port is required) from one line of
    /// terminal output, after stripping ANSI escape codes.
    public static func detectServerURLs(in line: String) -> [URL] {
        let clean = stripANSI(line)
        let pattern = #"https?://(?:localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1\]):\d+(?:/[^\s'"<>)\]]*)?"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = clean as NSString
        let matches = re.matches(in: clean, range: NSRange(location: 0, length: ns.length))
        var seen = Set<String>()
        var urls: [URL] = []
        for m in matches {
            let raw = ns.substring(with: m.range)
            let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: ".,);"))
            if seen.insert(trimmed).inserted, let url = URL(string: trimmed) {
                urls.append(url)
            }
        }
        return urls
    }

    /// Remove CSI escape sequences (e.g. color codes) so URLs embedded in colored
    /// terminal output are matchable.
    static func stripANSI(_ s: String) -> String {
        let pattern = "\u{1B}\\[[0-9;?]*[ -/]*[@-~]"
        guard let re = try? NSRegularExpression(pattern: pattern) else { return s }
        let ns = s as NSString
        return re.stringByReplacingMatches(in: s,
                                           range: NSRange(location: 0, length: ns.length),
                                           withTemplate: "")
    }
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter LinkClassifierTests`
Expected: PASS (all tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/HelmCore/Services/LinkClassifier.swift Tests/HelmCoreTests/LinkClassifierTests.swift
git commit -m "feat(browser): LinkClassifier.detectServerURLs + ANSI strip"
```

---

### Task 4: `BrowserModel`

**Files:**
- Create: `Sources/Helm/BrowserModel.swift`

- [ ] **Step 1: Write the implementation**

Create `Sources/Helm/BrowserModel.swift`:

```swift
import Foundation
import Observation
import WebKit

/// Owns one project's WKWebView and mirrors its navigation state into observable
/// properties for the SwiftUI chrome. Because the model (not a SwiftUI view) owns
/// the web view, the live page survives tab switches without any keep-mounted hack.
@MainActor
@Observable
final class BrowserModel: NSObject, WKNavigationDelegate {
    let webView: WKWebView

    private(set) var url: URL?
    private(set) var title: String = ""
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var isLoading = false
    private(set) var progress: Double = 0
    private(set) var lastError: String?

    private var progressObservation: NSKeyValueObservation?

    override init() {
        webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        super.init()
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        progressObservation = webView.observe(\.estimatedProgress, options: [.new]) { [weak self] wv, _ in
            let p = wv.estimatedProgress
            Task { @MainActor in self?.progress = p }
        }
    }

    func load(_ url: URL) {
        self.url = url
        lastError = nil
        webView.load(URLRequest(url: url))
    }

    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }
    func reload() { webView.reload() }
    func stop() { webView.stopLoading() }

    private func sync() {
        url = webView.url ?? url
        title = webView.title ?? ""
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
        isLoading = webView.isLoading
    }

    // MARK: WKNavigationDelegate
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true; lastError = nil; sync()
    }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { sync() }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false; sync()
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        isLoading = false; lastError = error.localizedDescription; sync()
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        isLoading = false; lastError = error.localizedDescription; sync()
    }
}
```

- [ ] **Step 2: Build to verify it compiles**

Run: `swift build`
Expected: Build succeeds (warnings OK).

- [ ] **Step 3: Commit**

```bash
git add Sources/Helm/BrowserModel.swift
git commit -m "feat(browser): per-project BrowserModel owning the WKWebView"
```

---

### Task 5: `AppState` browser plumbing + `openLink` router

**Files:**
- Modify: `Sources/Helm/AppState.swift`

- [ ] **Step 1: Add the AppKit import**

At the top of `Sources/Helm/AppState.swift`, change:

```swift
import Foundation
import Observation
import HelmCore
```
to:
```swift
import Foundation
import Observation
import AppKit
import HelmCore
```

- [ ] **Step 2: Add the `browser` tab case**

In `enum DetailTab` (AppState.swift:25), add the case after `.editor`:

```swift
        case editor = "Editor"
        case browser = "Browser"
```

And in its `symbol` switch, add:

```swift
            case .editor: return "pencil.and.outline"
            case .browser: return "globe"
```

- [ ] **Step 3: Add stored state**

Just after `var detailTab: DetailTab = .session` (AppState.swift:47), add:

```swift
    /// Per-project in-app browser (owns its WKWebView; kept across tab switches).
    var browsers: [UUID: BrowserModel] = [:]
    /// Most recently detected localhost dev-server URL per project (drives the banner).
    var detectedServer: [UUID: URL] = [:]
```

- [ ] **Step 4: Add resolver + router methods**

Add these methods to `AppState` (e.g. right after the `selectedProject` computed property near AppState.swift:422):

```swift
    /// Resolve a project id to a `Project`, including the built-in assistant.
    func project(for id: UUID) -> Project? {
        if id == Self.assistantID { return assistantProject }
        return workspace.project(withID: id)
    }

    /// The lazily-created browser model for a project.
    func browser(for project: Project) -> BrowserModel {
        if let existing = browsers[project.id] { return existing }
        let model = BrowserModel()
        browsers[project.id] = model
        return model
    }

    /// Single funnel for every link source. In-app-eligible links load in the
    /// project's Browser tab; everything else (or an explicit override) opens in
    /// the system browser.
    func openLink(_ url: URL, in project: Project, override systemBrowser: Bool = false) {
        guard !systemBrowser, LinkClassifier.isInAppEligible(url) else {
            NSWorkspace.shared.open(url)
            return
        }
        browser(for: project).load(url)
        selection = .project(project.id)
        detailTab = .browser
    }

    /// Convenience used by terminal callbacks that only carry a project id.
    func openLink(_ url: URL, projectID: UUID) {
        guard let project = project(for: projectID) else { return }
        openLink(url, in: project)
    }
```

- [ ] **Step 5: Build to verify it compiles**

Run: `swift build`
Expected: Build succeeds.

- [ ] **Step 6: Commit**

```bash
git add Sources/Helm/AppState.swift
git commit -m "feat(browser): AppState browser state + openLink router + Browser tab"
```

---

### Task 6: `BrowserPane` + render in `ProjectDetailView`

**Files:**
- Create: `Sources/Helm/Views/BrowserPane.swift`
- Modify: `Sources/Helm/Views/ProjectDetailView.swift:111-113`

- [ ] **Step 1: Create the BrowserPane view**

Create `Sources/Helm/Views/BrowserPane.swift`:

```swift
import SwiftUI
import WebKit
import HelmCore

/// Thin NSViewRepresentable that re-parents the model's persistent WKWebView.
private struct WebViewContainer: NSViewRepresentable {
    let model: BrowserModel
    func makeNSView(context: Context) -> WKWebView { model.webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

struct BrowserPane: View {
    @Environment(AppState.self) private var app
    let project: Project

    @State private var model: BrowserModel?
    @State private var address = ""

    var body: some View {
        Group {
            if let model {
                content(model)
            } else {
                Color.clear
            }
        }
        .onAppear { if model == nil { model = app.browser(for: project) } }
    }

    @ViewBuilder
    private func content(_ model: BrowserModel) -> some View {
        VStack(spacing: 0) {
            chrome(model)
            Divider().overlay(Theme.stroke)
            ZStack {
                WebViewContainer(model: model)
                if model.url == nil {
                    emptyState
                } else if let err = model.lastError {
                    errorState(model, err)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: model.url) { _, newURL in
            address = newURL?.absoluteString ?? ""
        }
    }

    private func chrome(_ model: BrowserModel) -> some View {
        HStack(spacing: 8) {
            Button { model.goBack() } label: { Image(systemName: "chevron.left") }
                .buttonStyle(.plain).disabled(!model.canGoBack)
            Button { model.goForward() } label: { Image(systemName: "chevron.right") }
                .buttonStyle(.plain).disabled(!model.canGoForward)
            Button { model.isLoading ? model.stop() : model.reload() } label: {
                Image(systemName: model.isLoading ? "xmark" : "arrow.clockwise")
            }
            .buttonStyle(.plain)

            TextField("Enter a URL", text: $address)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    if let url = LinkClassifier.normalizeAddressBarInput(address) {
                        model.load(url)
                    }
                }

            Button {
                if let url = model.url { NSWorkspace.shared.open(url) }
            } label: { Image(systemName: "safari") }
            .buttonStyle(.plain)
            .help("Open in system browser")
            .disabled(model.url == nil)
        }
        .foregroundStyle(Theme.textSecondary)
        .padding(.horizontal, 10).padding(.vertical, 7)
        .overlay(alignment: .bottom) {
            if model.isLoading {
                ProgressView(value: model.progress)
                    .progressViewStyle(.linear)
                    .frame(height: 2)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "globe").font(.system(size: 34)).foregroundStyle(Theme.textTertiary)
            Text("Type a URL above, or open a link from the terminal.")
                .font(.callout).foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg)
    }

    private func errorState(_ model: BrowserModel, _ message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 30)).foregroundStyle(Theme.textTertiary)
            Text("Couldn't load this page").font(.headline).foregroundStyle(Theme.textPrimary)
            Text(message).font(.caption).foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center).padding(.horizontal, 24)
            Button { model.reload() } label: { Label("Retry", systemImage: "arrow.clockwise") }
                .buttonStyle(.helmPrimary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg)
    }
}
```

- [ ] **Step 2: Render it in ProjectDetailView**

In `Sources/Helm/Views/ProjectDetailView.swift`, the `content` switch currently has (lines 111-113):

```swift
            case .editor:
                Color.clear
            }
```

Change it to:

```swift
            case .editor:
                Color.clear
            case .browser:
                BrowserPane(project: project)
            }
```

- [ ] **Step 3: Build to verify it compiles**

Run: `swift build`
Expected: Build succeeds.

- [ ] **Step 4: Manual verification**

Run: `./scripts/bundle.sh release && open Helm.app`
Then:
1. Open a project, click the **Browser** tab → empty-state hint appears.
2. Type `react.dev` in the address bar, press Return → `https://react.dev` loads; address bar shows the resolved URL; back/forward enable as you navigate.
3. Switch to another tab and back to **Browser** → the page is still there (no reload).
4. Click the Safari (system-browser) button → the page opens in your real browser.

Expected: all four behave as described.

- [ ] **Step 5: Commit**

```bash
git add Sources/Helm/Views/BrowserPane.swift Sources/Helm/Views/ProjectDetailView.swift
git commit -m "feat(browser): BrowserPane UI + Browser tab rendering"
```

---

### Task 7: Reroute terminal link clicks into the browser

**Files:**
- Modify: `Sources/Helm/SessionIO.swift:27` (add hook) and `:133-135` (reroute)
- Modify: `Sources/Helm/TerminalController.swift` (forward to AppState)
- Modify: `Sources/Helm/AppState.swift:99-101` (wire the callback)

- [ ] **Step 1: Add the `onOpenLink` hook to SessionIO**

In `Sources/Helm/SessionIO.swift`, just after `var onTerminated: ((Int32) -> Void)?` (line 27), add:

```swift
    /// Routes a clicked terminal link (set by TerminalController). When unset,
    /// SessionIO falls back to opening the link in the system browser.
    var onOpenLink: ((URL) -> Void)?
```

- [ ] **Step 2: Reroute `requestOpenLink`**

Replace the body of `requestOpenLink` (SessionIO.swift:133-135):

```swift
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        if let url = URL(string: link) { NSWorkspace.shared.open(url) }
    }
```
with:
```swift
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard let url = URL(string: link) else { return }
        if let onOpenLink {
            onOpenLink(url)            // SwiftTerm delegate callbacks arrive on the main thread
        } else {
            NSWorkspace.shared.open(url)
        }
    }
```

- [ ] **Step 3: Add forwarding hook to TerminalController**

In `Sources/Helm/TerminalController.swift`, add a stored property next to `onProcessTerminated`:

```swift
    /// Invoked (on the main actor) when a session's terminal link is clicked.
    var onOpenLink: ((UUID /* projectID */, URL) -> Void)?
```

Then in `sessionIO(launch:)`, after the existing `io.onTerminated = { ... }` block, add:

```swift
            io.onOpenLink = { [weak self] url in
                self?.onOpenLink?(launch.projectID, url)
            }
```

- [ ] **Step 4: Wire it in AppState.init**

In `Sources/Helm/AppState.swift`, inside `init()` after the `terminals.onProcessTerminated = { ... }` block (line 99-101), add:

```swift
        terminals.onOpenLink = { [weak self] projectID, url in
            Task { @MainActor in self?.openLink(url, projectID: projectID) }
        }
```

(This mirrors the existing `terminals.onProcessTerminated` wiring right above it.)

- [ ] **Step 5: Build to verify it compiles**

Run: `swift build`
Expected: Build succeeds.

- [ ] **Step 6: Manual verification**

Run: `./scripts/bundle.sh release && open Helm.app`
Then: start a Claude session in a project, and in the terminal print a link (e.g. run `echo "see https://example.com"` and ⌘-click / click the underlined URL per SwiftTerm).
Expected: the URL opens in the in-app **Browser** tab (the project is selected and the tab switches), not the system browser.

- [ ] **Step 7: Commit**

```bash
git add Sources/Helm/SessionIO.swift Sources/Helm/TerminalController.swift Sources/Helm/AppState.swift
git commit -m "feat(browser): route terminal link clicks into the in-app browser"
```

---

### Task 8: Detect localhost dev servers from terminal output

**Files:**
- Modify: `Sources/Helm/SessionIO.swift` (scan state + `dataReceived`)
- Modify: `Sources/Helm/TerminalController.swift` (forward detection)
- Modify: `Sources/Helm/AppState.swift:99` region (wire) 
- Modify: `Sources/Helm/Views/ProjectDetailView.swift` (banner in `SessionSplitView`)

- [ ] **Step 1: Add scan state + `onDetectServer` hook to SessionIO**

In `Sources/Helm/SessionIO.swift`, add near the other private state (after `private var localRows: UInt16 = 24`, line 25):

```swift
    /// Rolling buffer of the current (incomplete) output line, scanned for dev-server URLs.
    private var lineBuffer = [UInt8]()
    private let lineBufferCap = 8192
    /// URLs already reported this session, so we don't re-announce on every reprint.
    private var reportedServers = Set<String>()
```

And next to `var onOpenLink` (added in Task 7), add:

```swift
    /// Invoked (on the main actor) when a new localhost dev-server URL is seen in output.
    var onDetectServer: ((URL) -> Void)?
```

- [ ] **Step 2: Add the scanner and call it from `dataReceived`**

In `dataReceived(slice:)` (SessionIO.swift:91), add a call to the scanner right after `lock.unlock()` (line 97), before the `DispatchQueue.main.async` feed:

```swift
        lock.unlock()

        scanForServers(bytes)

        DispatchQueue.main.async { [weak self] in
            self?.terminalView.feed(byteArray: bytes[...])
        }
```

Then add the scanner method (e.g. just below `dataReceived`):

```swift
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
```

- [ ] **Step 3: Forward detection from TerminalController**

In `Sources/Helm/TerminalController.swift`, add next to `onOpenLink`:

```swift
    /// Invoked (on the main actor) when a session emits a new dev-server URL.
    var onDetectServer: ((UUID /* projectID */, URL) -> Void)?
```

And in `sessionIO(launch:)`, after the `io.onOpenLink = { ... }` block, add:

```swift
            io.onDetectServer = { [weak self] url in
                self?.onDetectServer?(launch.projectID, url)
            }
```

- [ ] **Step 4: Wire it in AppState.init**

In `Sources/Helm/AppState.swift` `init()`, after the `terminals.onOpenLink = { ... }` block (added in Task 7), add:

```swift
        terminals.onDetectServer = { [weak self] projectID, url in
            Task { @MainActor in self?.detectedServer[projectID] = url }
        }
```

- [ ] **Step 5: Add the banner to SessionSplitView**

In `Sources/Helm/Views/ProjectDetailView.swift`, in `SessionSplitView.body`, wrap the existing content so the banner sits on top. Change:

```swift
    var body: some View {
        VStack(spacing: 0) {
            if !tabs.isEmpty {
                terminalTabBar(tabs)
                Divider()
            }
```
to:
```swift
    var body: some View {
        VStack(spacing: 0) {
            if let url = app.detectedServer[project.id] {
                devServerBanner(url)
                Divider().overlay(Theme.stroke)
            }
            if !tabs.isEmpty {
                terminalTabBar(tabs)
                Divider()
            }
```

Then add the banner builder inside `SessionSplitView`:

```swift
    private func devServerBanner(_ url: URL) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "globe").foregroundStyle(Theme.accent)
            Text("Dev server detected: \(url.absoluteString)")
                .font(.caption).foregroundStyle(Theme.textPrimary).lineLimit(1).truncationMode(.middle)
            Spacer()
            Button("Open preview") { app.openLink(url, in: project) }
                .buttonStyle(.plain).font(.caption.weight(.medium)).foregroundStyle(Theme.accent)
            Button { app.detectedServer[project.id] = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).font(.system(size: 9)).foregroundStyle(Theme.textTertiary)
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(Theme.surfaceHover)
    }
```

- [ ] **Step 6: Build to verify it compiles**

Run: `swift build`
Expected: Build succeeds.

- [ ] **Step 7: Manual verification**

Run: `./scripts/bundle.sh release && open Helm.app`
Then: in a project's terminal, start any dev server (or simulate: `python3 -m http.server 8000`, which prints a servable URL — or `echo "Local: http://localhost:8000/"`).
Expected: the banner *"Dev server detected: http://localhost:8000…"* appears above the terminal; **Open preview** loads it in the Browser tab; **✕** dismisses the banner.

- [ ] **Step 8: Commit**

```bash
git add Sources/Helm/SessionIO.swift Sources/Helm/TerminalController.swift Sources/Helm/AppState.swift Sources/Helm/Views/ProjectDetailView.swift
git commit -m "feat(browser): detect localhost dev servers + Open preview banner"
```

---

### Task 9: ATS exception for localhost in the bundled app

**Files:**
- Modify: `scripts/bundle.sh` (Info.plist heredoc)

- [ ] **Step 1: Add the ATS key**

In `scripts/bundle.sh`, inside the Info.plist heredoc (after the `CFBundleShortVersionString` line, line 51), add:

```xml
    <key>NSAppTransportSecurity</key>
    <dict>
      <key>NSAllowsLocalNetworking</key> <true/>
    </dict>
```

- [ ] **Step 2: Rebuild the bundle and confirm the key landed**

Run:
```bash
./scripts/bundle.sh release
plutil -p Helm.app/Contents/Info.plist | grep -A2 NSAppTransportSecurity
```
Expected: output shows `NSAppTransportSecurity` → `NSAllowsLocalNetworking => 1`.

- [ ] **Step 3: Manual verification**

Run: `open Helm.app`
Then: with a localhost dev server running (Task 8), open its `http://localhost:PORT` URL in the Browser tab.
Expected: the page loads (no ATS "cleartext blocked" failure). HTTPS external sites continue to load.

- [ ] **Step 4: Commit**

```bash
git add scripts/bundle.sh
git commit -m "feat(browser): allow localhost (NSAllowsLocalNetworking) in bundled app"
```

---

## Final verification

- [ ] Run the full suite: `swift test` → all pass (including `LinkClassifierTests`).
- [ ] Run `swift build` → clean build.
- [ ] End-to-end against the bundled app: terminal link click → Browser tab; dev-server banner → Open preview; address-bar navigation; system-browser override; localhost HTTP loads.
