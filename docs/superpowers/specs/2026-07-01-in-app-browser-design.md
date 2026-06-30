# In-App Browser — Design

> **Status:** Approved design (brainstorm complete).
>
> **Platform note:** This spec governs the **Helm** macOS app (`~/Workspace/personal/Helm`, SwiftUI + SwiftTerm). The checked-in Backbase/Android `CLAUDE.md` does **not** apply here.

## Goal

Open and view web pages inside Helm instead of bouncing out to the system browser. Three things make this useful for a Claude-Code session:

1. **Preview a local dev server** Claude is running (e.g. `http://localhost:3000`) without leaving the app.
2. **Click a URL in the terminal** and have it load in-app.
3. **Free navigation** — type any URL into an address bar, with back/forward/reload.

## Decisions (locked during brainstorming)

- **Surface:** a per-project **Browser** tab in the project-detail tab bar, alongside Session / Source Control / History / Editor. Mirrors the Editor tab's place in the UI.
- **Link sources (terminal only):** clicked links in the embedded terminal, auto-detected localhost dev-server URLs from terminal output, and the Browser tab's own address bar. **The conversation view is explicitly out of scope** — URLs surface in the terminal.
- **Link policy:** every in-app-eligible link (`http`/`https`) opens in the Browser tab by default; an explicit override opens it in the system browser instead.
- **Persistence:** browser state is **in-memory per project** — kept across tab switches during a run, fresh (blank) on relaunch. Not written to `workspace.json`.
- **Network policy (ATS):** `NSAllowsLocalNetworking` (so `http://localhost` and `*.local` load) plus normal HTTPS for external sites. External plain-HTTP sites will not load.

## Non-goals (YAGNI)

- No conversation-view link handling, and no re-mounting of `ConversationView`.
- No multiple browser sub-tabs within the Browser tab — one page with navigation chrome.
- No persisting last-visited URL across app restarts.
- No bookmarks, history list, devtools, or download manager.

## Architecture

Work splits cleanly along the existing `HelmCore` (pure, unit-tested) vs `Helm` (SwiftUI + WebKit) boundary. The only genuinely testable logic — URL detection and normalization — lives in `HelmCore`; everything WebKit/AppKit lives in the app target and is verified manually.

```
  terminal click ─────┐
  (requestOpenLink)    │
                       ▼
  detected server ──▶  AppState.openLink(url, in: project, override:)   ──┐
  (SessionIO scan)     │  · isInAppEligible? → in-app : system browser    │
                       ▲                                                   ▼
  address bar ─────────┘                                  BrowserModel[project].load(url)
  (BrowserPane)                                           (owns the WKWebView; persists
                                                           across tab switches)
                                                                   │
                                                                   ▼
                                                      BrowserPane (chrome + WebViewContainer)
                                                      shown as DetailTab.browser
```

### `HelmCore` — `LinkClassifier` (pure, unit-tested)

A small stateless helper (free functions or an enum namespace):

- `detectServerURLs(in line: String) -> [URL]` — after ANSI-stripping, extract `http(s)://HOST:PORT[/path]` where `HOST ∈ {localhost, 127.0.0.1, 0.0.0.0, ::1, [::1]}` and `PORT` is present. Returns de-duplicated, well-formed `URL`s. Requiring an explicit port keeps false positives down.
- `normalizeAddressBarInput(_ raw: String) -> URL?` — trims input, then:
  - already has a scheme → parse as-is;
  - `host:port` or contains a dot (e.g. `example.com`, `localhost:3000`) → prepend `http://` for localhost/IP hosts, `https://` otherwise;
  - otherwise → `nil` (caller leaves the field unchanged; no web-search fallback in v1).
- `isInAppEligible(_ url: URL) -> Bool` — `true` only for `http`/`https`. Everything else (`mailto:`, `tel:`, `file:`, custom schemes) returns `false` so the router hands it to the system.

### `Helm` app target

**`BrowserModel`** — `@Observable`, `@MainActor`, **one per project**. Owns its `WKWebView` and is its `WKNavigationDelegate`. Published, read-only-to-the-view state: `url`, `title`, `canGoBack`, `canGoForward`, `isLoading`, `progress`. Methods: `load(_ url: URL)`, `goBack()`, `goForward()`, `reload()`, `stop()`. Because the model (not a SwiftUI view) owns the `WKWebView`, the live page **survives tab switches for free** — no opacity/overlay keep-mounted trick like the Editor tab needs. The web view is configured with the default (persistent) data store and **no** script-message handlers or custom scheme handlers, so untrusted page JS stays in WebKit's sandboxed content process with no bridge into the app.

