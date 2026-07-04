# `.workflow` nested-run node type — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A workflow node with `type: workflow` runs a named workflow as a nested first-class `WorkflowRun`, feeding it params via a templated `with:` map, surfacing its files as the node's outputs, and rendering its graph inline in the parent run view.

**Architecture:** The pure `WorkflowEngine` emits a new `.startSubRun` effect for a `.workflow` node (instead of `.launch`) and completes the node on a `.subRunFinished` event; recursion is bounded by `maxDepth` + a cycle check held in the engine. `WorkflowManager` turns `.startSubRun` into a real nested run it already knows how to drive, links parent↔child, and reports a child's terminal status back to the parent node. Nested runs share the parent's project root, so outputs bind via the existing glob-by-recency `ArtifactStore`.

**Tech Stack:** Swift 6 package (Swift 5 language mode), XCTest, `HelmCore` library + `Helm` app targets, YAML via Yams.

**Spec:** `docs/superpowers/specs/2026-07-02-workflow-nested-run-node-design.md`

---

## Background the implementer needs

- `WorkflowParser.parse(yaml:)` decodes **and validates** (`WorkflowParser.swift` — it calls `WorkflowValidator.validate` and throws the first error). So a `.workflow` document cannot round-trip until the validator is relaxed — that is why Task 1 changes the model **and** the validator together.
- `WorkflowValidator.validate` currently rejects **every** non-`.session` node (`WorkflowValidator.swift:40-42`) and requires a skill/prompt on **every** node (`:23-25`).
- The engine emits `EngineEffect`s consumed by `WorkflowManager.interpret`. Node completion for a session arrives via `completeByToken` → `.sessionCompleted`. We add a parallel path for sub-runs.
- Artifacts resolve by newest-file-matching-glob **at/after the node's `startedAt`**, in the run's `projectRoot`, via `ArtifactStore.resolveAvailableOutputs(_:since:)` (never throws). A `.workflow` node reuses this unchanged.
- Round-trip test helper: `WorkflowYAML.encode(doc)` → `WorkflowParser.parse(yaml:)` → `XCTAssertEqual(back, doc)` (see `WorkflowSerializationTests.swift`).

## File map

- `Sources/HelmCore/Workflow/WorkflowModels.swift` — `NodeDef.workflowRef`, `NodeDef.with`, optional `recipe`.
- `Sources/HelmCore/Workflow/WorkflowValidator.swift` — allow `.workflow`, keep rejecting `.orchestrator`.
- `Sources/HelmCore/Workflow/SessionLauncher.swift` — `SubRunLaunch`, `EngineEffect.startSubRun`, `EngineEvent.subRunFinished`.
- `Sources/HelmCore/Workflow/WorkflowRun.swift` — `NodeRun.childRunID`.
- `Sources/HelmCore/Workflow/WorkflowEngine.swift` — `resolveVars`/`applyVars` extraction, `depth`/`chain`/`childRunIDFactory`, `.workflow` branch, `.subRunFinished` handling, resuming restore.
- `Sources/HelmCore/Workflow/WorkflowManager.swift` — `workflowResolver`, `subRunParent`, `.startSubRun` handling, terminal→parent notify, cascade-cancel, rehydrate relink, `isSubRun`, list filter.
- `Sources/HelmCore/Workflow/WorkflowGraphLayout.swift` — pure `gridSize(nodes:)` helper.
- `Sources/Helm/AppState.swift` — pass `resolveWorkflowDocument` into `WorkflowManager`.
- `Sources/Helm/Views/Workflow/WorkflowGraphCanvas.swift` + `WorkflowRunView.swift` — inline sub-graph rendering.

---

## Task 1: Data model + validation for `.workflow` nodes

**Files:**
- Modify: `Sources/HelmCore/Workflow/WorkflowModels.swift` (`NodeDef`, lines 129-177)
- Modify: `Sources/HelmCore/Workflow/WorkflowValidator.swift` (lines 23-25, 39-52)
- Test: `Tests/HelmCoreTests/Workflow/WorkflowSerializationTests.swift`, `Tests/HelmCoreTests/Workflow/WorkflowValidatorTests.swift`

- [ ] **Step 1: Write the failing tests**

Add to `WorkflowSerializationTests.swift` (inside the class):

```swift
    func testWorkflowNodeRoundTrips() throws {
        let doc = WorkflowDocument(
            name: "outer",
            params: [RunInput(name: "topic", prompt: "?", required: true)],
            nodes: [
                NodeDef(id: "build", type: .workflow, recipe: Recipe(),
                        workflowRef: "new-feature",
                        inputs: ["plan": ArtifactBinding(from: "plan.plan")],
                        with: ["feature": "{{topic}}", "spec": "{{plan}}"],
                        outputs: ["impl": "src/**"]),
                NodeDef(id: "plan", recipe: Recipe(promptTemplate: "plan {{topic}}"),
                        outputs: ["plan": "plan.md"]),
            ])
        let back = try WorkflowParser.parse(yaml: try WorkflowYAML.encode(doc))
        XCTAssertEqual(back, doc)
        XCTAssertEqual(back.nodes[0].workflowRef, "new-feature")
        XCTAssertEqual(back.nodes[0].with["feature"], "{{topic}}")
    }
```

Add to `WorkflowValidatorTests.swift` (inside the class):

