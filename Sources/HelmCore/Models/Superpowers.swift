import Foundation

/// A discovered superpowers document (a spec or a plan) belonging to a project.
public struct SuperDoc: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable, Hashable { case spec, plan }

    public var kind: Kind
    public var fileName: String
    /// Path relative to the project root, e.g. `docs/superpowers/specs/foo.md`. Stable id.
    public var relPath: String
    public var title: String
    /// `YYYY-MM-DD` parsed from the filename prefix, when present.
    public var date: String?
    public var sizeBytes: Int

    public var id: String { relPath }

    public init(kind: Kind, fileName: String, relPath: String, title: String, date: String?, sizeBytes: Int) {
        self.kind = kind; self.fileName = fileName; self.relPath = relPath
        self.title = title; self.date = date; self.sizeBytes = sizeBytes
    }

    /// Build a doc from a filename, deriving the title + date per the shared rules.
    public static func make(kind: Kind, fileName: String, dirRelPath: String, sizeBytes: Int) -> SuperDoc {
        var stem = fileName
        if stem.lowercased().hasSuffix(".md") { stem = String(stem.dropLast(3)) }

        var date: String? = nil
        var rest = stem
        if let (d, r) = datePrefix(stem) { date = d; rest = r }
        if kind == .spec, rest.hasSuffix("-design") { rest = String(rest.dropLast("-design".count)) }

        return SuperDoc(kind: kind, fileName: fileName, relPath: dirRelPath + "/" + fileName,
                        title: titleize(rest), date: date, sizeBytes: sizeBytes)
    }

    /// Match `^YYYY-MM-DD-(.+)$`; return (date, rest) or nil.
    static func datePrefix(_ s: String) -> (String, String)? {
        let parts = s.split(separator: "-", maxSplits: 3, omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        let (y, mo, d) = (parts[0], parts[1], parts[2])
        guard y.count == 4, mo.count == 2, d.count == 2,
              y.allSatisfy(\.isNumber), mo.allSatisfy(\.isNumber), d.allSatisfy(\.isNumber),
              !parts[3].isEmpty else { return nil }
        return ("\(y)-\(mo)-\(d)", String(parts[3]))
    }

    static func titleize(_ s: String) -> String {
        let spaced = s.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ")
        guard let first = spaced.first else { return spaced }
        return first.uppercased() + spaced.dropFirst()
    }
}

/// The specs + plans found under a project's `docs/superpowers/`.
public struct SuperpowersListing: Sendable, Equatable {
    public var available: Bool
    public var specs: [SuperDoc]
    public var plans: [SuperDoc]
    public init(available: Bool, specs: [SuperDoc], plans: [SuperDoc]) {
        self.available = available; self.specs = specs; self.plans = plans
    }
    public static let empty = SuperpowersListing(available: false, specs: [], plans: [])
}

public enum SuperpowersError: Error, Equatable { case invalidPath, tooLarge, unreadable }
