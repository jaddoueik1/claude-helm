import Foundation

// MARK: - Param enums

public enum NodeType: String, Codable, Sendable {
    case session, orchestrator, workflow
}

public enum Effort: String, Codable, Sendable {
    case low, medium, high, xhigh, max
}

// Note: named `WorkflowPermissionMode` (not `PermissionMode`) to avoid colliding
// with the existing `PermissionMode` in Sources/HelmCore/Services/SessionManager.swift,
// which is used throughout the live session-launch UI and has different cases/semantics.
public enum WorkflowPermissionMode: String, Codable, Sendable {
    case `default`, acceptEdits, plan, bypassPermissions
}

public enum WorktreeMode: String, Codable, Sendable {
    case none
    case perAgent = "per-agent"
}

public enum NotifyTarget: String, Codable, Sendable {
    case desktop, phone, silent
}

public enum GateKind: String, Codable, Sendable {
    case auto, manual, conditional
}

/// Failure policy for a node. Encodes as `"halt"` / `"skip"` or `{ "retry": N }`.
/// `retry(n)` caps TOTAL launch attempts at n (the initial launch plus up to n−1 relaunches).
public enum OnFailure: Codable, Sendable, Equatable {
    case halt
    case skip
    case retry(Int)

    private enum CodingKeys: String, CodingKey { case retry }

    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let raw = try? single.decode(String.self) {
            switch raw {
            case "halt": self = .halt; return
            case "skip": self = .skip; return
            default: break
            }
        }
        let keyed = try decoder.container(keyedBy: CodingKeys.self)
        self = .retry(try keyed.decode(Int.self, forKey: .retry))
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .halt:
            var c = encoder.singleValueContainer(); try c.encode("halt")
        case .skip:
            var c = encoder.singleValueContainer(); try c.encode("skip")
        case .retry(let n):
            var c = encoder.container(keyedBy: CodingKeys.self); try c.encode(n, forKey: .retry)
        }
    }
}

// MARK: - Param set

/// A partial set of params. Every field is optional; `nil` means "inherit".
public struct ParamSet: Codable, Sendable, Equatable {
    public var model: String?
    public var effort: Effort?
    public var permissionMode: WorkflowPermissionMode?
    public var mcp: [String]?
    public var budget: Budget?
    public var parallelism: Int?
    public var timeout: Int?            // seconds
    public var onFailure: OnFailure?
    public var env: [String: String]?
    public var worktree: WorktreeMode?
    public var contextBudget: Int?      // max tokens of prior artifacts injected
    public var notify: NotifyTarget?
    public var maxDepth: Int?

    public init(
        model: String? = nil, effort: Effort? = nil, permissionMode: WorkflowPermissionMode? = nil,
        mcp: [String]? = nil, budget: Budget? = nil, parallelism: Int? = nil,
        timeout: Int? = nil, onFailure: OnFailure? = nil, env: [String: String]? = nil,
        worktree: WorktreeMode? = nil, contextBudget: Int? = nil,
        notify: NotifyTarget? = nil, maxDepth: Int? = nil
    ) {
        self.model = model; self.effort = effort; self.permissionMode = permissionMode
        self.mcp = mcp; self.budget = budget; self.parallelism = parallelism
        self.timeout = timeout; self.onFailure = onFailure; self.env = env
        self.worktree = worktree; self.contextBudget = contextBudget
        self.notify = notify; self.maxDepth = maxDepth
    }
}

public struct Budget: Codable, Sendable, Equatable {
    public var maxAgents: Int?
    public var tokens: Int?
    public init(maxAgents: Int? = nil, tokens: Int? = nil) {
        self.maxAgents = maxAgents; self.tokens = tokens
    }
}

// MARK: - Node + workflow definition

public struct Recipe: Codable, Sendable, Equatable {
    public var skill: String?
    /// The `prompt` key in YAML.
    public var promptTemplate: String?

    private enum CodingKeys: String, CodingKey { case skill, promptTemplate = "prompt" }

    public init(skill: String? = nil, promptTemplate: String? = nil) {
        self.skill = skill; self.promptTemplate = promptTemplate
    }
}

/// Binds a node input to another node's named output: `from: "<nodeId>.<outputName>"`.
public struct ArtifactBinding: Codable, Sendable, Equatable {
    public var from: String
    public init(from: String) { self.from = from }
}

/// One node in a workflow. Param fields are decoded from the node's top level
/// (e.g. `model: opus` is a sibling of `id`), not a nested `params` key.
public struct NodeDef: Codable, Sendable, Equatable {
    public var id: String
    public var needs: [String]
    public var type: NodeType
    public var recipe: Recipe
    public var params: ParamSet
    public var inputs: [String: ArtifactBinding]
    public var outputs: [String: String]   // output name -> glob
    public var gate: GateKind
    public var workflowRef: String?         // `workflow:` — target for a .workflow node
    public var with: [String: String]       // `with:` — templated run-params for the nested workflow

