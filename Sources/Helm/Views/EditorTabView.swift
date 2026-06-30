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
