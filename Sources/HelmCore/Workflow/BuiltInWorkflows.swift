import Foundation

/// Workflows Helm ships as global defaults. Kept as source (not a bundled
/// resource) so they load identically in tests and in the packaged app.
public enum BuiltInWorkflows {
    public static let newFeatureName = "new-feature"

    /// Brainstorm → spec → plan → build, each a real Claude session, spec/plan
    /// gated for human approval. Phase 1B ships this as a `.session` graph; the
    /// `.orchestrator` build node is Phase 2.
    public static let newFeatureYAML = """
    apiVersion: helm/v1
    name: new-feature
    description: Brainstorm a spec, plan it, then build it.
    version: 1

    defaults:
      model: sonnet
      effort: high
      permissionMode: acceptEdits

    params:
      - { name: feature, prompt: "What are we building?", required: true }

    nodes:
      - id: spec
        recipe: { skill: brainstorming, prompt: "Write a design spec for: {{feature}}" }
        outputs: { spec: "docs/superpowers/specs/*-design.md" }
        gate: manual

      - id: plan
        needs: [spec]
        recipe: { skill: writing-plans, prompt: "Write an implementation plan from the approved spec at {{spec}}" }
        inputs: { spec: { from: spec.spec } }
        outputs: { plan: "docs/superpowers/plans/*.md" }
        gate: manual

      - id: build
        needs: [plan]
        recipe: { skill: executing-plans, prompt: "Execute the plan at {{plan}} task by task." }
        inputs: { plan: { from: plan.plan } }
        model: opus
        gate: auto
    """

    /// name → yaml for every built-in workflow.
    public static let all: [String: String] = [newFeatureName: newFeatureYAML]
}