    private enum CodingKeys: String, CodingKey {
        case id, needs, type, recipe, inputs, outputs, gate, workflowRef = "workflow", with
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        needs = try c.decodeIfPresent([String].self, forKey: .needs) ?? []
        type = try c.decodeIfPresent(NodeType.self, forKey: .type) ?? .session
        recipe = try c.decodeIfPresent(Recipe.self, forKey: .recipe) ?? Recipe()
        inputs = try c.decodeIfPresent([String: ArtifactBinding].self, forKey: .inputs) ?? [:]
        outputs = try c.decodeIfPresent([String: String].self, forKey: .outputs) ?? [:]
        gate = try c.decodeIfPresent(GateKind.self, forKey: .gate) ?? .auto
        workflowRef = try c.decodeIfPresent(String.self, forKey: .workflowRef)
        with = try c.decodeIfPresent([String: String].self, forKey: .with) ?? [:]
        // Param fields live at the same level as the structural keys above.
        params = try ParamSet(from: decoder)
    }

    /// Test/programmatic constructor.
    public init(id: String, needs: [String] = [], type: NodeType = .session,
                recipe: Recipe, params: ParamSet = ParamSet(),
                workflowRef: String? = nil,
                inputs: [String: ArtifactBinding] = [:],
                with: [String: String] = [:],
                outputs: [String: String] = [:], gate: GateKind = .auto) {
        self.id = id; self.needs = needs; self.type = type; self.recipe = recipe
        self.params = params; self.inputs = inputs; self.outputs = outputs; self.gate = gate
        self.workflowRef = workflowRef; self.with = with
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        if !needs.isEmpty { try c.encode(needs, forKey: .needs) }
        if type != .session { try c.encode(type, forKey: .type) }
        // A workflow node has no meaningful recipe; only emit when it carries content.
        if recipe.skill != nil || recipe.promptTemplate != nil { try c.encode(recipe, forKey: .recipe) }
        if !inputs.isEmpty { try c.encode(inputs, forKey: .inputs) }
        if !outputs.isEmpty { try c.encode(outputs, forKey: .outputs) }
        if gate != .auto { try c.encode(gate, forKey: .gate) }
        try c.encodeIfPresent(workflowRef, forKey: .workflowRef)
        if !with.isEmpty { try c.encode(with, forKey: .with) }
        // Param fields live at the node's top level (same as decode).
        try params.encode(to: encoder)
    }
}

/// A launch-time parameter the user supplies (`feature`).
public struct RunInput: Codable, Sendable, Equatable {
    public var name: String
    public var prompt: String
    public var required: Bool

    private enum CodingKeys: String, CodingKey { case name, prompt, required }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        prompt = try c.decodeIfPresent(String.self, forKey: .prompt) ?? name
        required = try c.decodeIfPresent(Bool.self, forKey: .required) ?? false
    }

    public init(name: String, prompt: String, required: Bool = false) {
        self.name = name; self.prompt = prompt; self.required = required
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        // Always emit prompt/required — cheap, and keeps authored files self-documenting.
        try c.encode(prompt, forKey: .prompt)
        try c.encode(required, forKey: .required)
    }
}

/// A parsed workflow definition.
public struct WorkflowDocument: Codable, Sendable, Equatable {
    public var apiVersion: String
    public var name: String
    public var version: Int
    public var description: String?
    public var defaults: ParamSet
    public var params: [RunInput]
    public var nodes: [NodeDef]

    private enum CodingKeys: String, CodingKey {
        case apiVersion, name, version, description, defaults, params, nodes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        apiVersion = try c.decodeIfPresent(String.self, forKey: .apiVersion) ?? "helm/v1"
        name = try c.decode(String.self, forKey: .name)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        description = try c.decodeIfPresent(String.self, forKey: .description)
        defaults = try c.decodeIfPresent(ParamSet.self, forKey: .defaults) ?? ParamSet()
        params = try c.decodeIfPresent([RunInput].self, forKey: .params) ?? []
        nodes = try c.decode([NodeDef].self, forKey: .nodes)
    }

    public init(apiVersion: String = "helm/v1", name: String, version: Int = 1,
                description: String? = nil, defaults: ParamSet = ParamSet(),
                params: [RunInput] = [], nodes: [NodeDef]) {
        self.apiVersion = apiVersion; self.name = name; self.version = version
        self.description = description; self.defaults = defaults
        self.params = params; self.nodes = nodes
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        // Always emit apiVersion/version for schema clarity, even at defaults.
        try c.encode(apiVersion, forKey: .apiVersion)
        try c.encode(name, forKey: .name)
        try c.encode(version, forKey: .version)
        try c.encodeIfPresent(description, forKey: .description)
        if defaults != ParamSet() { try c.encode(defaults, forKey: .defaults) }
        if !params.isEmpty { try c.encode(params, forKey: .params) }
        try c.encode(nodes, forKey: .nodes)
    }
}
