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

        // The host component (up to the first "/"), then the bare host without its
        // port, lowercased — so local-host matching is boundary-safe and case-insensitive.
        let host = trimmed.split(separator: "/", maxSplits: 1).first.map(String.init) ?? trimmed
        let hostOnly = host.split(separator: ":", maxSplits: 1).first.map(String.init)?.lowercased() ?? ""
        let isLocal = hostOnly == "localhost" || hostOnly == "127.0.0.1" || hostOnly == "0.0.0.0"

        // Schemeless input must look like a host: a bare local host, a host:port,
        // or a dotted domain. Otherwise it isn't a URL.
        let looksLikeHostPort = trimmed.range(of: #"^[^/\s:]+:\d+"#, options: .regularExpression) != nil
        let looksLikeDomain = trimmed.contains(".")
        guard isLocal || looksLikeHostPort || looksLikeDomain else { return nil }

        return URL(string: "\(isLocal ? "http" : "https")://\(trimmed)")
    }

    /// Extract localhost dev-server URLs (a port is required) from one line of
    /// terminal output, after stripping ANSI escape codes.
    private static let serverURLRegex = try? NSRegularExpression(
        pattern: #"https?://(?:localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1\]):\d+(?:/[^\s'"<>)\]]*)?"#)

    public static func detectServerURLs(in line: String) -> [URL] {
        let clean = stripANSI(line)
        guard let re = serverURLRegex else { return [] }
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
    // CSI: ESC [ , parameter bytes 0x30–0x3F, intermediate bytes 0x20–0x2F, final byte 0x40–0x7E.
    private static let ansiRegex = try? NSRegularExpression(pattern: "\u{1B}\\[[0-?]*[ -/]*[@-~]")

    static func stripANSI(_ s: String) -> String {
        guard let re = ansiRegex else { return s }
        let ns = s as NSString
        return re.stringByReplacingMatches(in: s,
                                           range: NSRange(location: 0, length: ns.length),
                                           withTemplate: "")
    }
}