**`AppState`** additions:
- `var browsers: [UUID: BrowserModel]` — lazily created per project (`browser(for:)` helper).
- `var detectedServer: [UUID: URL]` — most recent detected dev-server URL per project (drives the banner; cleared on dismiss).
- `func openLink(_ url: URL, in project: Project, override systemBrowser: Bool = false)` — the single funnel (see §Router).
- New `DetailTab.browser` case (raw value `"Browser"`, SF Symbol `globe`).

## Components

### Browser tab (`DetailTab.browser`)

Added to `DetailTab.allCases` so it appears in `ProjectDetailView`'s tab bar automatically. In `ProjectDetailView.content`, render `BrowserPane(project:)` for the `.browser` case. Unlike the Editor (which uses the keep-mounted overlay), the Browser doesn't need it — the `WKWebView` is retained by `AppState.browsers[project]`, so even if `BrowserPane`/`WebViewContainer` is torn down and recreated on tab switch, `makeNSView` returns the **same** retained web view and nothing reloads.

### `BrowserPane` (SwiftUI)

A chrome bar above the web view:

- **Back / Forward** buttons — enabled per `model.canGoBack/Forward`.
- **Reload / Stop** — toggles on `model.isLoading`.
- **Address field** — shows `model.url`; on submit, run `LinkClassifier.normalizeAddressBarInput`; if it yields a URL, `model.load(it)`, else leave the field as typed.
- **Open in System Browser** button — `NSWorkspace.shared.open(model.url)`. This is the dependable override path (covers terminal-originated links too).
- A slim determinate progress bar bound to `model.progress`, shown while `isLoading`.

Below the chrome: `WebViewContainer` — an `NSViewRepresentable` whose `makeNSView` returns `model.webView` and whose `updateNSView` is a no-op.

Empty state (no URL loaded yet): a centered hint — *"Type a URL above, or open a link from the terminal."*

### Router — `AppState.openLink`

```
func openLink(_ url, in project, override systemBrowser = false) {
    guard !systemBrowser, LinkClassifier.isInAppEligible(url) else {
        NSWorkspace.shared.open(url); return
    }
    browser(for: project).load(url)
    selection = .project(project.id)   // make sure the project is selected…
    detailTab = .browser               // …and its Browser tab is showing
}
```

### Link source: terminal clicks

`SessionIO.requestOpenLink` (SessionIO.swift:133) currently does `NSWorkspace.shared.open`. Replace its body with a callback hop:

