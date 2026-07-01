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