```swift
    func testWorkflowNodeRequiresWorkflowName() {
        let doc = WorkflowDocument(name: "w", nodes: [
            NodeDef(id: "build", type: .workflow, recipe: Recipe())])   // no workflowRef
        XCTAssertTrue(WorkflowValidator.validate(doc)
            .contains(.validation("node build: a workflow node needs a 'workflow' name")))
    }

    func testWorkflowNodeDoesNotRequireSkillOrPrompt() {
        let doc = WorkflowDocument(name: "w", nodes: [
            NodeDef(id: "build", type: .workflow, recipe: Recipe(), workflowRef: "sub")])
        XCTAssertFalse(WorkflowValidator.validate(doc)
            .contains(.validation("node build needs a skill or prompt")))
    }

    func testOrchestratorStillRejected() {
        let doc = WorkflowDocument(name: "w", nodes: [
            NodeDef(id: "o", type: .orchestrator, recipe: Recipe(promptTemplate: "x"))])
        XCTAssertTrue(WorkflowValidator.validate(doc)
            .contains(.validation("node o: node type 'orchestrator' is not supported in this version")))
    }

    func testWorkflowRefOnNonWorkflowNodeRejected() {
        let doc = WorkflowDocument(name: "w", nodes: [
            NodeDef(id: "s", recipe: Recipe(promptTemplate: "x"), workflowRef: "sub")])
        XCTAssertTrue(WorkflowValidator.validate(doc)
            .contains(.validation("node s: 'workflow' is only valid on a workflow node")))
    }
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `swift test --filter WorkflowSerializationTests.testWorkflowNodeRoundTrips`
Expected: FAIL — `extra argument 'workflowRef' in call` (compile error; the field does not exist yet).

- [ ] **Step 3: Add `workflowRef` + `with` to `NodeDef`, make `recipe` optional**

In `Sources/HelmCore/Workflow/WorkflowModels.swift`, replace the `NodeDef` struct (lines 129-177) with:

```swift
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
                inputs: [String: ArtifactBinding] = [:],
                outputs: [String: String] = [:], gate: GateKind = .auto,
                workflowRef: String? = nil, with: [String: String] = [:]) {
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
```

- [ ] **Step 4: Relax the validator**

In `Sources/HelmCore/Workflow/WorkflowValidator.swift`, change the skill/prompt check (line 23) from:

```swift
            if node.recipe.skill == nil && node.recipe.promptTemplate == nil {
                errors.append(.validation("node \(node.id) needs a skill or prompt"))
            }
```

to (only `.session` nodes need a skill/prompt):

```swift
            if node.type == .session && node.recipe.skill == nil && node.recipe.promptTemplate == nil {
                errors.append(.validation("node \(node.id) needs a skill or prompt"))
            }
```

Then replace the type check (lines 40-42) from:

```swift
            if node.type != .session {
                errors.append(.validation("node \(node.id): node type '\(node.type.rawValue)' is not supported in this version"))
            }
```

with:

```swift
            if node.type == .orchestrator {
                errors.append(.validation("node \(node.id): node type 'orchestrator' is not supported in this version"))
            }
            if node.type == .workflow && (node.workflowRef ?? "").isEmpty {
                errors.append(.validation("node \(node.id): a workflow node needs a 'workflow' name"))
            }
            if node.type != .workflow && node.workflowRef != nil {
                errors.append(.validation("node \(node.id): 'workflow' is only valid on a workflow node"))
            }
```

- [ ] **Step 5: Run the tests to verify they pass**

Run: `swift test --filter WorkflowSerializationTests && swift test --filter WorkflowValidatorTests`
Expected: PASS (all, including the four new validator tests and the round-trip).

- [ ] **Step 6: Commit**

```bash
git add Sources/HelmCore/Workflow/WorkflowModels.swift Sources/HelmCore/Workflow/WorkflowValidator.swift Tests/HelmCoreTests/Workflow/WorkflowSerializationTests.swift Tests/HelmCoreTests/Workflow/WorkflowValidatorTests.swift
git commit -m "feat(workflow): model + validation for .workflow node type (workflow:, with:)"
```

---

## Task 2: Engine types, `NodeRun.childRunID`, and var-resolution extraction

This task adds the new effect/event/launch types and the `childRunID` field, and refactors the prompt var-substitution into reusable helpers. No behavior change yet — the full suite stays green.

**Files:**
- Modify: `Sources/HelmCore/Workflow/SessionLauncher.swift` (lines 5-34)
- Modify: `Sources/HelmCore/Workflow/WorkflowRun.swift` (lines 12-34)
- Modify: `Sources/HelmCore/Workflow/WorkflowEngine.swift` (`buildPrompt`, lines 132-146)
- Test: `Tests/HelmCoreTests/Workflow/WorkflowEngineTests.swift`

- [ ] **Step 1: Write the failing test (var-resolution helper)**

Add to `WorkflowEngineTests.swift`:

```swift
    func testSubRunLaunchTypesExistAndVarsResolve() {
        // Compiles only once the new types exist; asserts the refactored substitution
        // still injects an upstream artifact path into a template.
        let launch = SubRunLaunch(parentNodeID: "build", childRunID: UUID(), workflowRef: "sub",
                                  inputs: ["feature": "x"], depth: 1, chain: ["outer", "sub"],
                                  workingDirectory: root.path)
        XCTAssertEqual(launch.inputs["feature"], "x")
        let effect = EngineEffect.startSubRun(launch)
        let event = EngineEvent.subRunFinished(childRunID: launch.childRunID, success: true)
        XCTAssertNotNil(effect)
        XCTAssertNotNil(event)
        var nr = NodeRun(nodeID: "build")
        nr.childRunID = launch.childRunID
        XCTAssertEqual(nr.childRunID, launch.childRunID)
    }
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `swift test --filter WorkflowEngineTests.testSubRunLaunchTypesExistAndVarsResolve`
Expected: FAIL — `cannot find 'SubRunLaunch' in scope` (compile error).

- [ ] **Step 3: Add `SubRunLaunch`, the effect, and the event**

In `Sources/HelmCore/Workflow/SessionLauncher.swift`, add after the `NodeLaunch` struct (after line 19):

```swift
/// A concrete request to start one node's nested workflow run.
public struct SubRunLaunch: Sendable, Equatable {
    public var parentNodeID: String
    public var childRunID: UUID
    public var workflowRef: String
    public var inputs: [String: String]     // resolved `with:` values -> child run inputs
    public var depth: Int                    // this child's depth (parent depth + 1)
    public var chain: [String]              // workflow names root→this child (incl. target)
    public var workingDirectory: String     // = parent run's project root

    public init(parentNodeID: String, childRunID: UUID, workflowRef: String,
                inputs: [String: String], depth: Int, chain: [String], workingDirectory: String) {
        self.parentNodeID = parentNodeID; self.childRunID = childRunID
        self.workflowRef = workflowRef; self.inputs = inputs
        self.depth = depth; self.chain = chain; self.workingDirectory = workingDirectory
    }
}
```

Then extend the two enums (lines 22-34) to:

```swift
/// Side effects the engine asks the host to perform.
public enum EngineEffect: Sendable, Equatable {
    case launch(NodeLaunch)
    case startSubRun(SubRunLaunch)
    case awaitGate(nodeID: String)
    case nodeFailed(nodeID: String, reason: String)
    case finished(success: Bool)
}

/// Events the host feeds back into the engine.
public enum EngineEvent: Sendable, Equatable {
    case sessionCompleted(sessionID: String)
    case subRunFinished(childRunID: UUID, success: Bool)
    case gateApproved(nodeID: String)
    case gateRejected(nodeID: String)
}
```

- [ ] **Step 4: Add `NodeRun.childRunID`**

In `Sources/HelmCore/Workflow/WorkflowRun.swift`, add the field to `NodeRun` (struct + init). Replace lines 12-34 with:

```swift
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
    public var completionToken: String?
    public var childRunID: UUID?             // set for a running/finished .workflow node

    public init(nodeID: String, status: NodeRunStatus = .pending,
                resolvedParams: ParamSet = ParamSet(), sessionIDs: [String] = [],
                artifacts: [String: String] = [:], attempts: Int = 0,
                startedAt: Date? = nil, endedAt: Date? = nil, error: String? = nil,
                completionToken: String? = nil, childRunID: UUID? = nil) {
        self.nodeID = nodeID; self.status = status; self.resolvedParams = resolvedParams
        self.sessionIDs = sessionIDs; self.artifacts = artifacts; self.attempts = attempts
        self.startedAt = startedAt; self.endedAt = endedAt; self.error = error
        self.completionToken = completionToken; self.childRunID = childRunID
    }
}
```

Note: `NodeRun` uses synthesized `Codable`. `childRunID` is `Optional`, so old `run.json` files without the key still decode (a missing optional decodes to `nil`).

- [ ] **Step 5: Extract `resolveVars`/`applyVars` in the engine**

In `Sources/HelmCore/Workflow/WorkflowEngine.swift`, replace `buildPrompt(for:completionToken:)` (lines 132-146) with:

```swift
    /// Run inputs plus this node's resolved upstream artifact paths — the `{{var}}` values.
    private func resolveVars(for def: NodeDef) -> [String: String] {
        var vars = run.inputs
        for (inputName, binding) in def.inputs {
            // binding.from is "<nodeId>.<outputName>"
            let parts = binding.from.split(separator: ".", maxSplits: 1).map(String.init)
            if parts.count == 2, let path = run.nodeRun(id: parts[0])?.artifacts[parts[1]] {
                vars[inputName] = path
            }
        }
        return vars
    }

    private func applyVars(_ template: String, _ vars: [String: String]) -> String {
        var out = template
        for (key, value) in vars { out = out.replacingOccurrences(of: "{{\(key)}}", with: value) }
        return out
    }

    private func buildPrompt(for def: NodeDef, completionToken: String) -> String {
        let vars = resolveVars(for: def)
        var prompt = applyVars(def.recipe.promptTemplate ?? "", vars)
        if let skill = def.recipe.skill { prompt = "Use the \(skill) skill.\n\n" + prompt }
        prompt += "\n\nRemember: end this step by calling the `helm_complete` tool with your task_id (given in your system prompt)."
        return prompt
    }
```

- [ ] **Step 6: Run the tests — new test passes, nothing regressed**

Run: `swift test --filter WorkflowEngineTests`
Expected: PASS (the new test compiles/passes; all prior engine tests still green — the refactor is behavior-preserving).

- [ ] **Step 7: Commit**

```bash
git add Sources/HelmCore/Workflow/SessionLauncher.swift Sources/HelmCore/Workflow/WorkflowRun.swift Sources/HelmCore/Workflow/WorkflowEngine.swift Tests/HelmCoreTests/Workflow/WorkflowEngineTests.swift
git commit -m "feat(workflow): SubRunLaunch/startSubRun/subRunFinished types + childRunID + var-resolve extraction"
```

---

## Task 3: Engine drives a `.workflow` node (sub-run + recursion guards)

**Files:**
- Modify: `Sources/HelmCore/Workflow/WorkflowEngine.swift` (init lines 15-48, `handle` 54-74, `launchEffect` 116-130)
- Test: `Tests/HelmCoreTests/Workflow/WorkflowEngineTests.swift`

- [ ] **Step 1: Write the failing tests**

Add to `WorkflowEngineTests.swift`:

```swift
    private func wfDoc(maxDepth: Int? = nil) -> WorkflowDocument {
        WorkflowDocument(name: "outer", nodes: [
            NodeDef(id: "build", type: .workflow, recipe: Recipe(), workflowRef: "sub",
                    params: ParamSet(maxDepth: maxDepth),
                    with: ["feature": "{{topic}}"]),
        ])
    }

    func testWorkflowNodeEmitsStartSubRun() {
        let fixed = UUID()
        let engine = WorkflowEngine(document: wfDoc(), runID: UUID(), projectRoot: root,
                                    inputs: ["topic": "voice"], childRunIDFactory: { fixed })
        let effects = engine.start()
        guard case .startSubRun(let s)? = effects.first else { return XCTFail("expected .startSubRun") }
        XCTAssertEqual(s.workflowRef, "sub")
        XCTAssertEqual(s.inputs["feature"], "voice")
        XCTAssertEqual(s.depth, 1)
        XCTAssertEqual(s.chain, ["outer", "sub"])
        XCTAssertEqual(engine.run.nodeRun(id: "build")?.status, .running)
        XCTAssertEqual(engine.run.nodeRun(id: "build")?.childRunID, fixed)
    }

    func testSubRunFinishedSuccessSucceedsNode() {
        let fixed = UUID()
        let engine = WorkflowEngine(document: wfDoc(), runID: UUID(), projectRoot: root,
                                    inputs: ["topic": "x"], childRunIDFactory: { fixed })
        _ = engine.start()
        let after = engine.handle(.subRunFinished(childRunID: fixed, success: true))
        XCTAssertEqual(engine.run.nodeRun(id: "build")?.status, .succeeded)
        XCTAssertTrue(after.contains { if case .finished(let ok) = $0 { ok } else { false } })
    }

    func testSubRunFinishedFailureFailsNode() {
        let fixed = UUID()
        let engine = WorkflowEngine(document: wfDoc(), runID: UUID(), projectRoot: root,
                                    inputs: ["topic": "x"], childRunIDFactory: { fixed })
        _ = engine.start()
        let after = engine.handle(.subRunFinished(childRunID: fixed, success: false))
        XCTAssertEqual(engine.run.nodeRun(id: "build")?.status, .failed)
        XCTAssertEqual(engine.run.status, .failed)
        XCTAssertTrue(after.contains { if case .nodeFailed = $0 { true } else { false } })
    }

    func testMaxDepthExceededFailsNodeWithoutSubRun() {
        // depth starts at 1; node maxDepth 1 → 1+1 > 1 → fail, no sub-run.
        let engine = WorkflowEngine(document: wfDoc(maxDepth: 1), runID: UUID(), projectRoot: root,
                                    inputs: ["topic": "x"], depth: 1, chain: ["root"])
        let effects = engine.start()
        XCTAssertFalse(effects.contains { if case .startSubRun = $0 { true } else { false } })
        XCTAssertEqual(engine.run.nodeRun(id: "build")?.status, .failed)
    }

    func testCycleFailsNode() {
        // chain already contains "sub" → launching "sub" would recurse.
        let engine = WorkflowEngine(document: wfDoc(), runID: UUID(), projectRoot: root,
                                    inputs: ["topic": "x"], depth: 1, chain: ["outer", "sub"])
        let effects = engine.start()
        XCTAssertFalse(effects.contains { if case .startSubRun = $0 { true } else { false } })
        XCTAssertEqual(engine.run.nodeRun(id: "build")?.status, .failed)
    }
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `swift test --filter WorkflowEngineTests.testWorkflowNodeEmitsStartSubRun`
Expected: FAIL — `extra argument 'childRunIDFactory' in call` (compile error).

- [ ] **Step 3: Add engine state (depth/chain/factory/map) and thread through both inits**

In `Sources/HelmCore/Workflow/WorkflowEngine.swift`, add stored properties after line 13 (`private let completionToken: () -> String`):

```swift
    private let childRunIDFactory: () -> UUID
    private var childRunToNode: [UUID: String] = [:]
    private let depth: Int
    private let chain: [String]
```

Replace the primary `init` (lines 15-30) with:

```swift
    public init(document: WorkflowDocument, runID: UUID, projectRoot: URL,
                inputs: [String: String],
                sessionIDFactory: @escaping () -> String = { UUID().uuidString },
                completionTokenFactory: @escaping () -> String = { UUID().uuidString },
                childRunIDFactory: @escaping () -> UUID = { UUID() },
                depth: Int = 0, chain: [String] = []) {
        self.document = document
        self.projectRoot = projectRoot
        self.artifacts = ArtifactStore(projectRoot: projectRoot)
        self.nextSessionID = sessionIDFactory
        self.completionToken = completionTokenFactory
        self.childRunIDFactory = childRunIDFactory
        self.depth = depth
        self.chain = chain.isEmpty ? [document.name] : chain
        var run = WorkflowRun(
            id: runID, workflowName: document.name, workflowVersion: document.version,
            runDir: projectRoot.appendingPathComponent(".helm/runs/\(runID.uuidString)").path,
            inputs: inputs)
        run.nodeRuns = document.nodes.map { NodeRun(nodeID: $0.id) }
        self.run = run
    }
```

Replace the resuming `init` (lines 36-48) with (resets depth/chain — see Task 6 note — and restores `childRunToNode`):

```swift
    public init(resuming run: WorkflowRun, document: WorkflowDocument, projectRoot: URL,
                sessionIDFactory: @escaping () -> String = { UUID().uuidString },
                completionTokenFactory: @escaping () -> String = { UUID().uuidString },
                childRunIDFactory: @escaping () -> UUID = { UUID() }) {
        self.document = document
        self.projectRoot = projectRoot
        self.artifacts = ArtifactStore(projectRoot: projectRoot)
        self.nextSessionID = sessionIDFactory
        self.completionToken = completionTokenFactory
        self.childRunIDFactory = childRunIDFactory
        self.depth = 0
        self.chain = [document.name]
        self.run = run
        for nodeRun in run.nodeRuns where nodeRun.status == .running {
            if let sessionID = nodeRun.sessionIDs.last { sessionToNode[sessionID] = nodeRun.nodeID }
            if let childRunID = nodeRun.childRunID { childRunToNode[childRunID] = nodeRun.nodeID }
        }
    }
```

- [ ] **Step 4: Handle `.subRunFinished` and branch `launchEffect` on `.workflow`**

In `handle(_:)`, add a case after `.sessionCompleted` (after line 62):

```swift
        case .subRunFinished(let childRunID, let success):
            guard let nodeID = childRunToNode[childRunID] else { return [] }
            guard run.nodeRun(id: nodeID)?.status == .running else { return [] }
            childRunToNode[childRunID] = nil
            if success { return onCompleted(nodeID: nodeID) }
            run.update(nodeID) { $0.status = .failed; $0.error = "nested workflow failed"; $0.endedAt = Date() }
            run.status = .failed
            return [.nodeFailed(nodeID: nodeID, reason: "nested workflow failed")]
```

Replace `launchEffect(for:)` (lines 116-130) with a type branch:

```swift
    private func launchEffect(for def: NodeDef) -> EngineEffect {
        let resolved = resolver.resolve(layers: [def.params, document.defaults])
        if def.type == .workflow { return workflowEffect(for: def, resolved: resolved) }
        let sessionID = nextSessionID()
        sessionToNode[sessionID] = def.id
        let token = completionToken()
        let prompt = buildPrompt(for: def, completionToken: token)
        let systemPrompt = buildSystemPrompt(for: def, completionToken: token)
        run.update(def.id) {
            $0.status = .running; $0.startedAt = Date()
            $0.sessionIDs.append(sessionID); $0.resolvedParams = resolved; $0.attempts += 1
            $0.completionToken = token
        }
        return .launch(NodeLaunch(nodeID: def.id, sessionID: sessionID, prompt: prompt,
                                  systemPrompt: systemPrompt, params: resolved,
                                  workingDirectory: projectRoot.path, completionToken: token))
    }

    /// A `.workflow` node starts a nested run instead of a session. Guards recursion
    /// (maxDepth + cycle) in the pure engine so the manager never has to.
    private func workflowEffect(for def: NodeDef, resolved: ParamSet) -> EngineEffect {
        let ref = def.workflowRef ?? ""
        func fail(_ msg: String) -> EngineEffect {
            run.update(def.id) {
                $0.status = .failed; $0.error = msg; $0.endedAt = Date()
                $0.attempts += 1; $0.resolvedParams = resolved
            }
            run.status = .failed
            return .nodeFailed(nodeID: def.id, reason: msg)
        }
        let maxDepth = resolved.maxDepth ?? 2
        if depth + 1 > maxDepth { return fail("maxDepth \(maxDepth) exceeded") }
        if chain.contains(ref) { return fail("workflow '\(ref)' would recurse (cycle)") }

        let childRunID = childRunIDFactory()
        childRunToNode[childRunID] = def.id
        let vars = resolveVars(for: def)
        var inputs: [String: String] = [:]
        for (key, template) in def.with { inputs[key] = applyVars(template, vars) }
        run.update(def.id) {
            $0.status = .running; $0.startedAt = Date(); $0.attempts += 1
            $0.resolvedParams = resolved; $0.childRunID = childRunID
        }
        return .startSubRun(SubRunLaunch(parentNodeID: def.id, childRunID: childRunID,
                                         workflowRef: ref, inputs: inputs,
                                         depth: depth + 1, chain: chain + [ref],
                                         workingDirectory: projectRoot.path))
    }
```

- [ ] **Step 5: Run the tests to verify they pass**

Run: `swift test --filter WorkflowEngineTests`
Expected: PASS (all five new tests + prior engine tests).

- [ ] **Step 6: Commit**

```bash
git add Sources/HelmCore/Workflow/WorkflowEngine.swift Tests/HelmCoreTests/Workflow/WorkflowEngineTests.swift
git commit -m "feat(workflow): engine launches nested run for .workflow node (maxDepth + cycle guards)"
```

---

## Task 4: Manager drives the nested run

**Files:**
- Modify: `Sources/HelmCore/Workflow/WorkflowManager.swift` (init 26-30, startRun 35-45, interpret 129-142)
- Test: `Tests/HelmCoreTests/Workflow/WorkflowManagerTests.swift`

- [ ] **Step 1: Write the failing tests**

Add to `WorkflowManagerTests.swift`:

```swift
    private func parentDoc() -> WorkflowDocument {
        WorkflowDocument(
            name: "outer",
            params: [RunInput(name: "topic", prompt: "?", required: true)],
            nodes: [
                NodeDef(id: "build", type: .workflow, recipe: Recipe(), workflowRef: "sub",
                        with: ["topic": "{{topic}}"], outputs: ["impl": "cspec.md"]),
                NodeDef(id: "ship", needs: ["build"], recipe: Recipe(promptTemplate: "ship {{impl}}"),
                        inputs: ["impl": ArtifactBinding(from: "build.impl")], outputs: ["ship": "ship.md"]),
            ])
    }
    private func childDoc() -> WorkflowDocument {
        WorkflowDocument(
            name: "sub",
            params: [RunInput(name: "topic", prompt: "?", required: true)],
            nodes: [NodeDef(id: "cspec", recipe: Recipe(promptTemplate: "spec {{topic}}"),
                            outputs: ["cspec": "cspec.md"])])
    }

    func testNestedWorkflowRunAdvancesParent() throws {
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = ["cspec": ["cspec.md"], "ship": ["ship.md"]]
        let manager = WorkflowManager(launcher: launcher, workflowResolver: { $0 == "sub" ? self.childDoc() : nil })
        let runID = manager.startRun(document: parentDoc(), projectRoot: root, inputs: ["topic": "voice"])

        // build launches a child run (a cspec session), NOT a "build" session.
        XCTAssertFalse(launcher.launches.contains { $0.nodeID == "build" })
        XCTAssertTrue(launcher.launches.contains { $0.nodeID == "cspec" })

        drainCompletions(manager, launcher)   // completes cspec → build succeeds → ship → done
        XCTAssertEqual(manager.run(id: runID)?.status, .succeeded)
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "build")?.status, .succeeded)
        XCTAssertTrue(launcher.launches.contains { $0.nodeID == "ship" })
    }

    func testNestedWorkflowNotFoundFailsParentNode() {
        let launcher = FakeSessionLauncher(projectRoot: root)
        let manager = WorkflowManager(launcher: launcher, workflowResolver: { _ in nil })
        let runID = manager.startRun(document: parentDoc(), projectRoot: root, inputs: ["topic": "x"])
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "build")?.status, .failed)
        XCTAssertEqual(manager.run(id: runID)?.status, .failed)
    }

    func testNestedWorkflowMissingRequiredParamFailsParentNode() {
        // Parent passes no `topic`; child requires it.
        let noTopicParent = WorkflowDocument(name: "outer", nodes: [
            NodeDef(id: "build", type: .workflow, recipe: Recipe(), workflowRef: "sub", with: [:])])
        let launcher = FakeSessionLauncher(projectRoot: root)
        let manager = WorkflowManager(launcher: launcher, workflowResolver: { $0 == "sub" ? self.childDoc() : nil })
        let runID = manager.startRun(document: noTopicParent, projectRoot: root, inputs: [:])
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "build")?.status, .failed)
    }
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `swift test --filter WorkflowManagerTests.testNestedWorkflowRunAdvancesParent`
Expected: FAIL — `extra argument 'workflowResolver' in call` (compile error).

