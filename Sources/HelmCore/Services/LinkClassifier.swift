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
