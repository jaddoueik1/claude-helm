import Foundation

/// A single plan limit gauge from `/usage`, e.g. "Current session: 44% used".
public struct UsageLimit: Sendable, Equatable, Identifiable {
    public var label: String
    public var percent: Int
    public var resets: String?
    public var id: String { label }

    public init(label: String, percent: Int, resets: String?) {
        self.label = label
        self.percent = percent
        self.resets = resets
    }
}

/// A "contributing usage" block, e.g. "Last 24h · 1030 requests · 9 sessions".
public struct UsageSection: Sendable, Equatable, Identifiable {
    public var title: String
    public var subtitle: String?
    public var items: [String]
    public var id: String { title }

    public init(title: String, subtitle: String?, items: [String]) {
        self.title = title
        self.subtitle = subtitle
        self.items = items
    }
}

/// Structured form of the `/usage` text output, for pretty rendering. Falls back
/// to `raw` if nothing structured could be parsed (format changed).
public struct UsageReport: Sendable, Equatable {
    public var headline: String?
    public var note: String?
    public var limits: [UsageLimit]
    public var sections: [UsageSection]
    public var raw: String

    public var hasStructure: Bool { !limits.isEmpty || !sections.isEmpty }

    public static func parse(_ text: String) -> UsageReport {
        var headline: String?
        var note: String?
        var limits: [UsageLimit] = []
        var sections: [UsageSection] = []
        var current: UsageSection?

        func flush() {
            if let c = current { sections.append(c); current = nil }
        }

        for rawLine in text.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }

            if let limit = parseLimit(trimmed) {
                limits.append(limit)
                continue
            }

            if trimmed.hasPrefix("Last ") {
                flush()
                let parts = trimmed.components(separatedBy: " · ")
                current = UsageSection(
                    title: parts.first ?? trimmed,
                    subtitle: parts.count > 1 ? parts.dropFirst().joined(separator: " · ") : nil,
                    items: []
                )
                continue
            }

            let isIndented = rawLine.first == " " || rawLine.first == "\t"
            if isIndented, current != nil {
                current?.items.append(trimmed)
                continue
            }

            if trimmed.hasPrefix("Approximate") || trimmed.lowercased().contains("does not include") {
                note = trimmed
                continue
            }
            if trimmed.hasPrefix("What's contributing") {
                flush()
                continue
            }

            if headline == nil, limits.isEmpty, sections.isEmpty, current == nil {
                headline = trimmed
                continue
            }
            if current != nil { current?.items.append(trimmed) }
        }
        flush()

        return UsageReport(headline: headline, note: note, limits: limits, sections: sections, raw: text)
    }

    /// Parses "<label>: <N>% used · resets <when>". Splits on the FIRST colon so
    /// reset times like "5:10am" don't confuse the label split.
    static func parseLimit(_ s: String) -> UsageLimit? {
        guard s.contains("% used"), let colon = s.range(of: ":") else { return nil }
        let label = String(s[..<colon.lowerBound]).trimmingCharacters(in: .whitespaces)
        let rest = String(s[colon.upperBound...]).trimmingCharacters(in: .whitespaces)
        guard let pctRange = rest.range(of: "% used") else { return nil }
        let pctStr = rest[..<pctRange.lowerBound].trimmingCharacters(in: .whitespaces)
        guard let percent = Int(pctStr) else { return nil }
        var resets: String?
        if let r = rest.range(of: "resets ") {
            resets = String(rest[r.upperBound...]).trimmingCharacters(in: .whitespaces)
        }
        return UsageLimit(label: label, percent: percent, resets: resets)
    }
}