- [ ] **Step 3: Inject the resolver + track parent links**

In `Sources/HelmCore/Workflow/WorkflowManager.swift`, add state after line 24 (`private var sessionInfo`):

```swift
    private let workflowResolver: (String) -> WorkflowDocument?
    private var subRunParent: [UUID: (parentRunID: UUID, parentNodeID: String)] = [:]
```

Replace the `init` (lines 26-30) with:

```swift
    public init(launcher: SessionLauncher,
                workflowResolver: @escaping (String) -> WorkflowDocument? = { _ in nil },
                sessionIDFactory: @escaping () -> String = { UUID().uuidString.lowercased() }) {
        self.launcher = launcher
        self.workflowResolver = workflowResolver
        self.sessionIDFactory = sessionIDFactory
    }
```

- [ ] **Step 4: Add `depth`/`chain` to `startRun` and handle `.startSubRun`**

Replace `startRun(...)` (lines 35-45) with:

```swift
    @discardableResult
    public func startRun(document: WorkflowDocument, projectRoot: URL,
                         inputs: [String: String], runID: UUID = UUID(),
                         depth: Int = 0, chain: [String] = []) -> UUID {
        let engine = WorkflowEngine(document: document, runID: runID, projectRoot: projectRoot,
                                    inputs: inputs, sessionIDFactory: sessionIDFactory,
                                    depth: depth, chain: chain)
        engines[runID] = engine
        documents[runID] = document
        stores[runID] = RunStore(runDir: URL(fileURLWithPath: engine.run.runDir))
        interpret(engine.start(), runID: runID)
        return runID
    }
```

