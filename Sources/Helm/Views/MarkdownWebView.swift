import SwiftUI
import WebKit
import AppKit

/// Renders a markdown string as rich HTML in an offline WKWebView.
struct MarkdownWebView: NSViewRepresentable {
    let markdown: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")   // let SwiftUI background show through
        context.coordinator.pending = markdown
        webView.loadHTMLString(MarkdownWebApp.makeHTML(), baseURL: nil)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.render(markdown, into: webView)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        private var loaded = false
        var pending: String?
        private var lastRendered: String?

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            loaded = true
            if let pending { render(pending, into: webView) }
        }

        func render(_ md: String, into webView: WKWebView) {
            guard loaded else { pending = md; return }
            guard md != lastRendered else { return }
            lastRendered = md; pending = nil
            let json = (try? JSONEncoder().encode(md)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
            webView.evaluateJavaScript("render(\(json))", completionHandler: nil)
        }

        // Open external links in the user's browser instead of navigating the render view.
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url {
                NSWorkspace.shared.open(url); decisionHandler(.cancel); return
            }
            decisionHandler(.allow)
        }
    }
}
