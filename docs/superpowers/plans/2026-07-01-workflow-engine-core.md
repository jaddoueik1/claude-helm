# Workflow Engine Core (Phase 1A) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build a pure, headless, fully unit-tested workflow engine in `HelmCore` — load a YAML workflow, resolve params across scopes, schedule its node DAG, validate file artifacts, persist run state, and drive the whole run loop through a launcher seam — with no SwiftUI and no real `claude` process.

**Architecture:** All logic lands in a new `Sources/HelmCore/Workflow/` module of small, single-responsibility files. The orchestration loop is a pure, effect-based `WorkflowEngine`: it emits `EngineEffect`s (launch this node, await this gate, finished) and consumes `EngineEvent`s (session stopped, gate approved). The app layer (Phase 1B) interprets effects against real sessions; tests interpret them against a fake launcher writing fake artifacts. This keeps the entire run loop deterministically testable.

**Tech Stack:** Swift 6 toolchain / language mode v5, macOS 14, XCTest, [Yams](https://github.com/jpsim/Yams) for YAML, `Codable` + JSON for run persistence (mirrors `WorkspaceStore`).

**Reference (read before starting):**
- Spec: `docs/superpowers/specs/2026-07-01-helm-workflow-engine-design.md`
- Style to mirror: `Sources/HelmCore/Models/Workspace.swift`, `Sources/HelmCore/Services/WorkspaceStore.swift`
- Test style to mirror: `Tests/HelmCoreTests/WorkspaceStoreTests.swift`

---

## File Structure

**New files (`Sources/HelmCore/Workflow/`):**
- `WorkflowModels.swift` — definition models + enums (`WorkflowDocument`, `NodeDef`, `ParamSet`, `Recipe`, `Budget`, `ArtifactBinding`, all enums).
- `WorkflowParser.swift` — YAML string → `WorkflowDocument` (+ `WorkflowError`).
- `WorkflowResolver.swift` — locate workflows across global/space/project, apply precedence.
- `ParamResolver.swift` — fold param layers into one resolved `ParamSet`; `Budget.clamped(to:)`.
- `WorkflowRun.swift` — run-state models (`WorkflowRun`, `NodeRun`, status enums).
- `WorkflowScheduler.swift` — pure DAG: runnable nodes, cycle detection.
- `ArtifactStore.swift` — glob-by-recency output resolution + input binding.
- `RunStore.swift` — persist/load `run.json`.
- `SessionLauncher.swift` — launcher protocol seam + effect/event/launch types.
- `WorkflowEngine.swift` — the pure run loop.

**Modified:**
- `Package.swift` — add Yams dependency to `HelmCore`.

**New tests (`Tests/HelmCoreTests/Workflow/`):** one file per component, plus `WorkflowEngineTests.swift` for the end-to-end loop.

---

## Task 1: Add the Yams dependency

**Files:**
- Modify: `Package.swift`

- [ ] **Step 1: Add the package dependency and wire it into `HelmCore`**

Replace the `dependencies:` array and the `HelmCore` target in `Package.swift` with:

```swift
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", from: "1.2.0"),
        .package(url: "https://github.com/httpswift/swifter", from: "1.5.0"),
        .package(url: "https://github.com/jpsim/Yams", from: "5.1.0"),
    ],
    targets: [
        // Pure logic + models. No SwiftUI/AppKit so it stays unit-testable.
        .target(
            name: "HelmCore",
            dependencies: [
                .product(name: "Yams", package: "Yams"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
```

(Leave the `Helm` and `HelmCoreTests` targets unchanged.)

- [ ] **Step 2: Resolve and build to verify the dependency**

Run: `swift build`
Expected: build succeeds; Yams is fetched and `Package.resolved` updates.

- [ ] **Step 3: Commit**

```bash
git add Package.swift Package.resolved
git commit -m "build(workflow): add Yams dependency to HelmCore"
```

---

## Task 2: Definition models

**Files:**
- Create: `Sources/HelmCore/Workflow/WorkflowModels.swift`
- Test: `Tests/HelmCoreTests/Workflow/WorkflowModelsTests.swift`

- [ ] **Step 1: Write the failing test**

Create `Tests/HelmCoreTests/Workflow/WorkflowModelsTests.swift`:

```swift
import XCTest
@testable import HelmCore

final class WorkflowModelsTests: XCTestCase {
    func testParamSetDefaultsAreAllNil() {
        let p = ParamSet()
        XCTAssertNil(p.model)
        XCTAssertNil(p.effort)
        XCTAssertNil(p.budget)
        XCTAssertNil(p.worktree)
    }

    func testOnFailureRetryRoundTripsThroughCodable() throws {
        let value = OnFailure.retry(3)
        let data = try JSONEncoder().encode(value)
        let decoded = try JSONDecoder().decode(OnFailure.self, from: data)
        XCTAssertEqual(decoded, .retry(3))
    }

    func testOnFailureHaltEncodesAsString() throws {
        let data = try JSONEncoder().encode(OnFailure.halt)
        XCTAssertEqual(String(data: data, encoding: .utf8), "\"halt\"")
    }

    func testParamSetCodableRoundTrip() throws {
        var p = ParamSet()
        p.model = "opus"
        p.effort = .max
        p.budget = Budget(maxAgents: 6, tokens: 1_500_000)
        let data = try JSONEncoder().encode(p)
        let decoded = try JSONDecoder().decode(ParamSet.self, from: data)
        XCTAssertEqual(decoded, p)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter WorkflowModelsTests`
Expected: FAIL — `cannot find 'ParamSet' in scope`.

- [ ] **Step 3: Write the models**

Create `Sources/HelmCore/Workflow/WorkflowModels.swift`:

```swift
import Foundation

// MARK: - Param enums

public enum NodeType: String, Codable, Sendable {
    case session, orchestrator, workflow
}

public enum Effort: String, Codable, Sendable {
    case low, medium, high, xhigh, max
}

public enum PermissionMode: String, Codable, Sendable {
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
    public var permissionMode: PermissionMode?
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
        model: String? = nil, effort: Effort? = nil, permissionMode: PermissionMode? = nil,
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
public struct NodeDef: Decodable, Sendable, Equatable {
    public var id: String
    public var needs: [String]
    public var type: NodeType
    public var recipe: Recipe
    public var params: ParamSet
    public var inputs: [String: ArtifactBinding]
    public var outputs: [String: String]   // output name -> glob
    public var gate: GateKind

    private enum CodingKeys: String, CodingKey {
        case id, needs, type, recipe, inputs, outputs, gate
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        needs = try c.decodeIfPresent([String].self, forKey: .needs) ?? []
        type = try c.decodeIfPresent(NodeType.self, forKey: .type) ?? .session
        recipe = try c.decode(Recipe.self, forKey: .recipe)
        inputs = try c.decodeIfPresent([String: ArtifactBinding].self, forKey: .inputs) ?? [:]
        outputs = try c.decodeIfPresent([String: String].self, forKey: .outputs) ?? [:]
        gate = try c.decodeIfPresent(GateKind.self, forKey: .gate) ?? .auto
        // Param fields live at the same level as the structural keys above.
        params = try ParamSet(from: decoder)
    }

    /// Test/programmatic constructor.
    public init(id: String, needs: [String] = [], type: NodeType = .session,
                recipe: Recipe, params: ParamSet = ParamSet(),
                inputs: [String: ArtifactBinding] = [:],
                outputs: [String: String] = [:], gate: GateKind = .auto) {
        self.id = id; self.needs = needs; self.type = type; self.recipe = recipe
        self.params = params; self.inputs = inputs; self.outputs = outputs; self.gate = gate
    }
}

/// A launch-time parameter the user supplies (`feature`).
public struct RunInput: Decodable, Sendable, Equatable {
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
}

/// A parsed workflow definition.
public struct WorkflowDocument: Decodable, Sendable, Equatable {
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
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter WorkflowModelsTests`
Expected: PASS (4 tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/HelmCore/Workflow/WorkflowModels.swift Tests/HelmCoreTests/Workflow/WorkflowModelsTests.swift
git commit -m "feat(workflow): add definition models"
```

---

## Task 3: YAML parser

**Files:**
- Create: `Sources/HelmCore/Workflow/WorkflowParser.swift`
- Test: `Tests/HelmCoreTests/Workflow/WorkflowParserTests.swift`

- [ ] **Step 1: Write the failing test**

Create `Tests/HelmCoreTests/Workflow/WorkflowParserTests.swift`:

```swift
import XCTest
@testable import HelmCore

final class WorkflowParserTests: XCTestCase {
    private let yaml = """
    apiVersion: helm/v1
    name: new-feature
    version: 1
    defaults:
      model: sonnet
      effort: high
      permissionMode: acceptEdits
    params:
      - { name: feature, prompt: "What are we building?", required: true }
    nodes:
      - id: spec
        recipe: { skill: brainstorming, prompt: "Spec for: {{feature}}" }
        outputs: { spec: "docs/superpowers/specs/*-design.md" }
        gate: manual
      - id: plan
        needs: [spec]
        recipe: { skill: writing-plans, prompt: "Plan from {{spec}}" }
        inputs: { spec: { from: spec.spec } }
        outputs: { plan: "docs/superpowers/plans/*-plan.md" }
        gate: manual
      - id: build
        needs: [plan]
        recipe: { prompt: "Execute {{plan}}." }
        inputs: { plan: { from: plan.plan } }
        model: opus
        budget: { maxAgents: 6, tokens: 1500000 }
    """

    func testParsesTopLevelAndDefaults() throws {
        let doc = try WorkflowParser.parse(yaml: yaml)
        XCTAssertEqual(doc.name, "new-feature")
        XCTAssertEqual(doc.defaults.model, "sonnet")
        XCTAssertEqual(doc.defaults.effort, .high)
        XCTAssertEqual(doc.params.first?.name, "feature")
        XCTAssertTrue(doc.params.first?.required ?? false)
        XCTAssertEqual(doc.nodes.count, 3)
    }

    func testNodeLevelParamsDecodeFromTopLevel() throws {
        let doc = try WorkflowParser.parse(yaml: yaml)
        let build = doc.nodes.first { $0.id == "build" }!
        XCTAssertEqual(build.params.model, "opus")
        XCTAssertEqual(build.params.budget?.maxAgents, 6)
        XCTAssertEqual(build.needs, ["plan"])
        XCTAssertEqual(build.inputs["plan"]?.from, "plan.plan")
    }

    func testGateAndTypeDefaults() throws {
        let doc = try WorkflowParser.parse(yaml: yaml)
        let spec = doc.nodes.first { $0.id == "spec" }!
        let build = doc.nodes.first { $0.id == "build" }!
        XCTAssertEqual(spec.gate, .manual)
        XCTAssertEqual(build.gate, .auto)        // defaulted
        XCTAssertEqual(build.type, .session)     // defaulted
    }

    func testMalformedYamlThrows() {
        XCTAssertThrowsError(try WorkflowParser.parse(yaml: "name: [unterminated"))
    }

    func testMissingNameThrows() {
        XCTAssertThrowsError(try WorkflowParser.parse(yaml: "nodes: []"))
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter WorkflowParserTests`
Expected: FAIL — `cannot find 'WorkflowParser' in scope`.

- [ ] **Step 3: Write the parser**

Create `Sources/HelmCore/Workflow/WorkflowParser.swift`:

```swift
import Foundation
import Yams

public enum WorkflowError: Error, Equatable {
    case parse(String)
    case validation(String)
}

public enum WorkflowParser {
    /// Parse a YAML string into a ``WorkflowDocument``.
    public static func parse(yaml: String) throws -> WorkflowDocument {
        let decoder = YAMLDecoder()
        let doc: WorkflowDocument
        do {
            doc = try decoder.decode(WorkflowDocument.self, from: yaml)
        } catch {
            throw WorkflowError.parse(String(describing: error))
        }
        try validate(doc)
        return doc
    }

    private static func validate(_ doc: WorkflowDocument) throws {
        guard !doc.name.isEmpty else { throw WorkflowError.validation("workflow name is required") }
        var ids = Set<String>()
        for node in doc.nodes {
            guard !node.id.isEmpty else { throw WorkflowError.validation("node id is required") }
            guard ids.insert(node.id).inserted else {
                throw WorkflowError.validation("duplicate node id: \(node.id)")
            }
            guard node.recipe.skill != nil || node.recipe.promptTemplate != nil else {
                throw WorkflowError.validation("node \(node.id) needs a skill or prompt")
            }
        }
        for node in doc.nodes {
            for dep in node.needs where !ids.contains(dep) {
                throw WorkflowError.validation("node \(node.id) needs unknown node: \(dep)")
            }
        }
    }
}
```

(`testMissingNameThrows` passes because YAML without `name` fails `WorkflowDocument`'s `decode(String.self, forKey: .name)`, surfacing as `WorkflowError.parse`.)

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter WorkflowParserTests`
Expected: PASS (5 tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/HelmCore/Workflow/WorkflowParser.swift Tests/HelmCoreTests/Workflow/WorkflowParserTests.swift
git commit -m "feat(workflow): add YAML parser with validation"
```

---

## Task 4: Scope resolver

**Files:**
- Create: `Sources/HelmCore/Workflow/WorkflowResolver.swift`
- Test: `Tests/HelmCoreTests/Workflow/WorkflowResolverTests.swift`

- [ ] **Step 1: Write the failing test**

Create `Tests/HelmCoreTests/Workflow/WorkflowResolverTests.swift`:

```swift
import XCTest
@testable import HelmCore

final class WorkflowResolverTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("helm-wf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ name: String, in dir: URL, named: String) throws -> URL {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(named).yaml")
        try "name: \(name)\nnodes: []\n".write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func testProjectShadowsSpaceShadowsGlobal() throws {
        let global = root.appendingPathComponent("global")
        let space = root.appendingPathComponent("space")
        let project = root.appendingPathComponent("project/.helm/workflows")
        _ = try write("from-global", in: global, named: "new-feature")
        _ = try write("from-space", in: space, named: "new-feature")
        _ = try write("from-project", in: project, named: "new-feature")

        let resolver = WorkflowResolver(globalDir: global, spaceDir: space, projectDir: project)
        let located = resolver.locate(name: "new-feature")
        XCTAssertEqual(located?.scope, .project)
    }

    func testListAllDedupesByPrecedence() throws {
        let global = root.appendingPathComponent("global")
        let project = root.appendingPathComponent("project/.helm/workflows")
        _ = try write("g", in: global, named: "shared")
        _ = try write("g2", in: global, named: "only-global")
        _ = try write("p", in: project, named: "shared")

        let resolver = WorkflowResolver(globalDir: global, spaceDir: nil, projectDir: project)
        let all = resolver.list()
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(all.first { $0.name == "shared" }?.scope, .project)
        XCTAssertEqual(all.first { $0.name == "only-global" }?.scope, .global)
    }

    func testMissingReturnsNil() {
        let resolver = WorkflowResolver(globalDir: root, spaceDir: nil, projectDir: nil)
        XCTAssertNil(resolver.locate(name: "nope"))
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter WorkflowResolverTests`
Expected: FAIL — `cannot find 'WorkflowResolver' in scope`.

- [ ] **Step 3: Write the resolver**

Create `Sources/HelmCore/Workflow/WorkflowResolver.swift`:

```swift
import Foundation

public enum WorkflowScope: String, Sendable, Comparable {
    case global, space, project
    private var rank: Int { switch self { case .global: 0; case .space: 1; case .project: 2 } }
    public static func < (l: WorkflowScope, r: WorkflowScope) -> Bool { l.rank < r.rank }
}

/// A located workflow file and the scope it came from.
public struct WorkflowLocation: Sendable, Equatable {
    public var name: String
    public var scope: WorkflowScope
    public var url: URL
}

/// Finds workflow YAML files across the three scopes and applies
/// precedence: project › space › global.
public struct WorkflowResolver {
    private let dirs: [(WorkflowScope, URL)]

    public init(globalDir: URL?, spaceDir: URL?, projectDir: URL?) {
        var d: [(WorkflowScope, URL)] = []
        if let g = globalDir { d.append((.global, g)) }
        if let s = spaceDir { d.append((.space, s)) }
        if let p = projectDir { d.append((.project, p)) }
        self.dirs = d
    }

    /// All available workflows, most-specific scope winning on name collisions.
    public func list() -> [WorkflowLocation] {
        var byName: [String: WorkflowLocation] = [:]
        for (scope, dir) in dirs {
            for url in yamlFiles(in: dir) {
                let name = url.deletingPathExtension().lastPathComponent
                if let existing = byName[name], existing.scope >= scope { continue }
                byName[name] = WorkflowLocation(name: name, scope: scope, url: url)
            }
        }
        return byName.values.sorted { $0.name < $1.name }
    }

    public func locate(name: String) -> WorkflowLocation? {
        list().first { $0.name == name }
    }

    private func yamlFiles(in dir: URL) -> [URL] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return []
        }
        return items.filter { $0.pathExtension == "yaml" || $0.pathExtension == "yml" }
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter WorkflowResolverTests`
Expected: PASS (3 tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/HelmCore/Workflow/WorkflowResolver.swift Tests/HelmCoreTests/Workflow/WorkflowResolverTests.swift
git commit -m "feat(workflow): add scope resolver with precedence"
```

---

## Task 5: Param resolver

**Files:**
- Create: `Sources/HelmCore/Workflow/ParamResolver.swift`
- Test: `Tests/HelmCoreTests/Workflow/ParamResolverTests.swift`

- [ ] **Step 1: Write the failing test**

Create `Tests/HelmCoreTests/Workflow/ParamResolverTests.swift`:

```swift
import XCTest
@testable import HelmCore

final class ParamResolverTests: XCTestCase {
    func testHigherPriorityLayerWins() {
        var workflow = ParamSet(); workflow.model = "sonnet"; workflow.effort = .high
        var node = ParamSet(); node.model = "opus"          // node overrides model
        // layers ordered highest -> lowest priority
        let r = ParamResolver().resolve(layers: [node, workflow])
        XCTAssertEqual(r.model, "opus")   // from node
        XCTAssertEqual(r.effort, .high)   // inherited from workflow
    }

    func testScopeDefaultsCascade() {
        var global = ParamSet(); global.permissionMode = .default
        var space = ParamSet(); space.permissionMode = .plan
        let r = ParamResolver().resolve(layers: [space, global])
        XCTAssertEqual(r.permissionMode, .plan)
    }

    func testBuiltInDefaultsFillUnsetFields() {
        let r = ParamResolver().resolve(layers: [ParamSet()])
        XCTAssertEqual(r.permissionMode, .default)
        XCTAssertEqual(r.onFailure, .halt)
        XCTAssertEqual(r.parallelism, 1)
        XCTAssertEqual(r.worktree, WorktreeMode.none)
        XCTAssertEqual(r.notify, .desktop)
        XCTAssertEqual(r.maxDepth, 2)
        XCTAssertEqual(r.contextBudget, 0)
    }

    func testBudgetClampNeverRaisesCap() {
        let cap = Budget(maxAgents: 6, tokens: 1_000_000)
        let assigned = Budget(maxAgents: 99, tokens: 5_000_000)
        let clamped = assigned.clamped(to: cap)
        XCTAssertEqual(clamped.maxAgents, 6)
        XCTAssertEqual(clamped.tokens, 1_000_000)
    }

    func testBudgetClampKeepsLowerValues() {
        let cap = Budget(maxAgents: 6, tokens: 1_000_000)
        let assigned = Budget(maxAgents: 2, tokens: 500_000)
        let clamped = assigned.clamped(to: cap)
        XCTAssertEqual(clamped.maxAgents, 2)
        XCTAssertEqual(clamped.tokens, 500_000)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter ParamResolverTests`
Expected: FAIL — `cannot find 'ParamResolver' in scope`.

- [ ] **Step 3: Write the resolver**

Create `Sources/HelmCore/Workflow/ParamResolver.swift`:

```swift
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
        out.worktree = first(\.worktree) ?? .none
        out.contextBudget = first(\.contextBudget) ?? 0
        out.notify = first(\.notify) ?? .desktop
        out.maxDepth = first(\.maxDepth) ?? 2
        return out
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter ParamResolverTests`
Expected: PASS (5 tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/HelmCore/Workflow/ParamResolver.swift Tests/HelmCoreTests/Workflow/ParamResolverTests.swift
git commit -m "feat(workflow): add param resolver with budget clamp"
```

---

## Task 6: Run-state models

**Files:**
- Create: `Sources/HelmCore/Workflow/WorkflowRun.swift`
- Test: `Tests/HelmCoreTests/Workflow/WorkflowRunTests.swift`

- [ ] **Step 1: Write the failing test**

Create `Tests/HelmCoreTests/Workflow/WorkflowRunTests.swift`:

```swift
import XCTest
@testable import HelmCore

final class WorkflowRunTests: XCTestCase {
    func testRunRoundTripsThroughCodable() throws {
        var run = WorkflowRun(id: UUID(), workflowName: "new-feature",
                              workflowVersion: 1, runDir: "/tmp/run",
                              inputs: ["feature": "voice control"])
        run.nodeRuns = [NodeRun(nodeID: "spec"), NodeRun(nodeID: "plan")]
        run.nodeRuns[0].status = .succeeded
        run.nodeRuns[0].artifacts = ["spec": "/tmp/spec.md"]

        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(run)
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(WorkflowRun.self, from: data)

        XCTAssertEqual(decoded.workflowName, "new-feature")
        XCTAssertEqual(decoded.nodeRuns.count, 2)
        XCTAssertEqual(decoded.nodeRuns[0].status, .succeeded)
        XCTAssertEqual(decoded.nodeRuns[0].artifacts["spec"], "/tmp/spec.md")
    }

    func testNodeRunLookupByID() {
        var run = WorkflowRun(id: UUID(), workflowName: "w", workflowVersion: 1,
                              runDir: "/tmp", inputs: [:])
        run.nodeRuns = [NodeRun(nodeID: "a"), NodeRun(nodeID: "b")]
        XCTAssertEqual(run.nodeRun(id: "b")?.nodeID, "b")
        XCTAssertNil(run.nodeRun(id: "z"))
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter WorkflowRunTests`
Expected: FAIL — `cannot find 'WorkflowRun' in scope`.

- [ ] **Step 3: Write the models**

Create `Sources/HelmCore/Workflow/WorkflowRun.swift`:

```swift
import Foundation

public enum RunStatus: String, Codable, Sendable {
    case running, paused, succeeded, failed, cancelled
}

public enum NodeRunStatus: String, Codable, Sendable {
    case pending, blocked, running, awaitingGate, succeeded, failed, skipped
}

/// The execution of a single node within a run.
public struct NodeRun: Codable, Sendable, Equatable {
    public var nodeID: String
    public var status: NodeRunStatus
    public var resolvedParams: ParamSet
    public var sessionIDs: [String]
    public var artifacts: [String: String]   // output name -> absolute path
    public var attempts: Int
    public var startedAt: Date?
    public var endedAt: Date?
    public var error: String?

    public init(nodeID: String, status: NodeRunStatus = .pending,
                resolvedParams: ParamSet = ParamSet(), sessionIDs: [String] = [],
                artifacts: [String: String] = [:], attempts: Int = 0,
                startedAt: Date? = nil, endedAt: Date? = nil, error: String? = nil) {
        self.nodeID = nodeID; self.status = status; self.resolvedParams = resolvedParams
        self.sessionIDs = sessionIDs; self.artifacts = artifacts; self.attempts = attempts
        self.startedAt = startedAt; self.endedAt = endedAt; self.error = error
    }
}

/// A live execution of a workflow.
public struct WorkflowRun: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var workflowName: String
    public var workflowVersion: Int
    /// Absolute path of `.helm/runs/<id>/`.
    public var runDir: String
    public var inputs: [String: String]
    public var status: RunStatus
    public var nodeRuns: [NodeRun]
    public var startedAt: Date

    public init(id: UUID, workflowName: String, workflowVersion: Int, runDir: String,
                inputs: [String: String], status: RunStatus = .running,
                nodeRuns: [NodeRun] = [], startedAt: Date = Date()) {
        self.id = id; self.workflowName = workflowName; self.workflowVersion = workflowVersion
        self.runDir = runDir; self.inputs = inputs; self.status = status
        self.nodeRuns = nodeRuns; self.startedAt = startedAt
    }

    public func nodeRun(id: String) -> NodeRun? { nodeRuns.first { $0.nodeID == id } }

    public mutating func update(_ nodeID: String, _ mutate: (inout NodeRun) -> Void) {
        guard let idx = nodeRuns.firstIndex(where: { $0.nodeID == nodeID }) else { return }
        mutate(&nodeRuns[idx])
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter WorkflowRunTests`
Expected: PASS (2 tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/HelmCore/Workflow/WorkflowRun.swift Tests/HelmCoreTests/Workflow/WorkflowRunTests.swift
git commit -m "feat(workflow): add run-state models"
```

---

## Task 7: Scheduler

**Files:**
- Create: `Sources/HelmCore/Workflow/WorkflowScheduler.swift`
- Test: `Tests/HelmCoreTests/Workflow/WorkflowSchedulerTests.swift`

- [ ] **Step 1: Write the failing test**

Create `Tests/HelmCoreTests/Workflow/WorkflowSchedulerTests.swift`:

```swift
import XCTest
@testable import HelmCore

final class WorkflowSchedulerTests: XCTestCase {
    private func node(_ id: String, needs: [String] = []) -> NodeDef {
        NodeDef(id: id, needs: needs, recipe: Recipe(promptTemplate: "x"))
    }

    func testRunnableReturnsRootsFirst() throws {
        let nodes = [node("a"), node("b", needs: ["a"])]
        let runnable = try WorkflowScheduler.runnable(nodes: nodes, completed: [])
        XCTAssertEqual(runnable.map(\.id), ["a"])
    }

    func testRunnableUnblocksAfterCompletion() throws {
        let nodes = [node("a"), node("b", needs: ["a"]), node("c", needs: ["a"])]
        let runnable = try WorkflowScheduler.runnable(nodes: nodes, completed: ["a"])
        XCTAssertEqual(Set(runnable.map(\.id)), ["b", "c"])
    }

    func testCompletedNodesAreNotRunnableAgain() throws {
        let nodes = [node("a"), node("b", needs: ["a"])]
        let runnable = try WorkflowScheduler.runnable(nodes: nodes, completed: ["a", "b"])
        XCTAssertTrue(runnable.isEmpty)
    }

    func testCycleDetectionThrows() {
        let nodes = [node("a", needs: ["b"]), node("b", needs: ["a"])]
        XCTAssertThrowsError(try WorkflowScheduler.runnable(nodes: nodes, completed: []))
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter WorkflowSchedulerTests`
Expected: FAIL — `cannot find 'WorkflowScheduler' in scope`.

- [ ] **Step 3: Write the scheduler**

Create `Sources/HelmCore/Workflow/WorkflowScheduler.swift`:

```swift
import Foundation

/// Pure DAG logic over a node list.
public enum WorkflowScheduler {
    /// Nodes whose dependencies are all complete and which are not themselves complete.
    /// Throws ``WorkflowError.validation`` if the graph contains a cycle.
    public static func runnable(nodes: [NodeDef], completed: Set<String>) throws -> [NodeDef] {
        try assertAcyclic(nodes)
        return nodes.filter { node in
            !completed.contains(node.id) && node.needs.allSatisfy { completed.contains($0) }
        }
    }

    private static func assertAcyclic(_ nodes: [NodeDef]) throws {
        let deps = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0.needs) })
        var state: [String: Int] = [:]   // 0 = visiting, 1 = done

        func visit(_ id: String) throws {
            if state[id] == 1 { return }
            if state[id] == 0 { throw WorkflowError.validation("cycle detected at node: \(id)") }
            state[id] = 0
            for dep in deps[id] ?? [] { try visit(dep) }
            state[id] = 1
        }
        for node in nodes { try visit(node.id) }
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter WorkflowSchedulerTests`
Expected: PASS (4 tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/HelmCore/Workflow/WorkflowScheduler.swift Tests/HelmCoreTests/Workflow/WorkflowSchedulerTests.swift
git commit -m "feat(workflow): add DAG scheduler with cycle detection"
```

---

## Task 8: Artifact store

**Files:**
- Create: `Sources/HelmCore/Workflow/ArtifactStore.swift`
- Test: `Tests/HelmCoreTests/Workflow/ArtifactStoreTests.swift`

- [ ] **Step 1: Write the failing test**

Create `Tests/HelmCoreTests/Workflow/ArtifactStoreTests.swift`:

```swift
import XCTest
@testable import HelmCore

final class ArtifactStoreTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("helm-art-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("docs/specs"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func touch(_ relative: String, modified: Date) throws -> URL {
        let url = root.appendingPathComponent(relative)
        try Data().write(to: url)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        return url
    }

    func testResolvesNewestFileMatchingGlobWithinWindow() throws {
        let windowStart = Date()
        _ = try touch("docs/specs/old.md", modified: windowStart.addingTimeInterval(-100))
        let newer = try touch("docs/specs/2026-07-01-x-design.md",
                              modified: windowStart.addingTimeInterval(10))
        let store = ArtifactStore(projectRoot: root)
        let resolved = try store.resolveOutputs(
            ["spec": "docs/specs/*-design.md"], since: windowStart)
        XCTAssertEqual(resolved["spec"], newer.path)
    }

    func testMissingOutputThrows() {
        let store = ArtifactStore(projectRoot: root)
        XCTAssertThrowsError(
            try store.resolveOutputs(["spec": "docs/specs/*-design.md"], since: Date()))
    }

    func testFileOlderThanWindowIsIgnored() throws {
        let windowStart = Date()
        _ = try touch("docs/specs/2026-06-01-old-design.md",
                      modified: windowStart.addingTimeInterval(-50))
        let store = ArtifactStore(projectRoot: root)
        XCTAssertThrowsError(
            try store.resolveOutputs(["spec": "docs/specs/*-design.md"], since: windowStart))
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter ArtifactStoreTests`
Expected: FAIL — `cannot find 'ArtifactStore' in scope`.

- [ ] **Step 3: Write the store**

Create `Sources/HelmCore/Workflow/ArtifactStore.swift`:

```swift
import Foundation

/// Resolves a node's declared output globs to concrete files, and binds inputs.
public struct ArtifactStore {
    private let projectRoot: URL
    public init(projectRoot: URL) { self.projectRoot = projectRoot }

    /// For each `name -> glob`, find the newest matching file modified at or after
    /// `since`. Throws ``WorkflowError.validation`` if any output has no match.
    public func resolveOutputs(_ outputs: [String: String], since: Date) throws -> [String: String] {
        var result: [String: String] = [:]
        for (name, glob) in outputs {
            let matches = filesMatching(glob: glob)
                .compactMap { url -> (URL, Date)? in
                    guard let date = modificationDate(url), date >= since.addingTimeInterval(-0.001)
                    else { return nil }
                    return (url, date)
                }
                .sorted { $0.1 > $1.1 }
            guard let newest = matches.first?.0 else {
                throw WorkflowError.validation("no file matched output '\(name)' glob: \(glob)")
            }
            result[name] = newest.path
        }
        return result
    }

    private func filesMatching(glob: String) -> [URL] {
        // Only the last path component may contain a `*` wildcard (sufficient for
        // the spec's `dir/dir/*-suffix.md` patterns).
        let full = (glob as NSString).isAbsolutePath
            ? URL(fileURLWithPath: glob)
            : projectRoot.appendingPathComponent(glob)
        let dir = full.deletingLastPathComponent()
        let pattern = full.lastPathComponent
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        else { return [] }
        return items.filter { matches(name: $0.lastPathComponent, pattern: pattern) }
    }

    private func matches(name: String, pattern: String) -> Bool {
        guard pattern.contains("*") else { return name == pattern }
        let parts = pattern.components(separatedBy: "*")
        var idx = name.startIndex
        for (i, part) in parts.enumerated() where !part.isEmpty {
            guard let range = name.range(of: part, range: idx..<name.endIndex) else { return false }
            if i == 0 && range.lowerBound != name.startIndex { return false }
            idx = range.upperBound
        }
        if let last = parts.last, !last.isEmpty { return name.hasSuffix(last) }
        return true
    }

    private func modificationDate(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter ArtifactStoreTests`
Expected: PASS (3 tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/HelmCore/Workflow/ArtifactStore.swift Tests/HelmCoreTests/Workflow/ArtifactStoreTests.swift
git commit -m "feat(workflow): add glob-by-recency artifact store"
```

---

## Task 9: Run persistence

**Files:**
- Create: `Sources/HelmCore/Workflow/RunStore.swift`
- Test: `Tests/HelmCoreTests/Workflow/RunStoreTests.swift`

- [ ] **Step 1: Write the failing test**

Create `Tests/HelmCoreTests/Workflow/RunStoreTests.swift`:

```swift
import XCTest
@testable import HelmCore

final class RunStoreTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("helm-runs-\(UUID().uuidString)")
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func testSaveThenLoadReconstructsRun() throws {
        var run = WorkflowRun(id: UUID(), workflowName: "new-feature", workflowVersion: 1,
                              runDir: dir.path, inputs: ["feature": "x"])
        run.nodeRuns = [NodeRun(nodeID: "spec", status: .succeeded)]

        let store = RunStore(runDir: dir)
        try store.save(run)
        let loaded = try store.load()

        XCTAssertEqual(loaded.id, run.id)
        XCTAssertEqual(loaded.nodeRuns.first?.status, .succeeded)
    }

    func testLoadMissingThrows() {
        let store = RunStore(runDir: dir)
        XCTAssertThrowsError(try store.load())
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter RunStoreTests`
Expected: FAIL — `cannot find 'RunStore' in scope`.

- [ ] **Step 3: Write the store**

Create `Sources/HelmCore/Workflow/RunStore.swift`:

```swift
import Foundation

/// Persists a ``WorkflowRun`` to `<runDir>/run.json`. Mirrors `WorkspaceStore`'s
/// JSON + ISO-8601 + atomic-write conventions.
public struct RunStore {
    private let fileURL: URL
    public init(runDir: URL) { self.fileURL = runDir.appendingPathComponent("run.json") }

    public func save(_ run: WorkflowRun) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(run)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
    }

    public func load() throws -> WorkflowRun {
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(WorkflowRun.self, from: data)
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter RunStoreTests`
Expected: PASS (2 tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/HelmCore/Workflow/RunStore.swift Tests/HelmCoreTests/Workflow/RunStoreTests.swift
git commit -m "feat(workflow): add run.json persistence"
```

---

## Task 10: Launcher seam (effects, events, protocol, fake)

**Files:**
- Create: `Sources/HelmCore/Workflow/SessionLauncher.swift`
- Test: `Tests/HelmCoreTests/Workflow/FakeSessionLauncher.swift` (test helper, no test cases yet)

- [ ] **Step 1: Write the types**

Create `Sources/HelmCore/Workflow/SessionLauncher.swift`:

```swift
import Foundation

/// A concrete request to start one node's Claude session. The app layer maps this
/// to `SessionManager.makeNewSessionLaunch` + `TerminalController.getOrCreate`.
public struct NodeLaunch: Sendable, Equatable {
    public var nodeID: String
    public var sessionID: String          // pre-assigned UUID string
    public var prompt: String
    public var params: ParamSet           // fully resolved
    public var workingDirectory: String

    public init(nodeID: String, sessionID: String, prompt: String,
                params: ParamSet, workingDirectory: String) {
        self.nodeID = nodeID; self.sessionID = sessionID; self.prompt = prompt
        self.params = params; self.workingDirectory = workingDirectory
    }
}

/// Side effects the engine asks the host to perform.
public enum EngineEffect: Sendable, Equatable {
    case launch(NodeLaunch)
    case awaitGate(nodeID: String)
    case nodeFailed(nodeID: String, reason: String)
    case finished(success: Bool)
}

/// Events the host feeds back into the engine.
public enum EngineEvent: Sendable, Equatable {
    case sessionStopped(sessionID: String)
    case gateApproved(nodeID: String)
    case gateRejected(nodeID: String)
}

/// The seam the app implements to actually run a launch. Defined here so the
/// engine stays pure; the app's concrete launcher lives in Phase 1B.
public protocol SessionLauncher: AnyObject {
    func launch(_ launch: NodeLaunch)
}
```

- [ ] **Step 2: Write the fake (test helper)**

Create `Tests/HelmCoreTests/Workflow/FakeSessionLauncher.swift`:

```swift
import Foundation
@testable import HelmCore

/// Records launches and, on demand, writes a fake artifact for a node so the
/// engine's output validation can pass.
final class FakeSessionLauncher {
    private(set) var launches: [NodeLaunch] = []
    let projectRoot: URL
    /// nodeID -> [relativePath] to create when that node launches.
    var artifactsToWrite: [String: [String]] = [:]

    init(projectRoot: URL) { self.projectRoot = projectRoot }

    func record(_ launch: NodeLaunch) {
        launches.append(launch)
        for rel in artifactsToWrite[launch.nodeID] ?? [] {
            let url = projectRoot.appendingPathComponent(rel)
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data("done".utf8).write(to: url)
        }
    }

    func sessionID(forNode nodeID: String) -> String? {
        launches.first { $0.nodeID == nodeID }?.sessionID
    }
}
```

- [ ] **Step 3: Build to verify it compiles**

Run: `swift build`
Expected: build succeeds (no test cases reference these yet).

- [ ] **Step 4: Commit**

```bash
git add Sources/HelmCore/Workflow/SessionLauncher.swift Tests/HelmCoreTests/Workflow/FakeSessionLauncher.swift
git commit -m "feat(workflow): add launcher seam types and test fake"
```

---

## Task 11: The run loop (WorkflowEngine)

**Files:**
- Create: `Sources/HelmCore/Workflow/WorkflowEngine.swift`
- Test: `Tests/HelmCoreTests/Workflow/WorkflowEngineTests.swift`

This is the capstone: a pure, effect-based loop wiring scheduler + resolver + artifact validation + gates. The test drives a full `new-feature`-shaped run with the fake launcher.

- [ ] **Step 1: Write the failing test**

Create `Tests/HelmCoreTests/Workflow/WorkflowEngineTests.swift`:

```swift
import XCTest
@testable import HelmCore

final class WorkflowEngineTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("helm-eng-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func doc(specGate: GateKind) -> WorkflowDocument {
        WorkflowDocument(
            name: "new-feature",
            defaults: ParamSet(model: "sonnet"),
            params: [RunInput(name: "feature", prompt: "?", required: true)],
            nodes: [
                NodeDef(id: "spec", recipe: Recipe(skill: "brainstorming",
                        promptTemplate: "Spec for: {{feature}}"),
                        outputs: ["spec": "spec.md"], gate: specGate),
                NodeDef(id: "plan", needs: ["spec"],
                        recipe: Recipe(promptTemplate: "Plan from {{spec}}"),
                        inputs: ["spec": ArtifactBinding(from: "spec.spec")],
                        outputs: ["plan": "plan.md"]),
            ])
    }

    /// Drive every launch effect to completion automatically (auto-gates only).
    private func drain(_ engine: WorkflowEngine, _ launcher: FakeSessionLauncher,
                       initial: [EngineEffect]) -> [EngineEffect] {
        var queue = initial
        var terminal: [EngineEffect] = []
        while let effect = queue.first {
            queue.removeFirst()
            switch effect {
            case .launch(let l):
                launcher.record(l)
                queue.append(contentsOf: engine.handle(.sessionStopped(sessionID: l.sessionID)))
            case .finished, .nodeFailed, .awaitGate:
                terminal.append(effect)
            }
        }
        return terminal
    }

    func testFullRunSucceedsAndSubstitutesArtifactPath() {
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = ["spec": ["spec.md"], "plan": ["plan.md"]]
        let engine = WorkflowEngine(
            document: doc(specGate: .auto), runID: UUID(), projectRoot: root,
            inputs: ["feature": "voice control"])

        let terminal = drain(engine, launcher, initial: engine.start())

        XCTAssertEqual(terminal, [.finished(success: true)])
        XCTAssertEqual(engine.run.status, .succeeded)
        // plan's prompt got the resolved spec path substituted for {{spec}}.
        let planLaunch = launcher.launches.first { $0.nodeID == "plan" }!
        XCTAssertTrue(planLaunch.prompt.contains(root.appendingPathComponent("spec.md").path))
        // spec's prompt got the run input substituted for {{feature}}.
        let specLaunch = launcher.launches.first { $0.nodeID == "spec" }!
        XCTAssertTrue(specLaunch.prompt.contains("voice control"))
    }

    func testManualGatePausesUntilApproved() {
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = ["spec": ["spec.md"], "plan": ["plan.md"]]
        let engine = WorkflowEngine(
            document: doc(specGate: .manual), runID: UUID(), projectRoot: root,
            inputs: ["feature": "x"])

        // Start spec, stop its session -> should await the gate, not launch plan.
        var effects = engine.start()
        let specLaunch = effects.compactMap { if case .launch(let l) = $0 { l } else { nil } }.first!
        launcher.record(specLaunch)
        effects = engine.handle(.sessionStopped(sessionID: specLaunch.sessionID))
        XCTAssertEqual(effects, [.awaitGate(nodeID: "spec")])
        XCTAssertEqual(engine.run.status, .paused)
        XCTAssertFalse(launcher.launches.contains { $0.nodeID == "plan" })

        // Approve -> plan launches; drain to completion.
        let terminal = drain(engine, launcher, initial: engine.handle(.gateApproved(nodeID: "spec")))
        XCTAssertEqual(terminal, [.finished(success: true)])
        XCTAssertTrue(launcher.launches.contains { $0.nodeID == "plan" })
    }

    func testMissingOutputFailsRunUnderHaltPolicy() {
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = [:]   // spec writes nothing -> output contract fails
        let engine = WorkflowEngine(
            document: doc(specGate: .auto), runID: UUID(), projectRoot: root,
            inputs: ["feature": "x"])

        let terminal = drain(engine, launcher, initial: engine.start())
        XCTAssertEqual(terminal.first, .nodeFailed(nodeID: "spec", reason:
            terminal.first.flatMap { if case .nodeFailed(_, let r) = $0 { r } else { nil } } ?? ""))
        XCTAssertEqual(engine.run.status, .failed)
        XCTAssertFalse(launcher.launches.contains { $0.nodeID == "plan" })
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter WorkflowEngineTests`
Expected: FAIL — `cannot find 'WorkflowEngine' in scope`.

- [ ] **Step 3: Write the engine**

Create `Sources/HelmCore/Workflow/WorkflowEngine.swift`:

```swift
import Foundation

/// Pure orchestration loop. Emits ``EngineEffect``s and consumes ``EngineEvent``s.
/// Holds no I/O — the host performs effects and feeds results back.
public final class WorkflowEngine {
    public private(set) var run: WorkflowRun
    private let document: WorkflowDocument
    private let projectRoot: URL
    private let resolver = ParamResolver()
    private let artifacts: ArtifactStore
    private var sessionToNode: [String: String] = [:]
    private var nextSessionID: () -> String

    public init(document: WorkflowDocument, runID: UUID, projectRoot: URL,
                inputs: [String: String],
                sessionIDFactory: @escaping () -> String = { UUID().uuidString }) {
        self.document = document
        self.projectRoot = projectRoot
        self.artifacts = ArtifactStore(projectRoot: projectRoot)
        self.nextSessionID = sessionIDFactory
        var run = WorkflowRun(
            id: runID, workflowName: document.name, workflowVersion: document.version,
            runDir: projectRoot.appendingPathComponent(".helm/runs/\(runID.uuidString)").path,
            inputs: inputs)
        run.nodeRuns = document.nodes.map { NodeRun(nodeID: $0.id) }
        self.run = run
    }

    // MARK: - Public loop

    public func start() -> [EngineEffect] { advance() }

    public func handle(_ event: EngineEvent) -> [EngineEffect] {
        switch event {
        case .sessionStopped(let sessionID):
            guard let nodeID = sessionToNode[sessionID] else { return [] }
            return complete(nodeID: nodeID)
        case .gateApproved(let nodeID):
            run.update(nodeID) { $0.status = .succeeded; $0.endedAt = Date() }
            run.status = .running
            return advance()
        case .gateRejected(let nodeID):
            run.update(nodeID) { $0.status = .failed; $0.error = "gate rejected"; $0.endedAt = Date() }
            run.status = .failed
            return [.nodeFailed(nodeID: nodeID, reason: "gate rejected")]
        }
    }

    // MARK: - Completion

    private func complete(nodeID: String) -> [EngineEffect] {
        guard let def = node(nodeID) else { return [] }
        let started = run.nodeRun(id: nodeID)?.startedAt ?? run.startedAt
        do {
            let resolved = try artifacts.resolveOutputs(def.outputs, since: started)
            run.update(nodeID) { $0.artifacts = resolved }
        } catch {
            return fail(nodeID: nodeID, reason: "\(error)")
        }
        if def.gate == .manual {
            run.update(nodeID) { $0.status = .awaitingGate }
            run.status = .paused
            return [.awaitGate(nodeID: nodeID)]
        }
        run.update(nodeID) { $0.status = .succeeded; $0.endedAt = Date() }
        return advance()
    }

    private func fail(nodeID: String, reason: String) -> [EngineEffect] {
        run.update(nodeID) { $0.status = .failed; $0.error = reason; $0.endedAt = Date() }
        run.status = .failed   // Phase 1A supports onFailure: halt; skip/retry land with the orchestrator.
        return [.nodeFailed(nodeID: nodeID, reason: reason)]
    }

    // MARK: - Advancing

    private func advance() -> [EngineEffect] {
        let completed = Set(run.nodeRuns.filter { $0.status == .succeeded }.map(\.nodeID))
        let runnable: [NodeDef]
        do { runnable = try WorkflowScheduler.runnable(nodes: document.nodes, completed: completed) }
        catch { run.status = .failed; return [.finished(success: false)] }

        let pending = runnable.filter { run.nodeRun(id: $0.id)?.status == .pending }
        if pending.isEmpty {
            if completed.count == document.nodes.count {
                run.status = .succeeded
                return [.finished(success: true)]
            }
            return []   // either paused at a gate, or running nodes still in flight
        }

        var effects: [EngineEffect] = []
        for def in pending { effects.append(launchEffect(for: def)) }
        return effects
    }

    private func launchEffect(for def: NodeDef) -> EngineEffect {
        let sessionID = nextSessionID()
        sessionToNode[sessionID] = def.id
        let resolved = resolver.resolve(layers: [def.params, document.defaults])
        let prompt = buildPrompt(for: def)
        run.update(def.id) {
            $0.status = .running; $0.startedAt = Date()
            $0.sessionIDs.append(sessionID); $0.resolvedParams = resolved; $0.attempts += 1
        }
        return .launch(NodeLaunch(nodeID: def.id, sessionID: sessionID, prompt: prompt,
                                  params: resolved, workingDirectory: projectRoot.path))
    }

    private func buildPrompt(for def: NodeDef) -> String {
        var vars = run.inputs
        for (inputName, binding) in def.inputs {
            // binding.from is "<nodeId>.<outputName>"
            let parts = binding.from.split(separator: ".", maxSplits: 1).map(String.init)
            if parts.count == 2, let path = run.nodeRun(id: parts[0])?.artifacts[parts[1]] {
                vars[inputName] = path
            }
        }
        var prompt = def.recipe.promptTemplate ?? ""
        for (key, value) in vars { prompt = prompt.replacingOccurrences(of: "{{\(key)}}", with: value) }
        if let skill = def.recipe.skill { prompt = "Use the \(skill) skill.\n\n" + prompt }
        return prompt
    }

    private func node(_ id: String) -> NodeDef? { document.nodes.first { $0.id == id } }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter WorkflowEngineTests`
Expected: PASS (3 tests).

- [ ] **Step 5: Run the full suite**

Run: `swift test`
Expected: all HelmCore tests pass, including the existing ones.

- [ ] **Step 6: Commit**

```bash
git add Sources/HelmCore/Workflow/WorkflowEngine.swift Tests/HelmCoreTests/Workflow/WorkflowEngineTests.swift
git commit -m "feat(workflow): add pure run-loop engine"
```

---

## Self-Review

**Spec coverage (Phase 1A scope):**
- YAML definition + parsing → Tasks 2, 3 ✓
- Three-tier scope + precedence → Task 4 ✓
- Param resolution chain + budget clamp → Task 5 ✓ (orchestrator-assigned layer and full clamp-in-chain land with the Phase 2 orchestrator, per spec)
- Run-state-separate-from-artifacts + resumable `run.json` → Tasks 6, 9 ✓
- Scheduler / DAG / cycle detection → Task 7 ✓
- Glob-by-recency output validation → Task 8 ✓
- Stop-driven completion + gate-pauses-run + file hand-off via prompt substitution → Task 11 ✓
- Launcher seam for deterministic testing → Tasks 10, 11 ✓
- Out of 1A scope (deliberate): `WorkflowManager` app wiring, real `claude` launch, Stop-hook routing, golden stub-binary e2e, UI, the `.orchestrator`/`.workflow` node types, `onFailure: skip|retry` execution — all Phase 1B / Phase 2.

**Placeholder scan:** none — every step has complete code and an exact command with expected output.

**Type consistency:** `ParamSet`, `Budget`, `Recipe`, `NodeDef`, `WorkflowDocument` (Task 2) are used unchanged in Tasks 3/5/11. `WorkflowError.validation` (Task 3) is reused by Tasks 7 and 8. `WorkflowRun`/`NodeRun` + `.update`/`.nodeRun(id:)` (Task 6) are used by Task 11. `EngineEffect`/`EngineEvent`/`NodeLaunch` (Task 10) match the engine's signatures (Task 11). `ArtifactStore.resolveOutputs(_:since:)` (Task 8) matches its caller in Task 11. `ParamResolver.resolve(layers:)` (Task 5) matches its caller in Task 11.

---

## Execution Handoff

After Plan 1A is green, **Plan 1B — App Integration & UI** follows: a concrete `SessionLauncher` driving `TerminalController`, Stop-hook routing from `HookBridge`/`RemoteServer` into `engine.handle(.sessionStopped:)`, the `WorkflowManager` (`@MainActor`) owning the engine + `RunStore`, the golden stub-binary end-to-end test, and the run-view / mission-control SwiftUI.
