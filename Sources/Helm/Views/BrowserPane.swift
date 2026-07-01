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
        .onChange(of: model.url, initial: true) { _, newURL in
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
                        app.openLink(url, in: project)
                    }
                }

            Button {
                if let url = model.url { app.openLink(url, in: project, override: true) }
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