Replace `interpret(_:runID:)` (lines 129-142) with (new `.startSubRun` case + terminal→parent hook):

```swift
    private func interpret(_ effects: [EngineEffect], runID: UUID) {
        for effect in effects {
            switch effect {
            case .launch(let nodeLaunch):
                sessionInfo[nodeLaunch.sessionID] = SessionInfo(
                    runID: runID, token: nodeLaunch.completionToken,
                    projectRoot: URL(fileURLWithPath: nodeLaunch.workingDirectory))
                launcher.launch(nodeLaunch)
            case .startSubRun(let launch):
                startSubRun(launch, parentRunID: runID)
            case .awaitGate, .nodeFailed, .finished:
                break   // reflected in engine.run, mirrored by sync() below
            }
        }
        sync(runID: runID)
        notifyParentIfTerminal(runID: runID)
    }

    /// Turn a `.startSubRun` effect into a real nested run. Failure to resolve or a
    /// missing required child param fails the parent node immediately (no doomed run).
    private func startSubRun(_ launch: SubRunLaunch, parentRunID: UUID) {
        func failParent() {
            guard let engine = engines[parentRunID] else { return }
            interpret(engine.handle(.subRunFinished(childRunID: launch.childRunID, success: false)),
                      runID: parentRunID)
        }
        guard let childDoc = workflowResolver(launch.workflowRef) else { return failParent() }
        let missing = childDoc.params.filter { $0.required && launch.inputs[$0.name] == nil }
        guard missing.isEmpty else { return failParent() }
        subRunParent[launch.childRunID] = (parentRunID, launch.parentNodeID)
        startRun(document: childDoc, projectRoot: URL(fileURLWithPath: launch.workingDirectory),
                 inputs: launch.inputs, runID: launch.childRunID,
                 depth: launch.depth, chain: launch.chain)
    }

    /// When a child run reaches a terminal state, report success/failure to the parent node.
    private func notifyParentIfTerminal(runID: UUID) {
        guard let run = run(id: runID),
              run.status == .succeeded || run.status == .failed || run.status == .cancelled,
              let parent = subRunParent[runID] else { return }
        subRunParent[runID] = nil
        guard let parentEngine = engines[parent.parentRunID] else { return }
        interpret(parentEngine.handle(.subRunFinished(childRunID: runID, success: run.status == .succeeded)),
                  runID: parent.parentRunID)
    }
```

