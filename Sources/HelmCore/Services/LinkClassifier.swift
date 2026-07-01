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
}
