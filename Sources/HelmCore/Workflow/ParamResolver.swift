import Foundation

extension Budget {
    /// Return a budget whose numeric fields never exceed `cap`'s set fields.
    public func clamped(to cap: Budget) -> Budget {
        func clamp(_ value: Int?, _ ceiling: Int?) -> Int? {
            switch (value, ceiling) {
            case let (v?, c?): return Swift.min(v, c)
            case let (v?, nil): return v
            case let (nil, c?): return c
            case (nil, nil): return nil
            }
        }
        return Budget(maxAgents: clamp(maxAgents, cap.maxAgents),
                      tokens: clamp(tokens, cap.tokens))
    }
}

/// Folds an ordered list of partial param layers (highest priority first) into a
/// single fully-defaulted ``ParamSet``.
public struct ParamResolver {
    public init() {}

    public func resolve(layers: [ParamSet]) -> ParamSet {
        func first<T>(_ keyPath: KeyPath<ParamSet, T?>) -> T? {
            for layer in layers { if let v = layer[keyPath: keyPath] { return v } }
            return nil
        }
        var out = ParamSet()
        out.model = first(\.model)
        out.effort = first(\.effort)
        out.permissionMode = first(\.permissionMode) ?? .default
        out.mcp = first(\.mcp)
        out.budget = first(\.budget)
        out.parallelism = first(\.parallelism) ?? 1
        out.timeout = first(\.timeout)
        out.onFailure = first(\.onFailure) ?? .halt
        out.env = first(\.env)
        out.worktree = first(\.worktree) ?? WorktreeMode.none
        out.contextBudget = first(\.contextBudget) ?? 0
        out.notify = first(\.notify) ?? .desktop
        out.maxDepth = first(\.maxDepth) ?? 2
        return out
    }
}