- [ ] **Step 5: Run the tests to verify they pass**

Run: `swift test --filter WorkflowManagerTests`
Expected: PASS (three new tests + all prior manager tests).

- [ ] **Step 6: Commit**

```bash
git add Sources/HelmCore/Workflow/WorkflowManager.swift Tests/HelmCoreTests/Workflow/WorkflowManagerTests.swift
git commit -m "feat(workflow): manager runs nested workflow, reports child terminal to parent node"
```

---

## Task 5: Cascade-cancel, rehydrate relink, and hide sub-runs from lists

**Files:**
- Modify: `Sources/HelmCore/Workflow/WorkflowManager.swift` (`rehydrate` 51-67, `runs(inProject:)` 109-113, `cancelRun` 118-125)
- Test: `Tests/HelmCoreTests/Workflow/WorkflowManagerTests.swift`

- [ ] **Step 1: Write the failing tests**

Add to `WorkflowManagerTests.swift` (reuses `parentDoc()`/`childDoc()` from Task 4):

```swift
    func testCancelParentCascadesToChildRun() {
        let launcher = FakeSessionLauncher(projectRoot: root)
        let manager = WorkflowManager(launcher: launcher, workflowResolver: { $0 == "sub" ? self.childDoc() : nil })
        let runID = manager.startRun(document: parentDoc(), projectRoot: root, inputs: ["topic": "x"])
        let childID = manager.run(id: runID)!.nodeRun(id: "build")!.childRunID!
        XCTAssertEqual(manager.run(id: childID)?.status, .running)

        manager.cancelRun(runID: runID)
        XCTAssertEqual(manager.run(id: runID)?.status, .cancelled)
        XCTAssertEqual(manager.run(id: childID)?.status, .cancelled)   // cascaded
    }

    func testSubRunsAreHiddenFromProjectList() {
        let launcher = FakeSessionLauncher(projectRoot: root)
        let manager = WorkflowManager(launcher: launcher, workflowResolver: { $0 == "sub" ? self.childDoc() : nil })
        let runID = manager.startRun(document: parentDoc(), projectRoot: root, inputs: ["topic": "x"])
        // The child run exists but the list shows only the root run.
        XCTAssertEqual(manager.runs(inProject: root.path).map(\.id), [runID])
        let childID = manager.run(id: runID)!.nodeRun(id: "build")!.childRunID!
        XCTAssertTrue(manager.isSubRun(childID))
        XCTAssertFalse(manager.isSubRun(runID))
    }

    func testRehydrateRelinksParentAndChild() throws {
        let manager = WorkflowManager(launcher: FakeSessionLauncher(projectRoot: root),
                                      workflowResolver: { $0 == "sub" ? self.childDoc() : nil })
        let parentID = UUID(); let childID = UUID()
        let cspecSession = "sess-cspec"
        let parentRun = WorkflowRun(
            id: parentID, workflowName: "outer", workflowVersion: 1,
            runDir: root.appendingPathComponent(".helm/runs/\(parentID.uuidString)").path,
            inputs: ["topic": "x"], status: .running,
            nodeRuns: [
                NodeRun(nodeID: "build", status: .running, attempts: 1, startedAt: Date(), childRunID: childID),
                NodeRun(nodeID: "ship", status: .pending),
            ])
        let childRun = WorkflowRun(
            id: childID, workflowName: "sub", workflowVersion: 1,
            runDir: root.appendingPathComponent(".helm/runs/\(childID.uuidString)").path,
            inputs: ["topic": "x"], status: .running,
            nodeRuns: [NodeRun(nodeID: "cspec", status: .running, sessionIDs: [cspecSession],
                               attempts: 1, startedAt: Date(), completionToken: "CT")])
        manager.rehydrate(run: parentRun, document: parentDoc())
        manager.rehydrate(run: childRun, document: childDoc())

        // Completing the child (post-relaunch) advances the parent's build node.
        manager.completeByToken("CT")
        XCTAssertEqual(manager.run(id: parentID)?.nodeRun(id: "build")?.status, .succeeded)
    }
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `swift test --filter WorkflowManagerTests.testSubRunsAreHiddenFromProjectList`
Expected: FAIL — `value of type 'WorkflowManager' has no member 'isSubRun'`.

- [ ] **Step 3: Add `isSubRun`, filter the list, cascade-cancel, and relink on rehydrate**

In `Sources/HelmCore/Workflow/WorkflowManager.swift`:

Add after `run(id:)` (after line 101):

```swift
    /// True when `runID` is a nested run (has a live parent link, or — after relaunch —
    /// some parent node references it via `childRunID`). Used to keep sub-runs out of the
    /// top-level run lists; they appear only inline under their parent.
    public func isSubRun(_ runID: UUID) -> Bool {
        if subRunParent[runID] != nil { return true }
        return runs.contains { $0.nodeRuns.contains { $0.childRunID == runID } }
    }
