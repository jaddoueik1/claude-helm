import Foundation
import HelmCore

/// SwiftUI-friendly editing state for the builder. Rows carry stable `UUID`s so
/// `ForEach` identity survives edits. `toDocument()` produces the real
/// `WorkflowDocument` that gets validated and saved; `from(_:)` loads one back.
struct RunParamDraft: Identifiable, Equatable {
    let id = UUID()
    var name = ""
    var prompt = ""
    var required = false
}

struct OutputDraft: Identifiable, Equatable {
    let id = UUID()
    var name = ""
    var glob = ""
}

struct InputDraft: Identifiable, Equatable {
    let id = UUID()
    var name = ""
    var fromNode = ""
    var fromOutput = ""
}

struct NodeDraft: Identifiable, Equatable {
    let id = UUID()
    var nodeID = ""
    var skill = ""
    var prompt = ""
    var needs: Set<String> = []
    var gate: GateKind = .auto
    var outputs: [OutputDraft] = []
    var inputs: [InputDraft] = []
    // Advanced (collapsed by default). Empty/nil = inherit.
    var model = ""
    var effort: Effort?
    var permission: WorkflowPermissionMode?
    var showAdvanced = false
}

struct WorkflowDraftModel: Equatable {
    var name = ""
    var descriptionText = ""
    var scope: WorkflowScope = .project
    var params: [RunParamDraft] = []
    var nodes: [NodeDraft] = []

    /// A brand-new draft seeded with one empty node so the form isn't blank.
    static func blank(scope: WorkflowScope) -> WorkflowDraftModel {
        var m = WorkflowDraftModel()
        m.scope = scope
        m.nodes = [NodeDraft()]
        return m
    }

    /// Assemble the real document. Empty optional fields collapse to `nil`/inherit.
    func toDocument() -> WorkflowDocument {
        WorkflowDocument(
            name: name,
            description: descriptionText.isEmpty ? nil : descriptionText,
            params: params.filter { !$0.name.isEmpty }.map {
                RunInput(name: $0.name, prompt: $0.prompt.isEmpty ? $0.name : $0.prompt, required: $0.required)
            },
            nodes: nodes.map { n in
                var ps = ParamSet()
                ps.model = n.model.isEmpty ? nil : n.model
                ps.effort = n.effort
                ps.permissionMode = n.permission
                let outs = Dictionary(
                    n.outputs.filter { !$0.name.isEmpty }.map { ($0.name, $0.glob) },
                    uniquingKeysWith: { _, last in last })
                let ins = Dictionary(
                    n.inputs
                        .filter { !$0.name.isEmpty && !$0.fromNode.isEmpty && !$0.fromOutput.isEmpty }
                        .map { ($0.name, ArtifactBinding(from: "\($0.fromNode).\($0.fromOutput)")) },
                    uniquingKeysWith: { _, last in last })
                return NodeDef(
                    id: n.nodeID,
                    needs: n.needs.sorted(),
                    recipe: Recipe(skill: n.skill.isEmpty ? nil : n.skill,
                                   promptTemplate: n.prompt.isEmpty ? nil : n.prompt),
                    params: ps, inputs: ins, outputs: outs, gate: n.gate)
            })
    }

    /// Load an existing document into editable rows.
    static func from(_ doc: WorkflowDocument, name: String, scope: WorkflowScope) -> WorkflowDraftModel {
        var m = WorkflowDraftModel()
        m.name = name
        m.descriptionText = doc.description ?? ""
        m.scope = scope
        m.params = doc.params.map { RunParamDraft(name: $0.name, prompt: $0.prompt, required: $0.required) }
        m.nodes = doc.nodes.map { nd in
            var d = NodeDraft()
            d.nodeID = nd.id
            d.skill = nd.recipe.skill ?? ""
            d.prompt = nd.recipe.promptTemplate ?? ""
            d.needs = Set(nd.needs)
            d.gate = nd.gate
            d.outputs = nd.outputs.map { OutputDraft(name: $0.key, glob: $0.value) }
            d.inputs = nd.inputs.map { (key, binding) in
                let parts = binding.from.split(separator: ".", maxSplits: 1).map(String.init)
                return InputDraft(name: key,
                                  fromNode: parts.first ?? "",
                                  fromOutput: parts.count > 1 ? parts[1] : "")
            }
            d.model = nd.params.model ?? ""
            d.effort = nd.params.effort
            d.permission = nd.params.permissionMode
            d.showAdvanced = nd.params.model != nil || nd.params.effort != nil || nd.params.permissionMode != nil
            return d
        }
        return m
    }
}