- Add `var onOpenLink: ((URL) -> Void)?` to `SessionIO` (same pattern as the existing `onTerminated`).
- `requestOpenLink` parses `link` to a `URL` and calls `onOpenLink?(url)` (falling back to `NSWorkspace.shared.open` if the callback is unset, preserving today's behavior).
- In `TerminalController.sessionIO(launch:)` (where `onTerminated` is already wired), set `io.onOpenLink`. The launch carries `launch.projectID`, so the controller forwards to `AppState.openLink(url, in: project)` (controller gets an `onOpenLink: (UUID /*projectID*/, URL) -> Void` hook that `AppState` fills, resolving the `Project` via `workspace.project(withID:)`).

**Override from the terminal:** SwiftTerm owns the click that triggers `requestOpenLink`, so a reliable per-click modifier override isn't guaranteed. The dependable override is the **Open in System Browser** button in the pane chrome after the page loads. ⌘-modifier is honored only where the framework surfaces it; this is documented as best-effort and not the primary path.

### Link source: detected dev servers

`SessionIO.dataReceived(slice:)` (SessionIO.swift:91) is the byte stream. Add a lightweight, allocation-cheap **line accumulator**:

- Append incoming bytes to a small buffer; on each newline, decode the completed line as UTF-8, ANSI-strip it, and run `LinkClassifier.detectServerURLs(in:)`.
- Cap the in-progress line length (e.g. 8 KB) to bound memory on pathological output.
- For each new URL not already reported this session, call `onDetectServer?(url)` on the main actor.
- `TerminalController` forwards to `AppState`, which stores `detectedServer[projectID] = url`.

**UI:** a dismissible banner at the top of the Session view (`SessionSplitView`): *"Dev server detected: http://localhost:3000  [Open preview]  [✕]"*. `Open preview` → `AppState.openLink(url, in: project)`; `✕` clears `detectedServer[project]`. The banner shows only while `detectedServer[project]` is non-nil.

## Network & security (ATS)

- `WKWebView` needs an ATS exception to load `http://localhost`. Add to the Info.plist generated by `scripts/bundle.sh`:
  ```xml
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSAllowsLocalNetworking</key> <true/>
  </dict>
  ```
  HTTPS external sites load normally; external plain-HTTP sites are blocked (acceptable per the locked decision).
- The browsing `WKWebView` exposes **no** native bridge (no `WKScriptMessageHandler`, no custom `URLSchemeHandler`), unlike the Editor's web view. Page JS therefore runs only in WebKit's separate, sandboxed content process and cannot reach the file system or app internals.
- Note for `swift run` (development): the un-bundled binary has no Info.plist, so ATS defaults apply and `http://localhost` may be blocked. Dev-server preview is verified against the **bundled** app (`./scripts/bundle.sh release`). HTTPS browsing works in both.

## Data flow summary

1. Terminal prints `Local: http://localhost:5173/` → `dataReceived` line scan detects it → banner appears.
2. User clicks **Open preview** (or clicks the link directly in the terminal) → `AppState.openLink` → `BrowserModel.load` → Browser tab shows the page.
3. User types `react.dev` in the address bar → `normalizeAddressBarInput` → `https://react.dev` loads.
4. User clicks **Open in System Browser** → that URL opens in the real browser; the in-app page stays put.

## Error handling

- **Address-bar junk** (no parseable URL): field is left as typed, nothing loads.
- **Navigation failure** (`didFail` / `didFailProvisionalNavigation`): show an inline error state in the pane (*"Couldn't load <url>"* + a Retry button calling `model.reload()`); `isLoading` resets.
- **Non-eligible scheme** clicked in the terminal (`mailto:`, etc.): router routes to `NSWorkspace.shared.open` — never loaded in-app.
- **Blocked HTTP** (external plain-HTTP under ATS): surfaces as a navigation failure with the inline error state.

## Testing

Unit tests in `HelmCoreTests` for `LinkClassifier`:

- `detectServerURLs`: real dev-server lines with ANSI codes — Vite (`  ➜  Local:   http://localhost:5173/`), Next (`url: http://localhost:3000`), CRA, `127.0.0.1`, `0.0.0.0`, `[::1]`; **negatives**: bare `localhost` (no port), external URLs, prose mentioning "localhost".
- `normalizeAddressBarInput`: `localhost:3000` → `http://localhost:3000`; `example.com` → `https://example.com`; `https://x.com/y` passthrough; empty/`"foo bar"` → `nil`.
- `isInAppEligible`: `http`/`https` → `true`; `mailto:`, `file:`, `tel:` → `false`.

WebKit/SwiftUI wiring (`BrowserModel`, `BrowserPane`, terminal reroute, the banner) is verified manually against the bundled app: load an HTTPS page, run a `localhost` dev server and confirm the banner + preview, click a terminal link, and exercise the system-browser override.

## Files touched

- **New** `Sources/HelmCore/Services/LinkClassifier.swift` — pure detection/normalization.
- **New** `Tests/HelmCoreTests/LinkClassifierTests.swift` — unit tests.
- **New** `Sources/Helm/BrowserModel.swift` — per-project `WKWebView` owner + nav delegate.
- **New** `Sources/Helm/Views/BrowserPane.swift` — chrome + `WebViewContainer`.
- **Edit** `Sources/Helm/AppState.swift` — `DetailTab.browser`, `browsers`, `detectedServer`, `openLink`.
- **Edit** `Sources/Helm/Views/ProjectDetailView.swift` — render `BrowserPane` for `.browser`; dev-server banner in `SessionSplitView`.
- **Edit** `Sources/Helm/SessionIO.swift` — `onOpenLink`, `onDetectServer`, line-scan in `dataReceived`, reroute `requestOpenLink`.
- **Edit** `Sources/Helm/TerminalController.swift` — wire `onOpenLink` / `onDetectServer` to forward to `AppState`.
- **Edit** `scripts/bundle.sh` — `NSAllowsLocalNetworking` ATS key.