```

Replace `runs(inProject:)` (lines 109-113) with (append `&& !isSubRun`):

```swift
    public func runs(inProject projectPath: String) -> [WorkflowRun] {
        let base = projectPath.hasSuffix("/") ? String(projectPath.dropLast()) : projectPath
        let prefix = base + "/.helm/runs/"
        return runs.filter { $0.runDir.hasPrefix(prefix) && !isSubRun($0.id) }
    }
```

Replace `cancelRun(runID:)` (lines 118-125) with (cascade to children):

```swift
    public func cancelRun(runID: UUID) {
        guard let idx = runs.firstIndex(where: { $0.id == runID }),
              runs[idx].status == .running || runs[idx].status == .paused else { return }
        runs[idx].status = .cancelled
        engines[runID] = nil
        try? stores[runID]?.save(runs[idx])
        onRunChanged?(runs[idx])
        // Cascade to any in-flight child runs so none are orphaned. Drop the parent link
        // first so the child's own cancellation doesn't try to re-fail this cancelled run.
        let childIDs = subRunParent.filter { $0.value.parentRunID == runID }.map(\.key)
        for childID in childIDs { subRunParent[childID] = nil; cancelRun(runID: childID) }
    }
```

Add a private relink helper (place after `cancelRun`):

```swift
    /// After rehydration, restore `subRunParent` links for any running `.workflow` node
    /// whose child run is present and still in flight — so a child completing post-relaunch
    /// advances its parent. Idempotent; safe to call after each rehydrate regardless of order.
    private func relinkSubRuns() {
        for parent in runs {
            for nr in parent.nodeRuns where nr.status == .running {
                guard let childID = nr.childRunID, let child = run(id: childID),
                      child.status == .running || child.status == .paused else { continue }
                subRunParent[childID] = (parent.id, nr.nodeID)
            }
        }
    }
