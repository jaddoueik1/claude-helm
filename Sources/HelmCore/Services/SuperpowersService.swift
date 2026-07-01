import Foundation

/// Discovers and reads a project's superpowers specs/plans.
public enum SuperpowersService {
    static let specsRel = "docs/superpowers/specs"
    static let plansRel = "docs/superpowers/plans"

    /// Sort a group: date descending, dated before undated, then title ascending.
    public static func sorted(_ docs: [SuperDoc]) -> [SuperDoc] {
        docs.sorted { a, b in
            switch (a.date, b.date) {
            case let (x?, y?):
                if x != y { return x > y }
                return a.title.lowercased() < b.title.lowercased()
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return a.title.lowercased() < b.title.lowercased()
            }
        }
    }
}
