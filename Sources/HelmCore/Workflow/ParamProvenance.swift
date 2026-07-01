import Foundation

/// Which layer of the resolution chain supplied a resolved param value.
public enum ParamLayer: String, Sendable, Equatable {
    case node, workflow, builtIn
}

/// Derives, per param key, whether the resolved value came from the node, the
/// workflow defaults, or a built-in default. (Space/global scope-default and
/// per-launch override layers aren't materialized in Phase 1B, so they don't
/// appear yet.) Pure — drives the inspector's layer badges.
public enum ParamProvenance {
    public static func layer<T>(_ keyPath: KeyPath<ParamSet, T?>,
                                node: ParamSet, defaults: ParamSet) -> ParamLayer {
        if node[keyPath: keyPath] != nil { return .node }
        if defaults[keyPath: keyPath] != nil { return .workflow }
        return .builtIn
    }
}