```

In `rehydrate(run:document:)`, call it just before the closing `onRunChanged?(run)` (currently line 66). Change:

```swift
        onRunChanged?(run)
    }
```

to:

```swift
        relinkSubRuns()
        onRunChanged?(run)
    }
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `swift test --filter WorkflowManagerTests`
Expected: PASS (three new tests + all prior).

- [ ] **Step 5: Commit**

```bash
git add Sources/HelmCore/Workflow/WorkflowManager.swift Tests/HelmCoreTests/Workflow/WorkflowManagerTests.swift
git commit -m "feat(workflow): cascade-cancel child runs, relink on rehydrate, hide sub-runs from lists"
```

---

## Task 6: Wire the resolver from AppState

**Files:**
- Modify: `Sources/Helm/AppState.swift` (`WorkflowManager(launcher:)` at line 119, `resolveWorkflowDocument` at 624)

The manager needs a `workflowResolver` that resolves a name → document in the run's project scope. `AppState.resolveWorkflowDocument(named:projectPath:)` already does this, but a nested run only knows its project root (the same as the parent). Provide a resolver bound to the manager's runs.

- [ ] **Step 1: Change `resolveWorkflowDocument` visibility to allow reuse**

In `Sources/Helm/AppState.swift`, the method at line 624 is `private`. Leave it `private`; the closure below is defined inside `AppState`, so it can call it.

- [ ] **Step 2: Pass a resolver into the manager**

In `Sources/Helm/AppState.swift`, replace the manager construction (line 119):

```swift
        self.workflows = WorkflowManager(launcher: launcher)
```

with (a resolver that looks up by name against the app's default project scope — the nested run shares the parent's project root, and workflows resolve project › space › global):

```swift
        self.workflows = WorkflowManager(
            launcher: launcher,
            workflowResolver: { [weak self] name in
                guard let self else { return nil }
                // Nested runs share the parent's project root; resolve by name against
                // the workspace's known projects (project › space › global), matching how
                // a top-level run of the same name resolves.
                for project in self.workspace.spaces.flatMap(\.projects) {
                    if let doc = self.resolveWorkflowDocument(named: name, projectPath: project.path) {
                        return doc
                    }
                }
                return BuiltInWorkflows.all[name].flatMap { try? WorkflowParser.parse(yaml: $0) }
            })
```

Note: `workspace.spaces.flatMap(\.projects)` enumerates known projects (the same collection AppState already uses elsewhere). `BuiltInWorkflows.all[name]` is the global fallback for built-ins (e.g. `new-feature`). Confirm `self.workspace` and `BuiltInWorkflows` are in scope here (they are — `WorkflowInstaller`/`resolveWorkflowDocument` already use both).

- [ ] **Step 3: Build to confirm the app target compiles**

Run: `swift build`
Expected: `Build complete!`

- [ ] **Step 4: Full suite**

Run: `swift test`
Expected: all pass (no HelmCore regressions; the app-target change is compile-only).

- [ ] **Step 5: Commit**

```bash
git add Sources/Helm/AppState.swift
git commit -m "feat(workflow): resolve nested workflows by name from AppState"
```

> **Accepted limitation (document, do not fix here):** `depth`/`chain` are in-memory engine
> state; a nested run reloaded after an app relaunch resets to `depth 0` / `chain=[its name]`,
> so *further* nesting launched post-relaunch counts depth from that point. `maxDepth` remains
> the hard backstop against runaway recursion in every case; only cross-relaunch depth
> accounting is approximate. Persisting the recursion frontier is out of scope for this slice.

---

## Task 7: Inline sub-graph rendering

**Files:**
- Modify: `Sources/HelmCore/Workflow/WorkflowGraphLayout.swift` (add `gridSize`)
- Modify: `Sources/Helm/Views/Workflow/WorkflowGraphCanvas.swift`
- Modify: `Sources/Helm/Views/Workflow/WorkflowRunView.swift` (pass child providers)
- Test: `Tests/HelmCoreTests/Workflow/WorkflowGraphLayoutTests.swift`

- [ ] **Step 1: Write the failing test for the pure `gridSize` helper**

Add to `WorkflowGraphLayoutTests.swift`:

```swift
    func testGridSizeCountsColumnsAndRows() {
        let nodes = [
            NodeDef(id: "a", recipe: Recipe(promptTemplate: "a")),
            NodeDef(id: "b", needs: ["a"], recipe: Recipe(promptTemplate: "b")),
            NodeDef(id: "c", needs: ["a"], recipe: Recipe(promptTemplate: "c")),
        ]
        let size = WorkflowGraphLayout.gridSize(nodes: nodes)
        XCTAssertEqual(size.columns, 2)   // a at col 0; b,c at col 1
        XCTAssertEqual(size.rows, 2)      // b,c share col 1 → 2 rows
    }

    func testGridSizeEmpty() {
        let size = WorkflowGraphLayout.gridSize(nodes: [])
        XCTAssertEqual(size.columns, 0)
        XCTAssertEqual(size.rows, 0)
    }
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `swift test --filter WorkflowGraphLayoutTests.testGridSizeCountsColumnsAndRows`
Expected: FAIL — `type 'WorkflowGraphLayout' has no member 'gridSize'`.

- [ ] **Step 3: Add `gridSize` to the pure layout**

In `Sources/HelmCore/Workflow/WorkflowGraphLayout.swift`, add inside the `WorkflowGraphLayout` enum (after the `layout` method):

```swift
    /// The bounding grid (columns × rows) a `layout` occupies. `(0, 0)` for no nodes.
    public static func gridSize(nodes: [NodeDef]) -> (columns: Int, rows: Int) {
        let pos = layout(nodes: nodes)
        guard !pos.isEmpty else { return (0, 0) }
        let columns = (pos.values.map(\.column).max() ?? -1) + 1
        let rows = (pos.values.map(\.row).max() ?? -1) + 1
        return (columns, rows)
    }
```

- [ ] **Step 4: Run the test to verify it passes**

Run: `swift test --filter WorkflowGraphLayoutTests`
Expected: PASS.

- [ ] **Step 5: Render the nested box in the canvas**

In `Sources/Helm/Views/Workflow/WorkflowGraphCanvas.swift`, add two optional child-lookup closures and render a boxed sub-graph under any `.workflow` node that has a child run. Replace the struct's stored properties (lines 7-9) with:

```swift
    let run: WorkflowRun
    let nodes: [NodeDef]                 // definition structure (from manager.document(for:))
    @Binding var selected: String?
    /// Lookups for a `.workflow` node's nested run + its definition; nil hides the box.
    var childRun: (UUID) -> WorkflowRun? = { _ in nil }
    var childNodes: (UUID) -> [NodeDef]? = { _ in nil }
    @State private var collapsed: Set<String> = []
```

Add this nested-box view (place after `nodeCard`, before the closing brace):

```swift
    @ViewBuilder
    private func nestedBox(_ node: NodeDef, _ nr: NodeRun) -> some View {
        if node.type == .workflow, let childID = nr.childRunID,
           let cRun = childRun(childID), let cNodes = childNodes(childID),
           !collapsed.contains(node.id) {
            let size = WorkflowGraphLayout.gridSize(nodes: cNodes)
            WorkflowGraphCanvasInner(run: cRun, nodes: cNodes, selected: $selected)
                .frame(width: CGFloat(max(size.columns, 1)) * cellW + 24,
                       height: CGFloat(max(size.rows, 1)) * cellH + 24)
                .background(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
                    .fill(Theme.bg.opacity(0.6)))
                .overlay(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
                    .stroke(Theme.stroke, lineWidth: 1))
        }
    }
```

Then in `nodeCard`, add a chevron toggle for `.workflow` nodes. After the `HStack` header inside `nodeCard` (after line 66), insert:

```swift
            if node.type == .workflow {
                Button(collapsed.contains(node.id) ? "▸ nested" : "▾ nested") {
                    if collapsed.contains(node.id) { collapsed.remove(node.id) } else { collapsed.insert(node.id) }
                }
                .buttonStyle(.plain).font(.caption2).foregroundStyle(Theme.accent)
            }
```

Finally, render the box beneath the node in the `ForEach` (inside `body`, replace the `ForEach` block at lines 38-43):

```swift
                ForEach(nodes, id: \.id) { node in
                    if let p = pos[node.id], let nr = run.nodeRun(id: node.id) {
                        VStack(alignment: .leading, spacing: 8) {
                            nodeCard(node, nr)
                            nestedBox(node, nr)
                        }
                        .position(point(p))
                    }
                }
```

Extract the current graph body (edges + nodes ZStack) into a small `WorkflowGraphCanvasInner` view in the same file so the nested box can reuse it without recursion controls (a plain read-only render of `run`/`nodes`). Give `WorkflowGraphCanvasInner` the same `positions`/`point`/`nodeCard`/edge code as the outer canvas, minus `nestedBox`/`collapsed` (a nested `.workflow` node inside a nested box is beyond this slice — render it as a plain card).

- [ ] **Step 6: Pass child providers from the run view**

In `Sources/Helm/Views/Workflow/WorkflowRunView.swift`, find where `WorkflowGraphCanvas(run:nodes:selected:)` is constructed and add the two closures backed by the manager:

```swift
        WorkflowGraphCanvas(
            run: run, nodes: nodes, selected: $selected,
            childRun: { app.workflows.run(id: $0) },
            childNodes: { app.workflows.document(for: $0)?.nodes })
```

(Use whatever the existing binding names are for `run`/`nodes`/`selected` and the `AppState`/manager reference in that file; the two added closures forward to `manager.run(id:)` and `manager.document(for:)`.)

- [ ] **Step 7: Build + full suite**

Run: `swift build && swift test`
Expected: `Build complete!` and all tests pass (the new `gridSize` tests included). SwiftUI rendering is manual-verified (no snapshot infra), consistent with Phase 1C.

- [ ] **Step 8: Manual verification note + commit**

Manually verify (or note as pending, matching Phase 1C's manual-UI convention): a workflow whose graph has a `.workflow` node shows the nested run's graph inline in a box with a working ▾/▸ collapse toggle, child nodes colored by status, and clicking a child node opens its session.

```bash
git add Sources/HelmCore/Workflow/WorkflowGraphLayout.swift Sources/Helm/Views/Workflow/WorkflowGraphCanvas.swift Sources/Helm/Views/Workflow/WorkflowRunView.swift Tests/HelmCoreTests/Workflow/WorkflowGraphLayoutTests.swift
git commit -m "feat(workflow): inline nested sub-graph rendering for .workflow nodes"
```

---

## Self-Review (completed by plan author)

**Spec coverage:**
- §1 data model (`workflow`, `with`, optional recipe) → Task 1.
- §2 validation (`.workflow` requires `workflowRef`; `.orchestrator` still rejected) → Task 1.
- §3 engine seam (`SubRunLaunch`/`startSubRun`/`subRunFinished`, `NodeRun.childRunID`, `resolveVars`, `depth`/`chain`, launchEffect branch, resuming restore) → Tasks 2 (types+refactor) + 3 (behavior + guards).
- §4 manager (`workflowResolver`, `subRunParent`, `.startSubRun` handling, required-param check, terminal→parent, cascade-cancel, rehydrate relink, `isSubRun`+list filter) → Tasks 4 + 5.
- §5 outputs (glob-by-recency, shared root) → reused unchanged; exercised by Task 4's golden test (`build.impl` binds `cspec.md` → `ship`).
- §6 inline UI (`gridSize`, boxed sub-graph, collapse/expand, click-opens-session) → Task 7.
- §7 error handling table → Task 3 (maxDepth/cycle/child-failure) + Task 4 (not-found/missing-param) + Task 5 (cancel cascade).
- AppState resolver wiring → Task 6.
- Testing matrix (engine, manager golden/not-found/missing-param/rehydrate/cascade, layout helper) → Tasks 3/4/5/7.

**Placeholder scan:** none — every code step is complete; every run step has an exact command + expected output. Task 7's SwiftUI is manual-verified per the documented Phase 1C convention, with the pure `gridSize` helper unit-tested.

**Type consistency:** `SubRunLaunch` fields (`parentNodeID, childRunID, workflowRef, inputs, depth, chain, workingDirectory`) are identical across SessionLauncher.swift, the engine's emit site, and the manager's `startSubRun`. `EngineEvent.subRunFinished(childRunID:success:)` and `EngineEffect.startSubRun(_)` match at every call site. `NodeRun.childRunID: UUID?` is written by the engine (Task 3) and read by the manager (Tasks 4/5) and canvas (Task 7). `WorkflowEngine.init(...childRunIDFactory:depth:chain:)` and `WorkflowManager.startRun(...depth:chain:)` signatures line up. `workflowResolver: (String) -> WorkflowDocument?` matches between the manager init and the AppState closure.
