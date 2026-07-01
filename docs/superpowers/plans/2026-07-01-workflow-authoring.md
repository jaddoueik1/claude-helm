# In-App Workflow Authoring Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let users create, edit, and delete custom workflows through a structured node-builder form (scoped to project/space/global) instead of hand-dropping YAML.

**Architecture:** A pure write path in `HelmCore/Workflow/` mirrors the existing read path: extract `WorkflowValidator` from the parser, give the definition models `Encodable` for round-trip-verified YAML emission (Yams), and add a scope-aware `WorkflowWriter` with safe-slug names, collision/built-in guards, and delete. The app layer adds two SwiftUI sheets (`WorkflowLibrarySheet` to manage, `WorkflowBuilderSheet` to author) reached from a `New run · Manage workflows…` toolbar menu, plus thin `AppState` glue.

**Tech Stack:** Swift, SwiftUI, Yams (already a dependency), XCTest. `HelmCore` (pure, unit-tested) + `Helm` (app, manual-verified) split.

**Spec:** `docs/superpowers/specs/2026-07-01-workflow-authoring-design.md`

**Branch:** Implement on a dedicated worktree/branch `feat/workflow-authoring` off `main` (use superpowers:using-git-worktrees before Task 1).

---

## File Structure

**New — `Sources/HelmCore/Workflow/`:**
- `WorkflowValidator.swift` — pure, returns *all* validation errors for a `WorkflowDocument`.
- `WorkflowWriter.swift` — scope-aware persistence (`save`/`delete`/`path`/`isSafeName`) + `WorkflowYAML` encoder helper.

**Changed — `Sources/HelmCore/Workflow/`:**
- `WorkflowParser.swift` — `validate` delegates to `WorkflowValidator`.
- `WorkflowModels.swift` — `WorkflowDocument`, `NodeDef`, `RunInput` gain `Encodable`.

**New — `Sources/Helm/Views/Workflow/`:**
- `WorkflowDraftModel.swift` — app-layer, SwiftUI-friendly editable draft (UUID-keyed rows) ↔ `WorkflowDocument`.
- `WorkflowBuilderSheet.swift` — the structured form.
- `WorkflowLibrarySheet.swift` — the manage-definitions list.

**Changed — `Sources/Helm/`:**
- `AppState.swift` — `saveWorkflow`, `deleteWorkflow`, `loadWorkflowDocument` glue.
- `Views/Workflow/WorkflowsTabView.swift`, `WorkflowsMissionControlView.swift` — toolbar menu + empty-state affordance.

**New tests — `Tests/HelmCoreTests/Workflow/`:**
- `WorkflowValidatorTests.swift`, `WorkflowSerializationTests.swift`, `WorkflowWriterTests.swift`.

> **Note on the "no new draft type" spec line:** the *validated and persisted* unit is still `WorkflowDocument` (the builder converts to it before validating/saving). `WorkflowDraftModel` is purely SwiftUI editing state (stable UUID row identities) in the app layer — not a second persisted model. This keeps `HelmCore` clean while giving the form workable bindings.

---

## Task 1: Extract `WorkflowValidator` from the parser

**Files:**
- Create: `Sources/HelmCore/Workflow/WorkflowValidator.swift`
- Modify: `Sources/HelmCore/Workflow/WorkflowParser.swift:23-57`
- Test: `Tests/HelmCoreTests/Workflow/WorkflowValidatorTests.swift`

- [ ] **Step 1: Write the failing test**

Create `Tests/HelmCoreTests/Workflow/WorkflowValidatorTests.swift`:

```swift
import XCTest
@testable import HelmCore

final class WorkflowValidatorTests: XCTestCase {
    private func doc(_ nodes: [NodeDef], name: String = "w") -> WorkflowDocument {
        WorkflowDocument(name: name, nodes: nodes)
    }

    func testValidDocumentHasNoErrors() {
        let d = doc([
            NodeDef(id: "a", recipe: Recipe(promptTemplate: "hi"),
                    outputs: ["spec": "*.md"]),
            NodeDef(id: "b", needs: ["a"], recipe: Recipe(promptTemplate: "yo"),
                    inputs: ["spec": ArtifactBinding(from: "a.spec")]),
        ])
        XCTAssertTrue(WorkflowValidator.validate(d).isEmpty)
    }

    func testEmptyNameReported() {
        XCTAssertTrue(WorkflowValidator.validate(doc([
            NodeDef(id: "a", recipe: Recipe(promptTemplate: "x"))
        ], name: "")).contains(.validation("workflow name is required")))
    }

    func testDuplicateNodeIdReported() {
        let errs = WorkflowValidator.validate(doc([
            NodeDef(id: "a", recipe: Recipe(promptTemplate: "x")),
            NodeDef(id: "a", recipe: Recipe(promptTemplate: "y")),
        ]))
        XCTAssertTrue(errs.contains(.validation("duplicate node id: a")))
    }

    func testEmptyRecipeReported() {
        let errs = WorkflowValidator.validate(doc([
            NodeDef(id: "a", recipe: Recipe())
        ]))
        XCTAssertTrue(errs.contains(.validation("node a needs a skill or prompt")))
    }

    func testUnknownNeedsReported() {
        let errs = WorkflowValidator.validate(doc([
            NodeDef(id: "a", needs: ["ghost"], recipe: Recipe(promptTemplate: "x"))
        ]))
        XCTAssertTrue(errs.contains(.validation("node a needs unknown node: ghost")))
    }

    func testUnknownInputBindingReported() {
        let errs = WorkflowValidator.validate(doc([
            NodeDef(id: "a", recipe: Recipe(promptTemplate: "x"), outputs: ["spec": "*.md"]),
            NodeDef(id: "b", needs: ["a"], recipe: Recipe(promptTemplate: "y"),
                    inputs: ["spec": ArtifactBinding(from: "a.wrong")]),
        ]))
        XCTAssertTrue(errs.contains(.validation("node b input 'spec' binds to unknown output: a.wrong")))
    }

    func testUnsupportedTypeAndGateReported() {
        let errs = WorkflowValidator.validate(doc([
            NodeDef(id: "a", type: .orchestrator, recipe: Recipe(promptTemplate: "x"), gate: .conditional)
        ]))
        XCTAssertTrue(errs.contains(.validation("node a: node type 'orchestrator' is not supported in this version")))
        XCTAssertTrue(errs.contains(.validation("node a: 'conditional' gate is not supported in this version")))
    }

    func testDuplicateIdsDoNotCrashOutputLookup() {
        // Regression: the original parser threw before building the outputs map;
        // the validator must not crash on duplicate ids (no uniqueKeysWithValues on node ids).
        let errs = WorkflowValidator.validate(doc([
            NodeDef(id: "a", recipe: Recipe(promptTemplate: "x"), outputs: ["o": "*.md"]),
            NodeDef(id: "a", recipe: Recipe(promptTemplate: "y"), outputs: ["o": "*.md"]),
        ]))
        XCTAssertFalse(errs.isEmpty)   // reports the dup; does not trap
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter WorkflowValidatorTests`
Expected: FAIL — `cannot find 'WorkflowValidator' in scope`.

- [ ] **Step 3: Create the validator**

Create `Sources/HelmCore/Workflow/WorkflowValidator.swift`:

```swift
import Foundation

/// Pure validation for a ``WorkflowDocument``. Returns *all* problems (the parser
/// throws only the first). Extracted verbatim from `WorkflowParser.validate` so the
/// authoring form and the parser enforce identical rules.
public enum WorkflowValidator {
    public static func validate(_ doc: WorkflowDocument) -> [WorkflowError] {
        var errors: [WorkflowError] = []

        if doc.name.isEmpty { errors.append(.validation("workflow name is required")) }

        var ids = Set<String>()
        for node in doc.nodes {
            if node.id.isEmpty {
                errors.append(.validation("node id is required"))
            } else if !ids.insert(node.id).inserted {
                errors.append(.validation("duplicate node id: \(node.id)"))
            }
            if node.recipe.skill == nil && node.recipe.promptTemplate == nil {
                errors.append(.validation("node \(node.id) needs a skill or prompt"))
            }
        }

        for node in doc.nodes {
            for dep in node.needs where !ids.contains(dep) {
                errors.append(.validation("node \(node.id) needs unknown node: \(dep)"))
            }
        }

        // Build defensively with `uniquingKeysWith` — duplicate ids must not trap here.
        let outputsByNode = Dictionary(
            doc.nodes.map { ($0.id, Set($0.outputs.keys)) },
            uniquingKeysWith: { first, _ in first }
        )
        for node in doc.nodes {
            if node.type != .session {
                errors.append(.validation("node \(node.id): node type '\(node.type.rawValue)' is not supported in this version"))
            }
            if node.gate == .conditional {
                errors.append(.validation("node \(node.id): 'conditional' gate is not supported in this version"))
            }
            for (inputName, binding) in node.inputs {
                let parts = binding.from.split(separator: ".", maxSplits: 1).map(String.init)
                if parts.count != 2 || outputsByNode[parts[0]]?.contains(parts[1]) != true {
                    errors.append(.validation("node \(node.id) input '\(inputName)' binds to unknown output: \(binding.from)"))
                }
            }
        }

        return errors
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter WorkflowValidatorTests`
Expected: PASS (all 8 tests).

- [ ] **Step 5: Make the parser delegate to the validator**

In `Sources/HelmCore/Workflow/WorkflowParser.swift`, replace the entire private `validate(_:)` method (lines 23-57) with:

```swift
    private static func validate(_ doc: WorkflowDocument) throws {
        if let first = WorkflowValidator.validate(doc).first { throw first }
    }
```

- [ ] **Step 6: Run the parser tests to verify no regression**

Run: `swift test --filter WorkflowParserTests`
Expected: PASS (all existing parser tests — the extraction is behavior-preserving).

- [ ] **Step 7: Commit**

```bash
git add Sources/HelmCore/Workflow/WorkflowValidator.swift Sources/HelmCore/Workflow/WorkflowParser.swift Tests/HelmCoreTests/Workflow/WorkflowValidatorTests.swift
git commit -m "feat(workflow): extract WorkflowValidator from the parser"
```

---

## Task 2: Encodable models + round-trip-verified YAML emission

**Files:**
- Modify: `Sources/HelmCore/Workflow/WorkflowModels.swift` (add `Encodable` to `WorkflowDocument`, `NodeDef`, `RunInput`)
- Create: `Sources/HelmCore/Workflow/WorkflowWriter.swift` (only the `WorkflowYAML` enum in this task; the `WorkflowWriter` struct comes in Task 3)
- Test: `Tests/HelmCoreTests/Workflow/WorkflowSerializationTests.swift`

- [ ] **Step 1: Write the failing test**

Create `Tests/HelmCoreTests/Workflow/WorkflowSerializationTests.swift`:

```swift
import XCTest
@testable import HelmCore

final class WorkflowSerializationTests: XCTestCase {
    func testFullNewFeatureShapeRoundTrips() throws {
        let doc = WorkflowDocument(
            name: "new-feature",
            description: "Brainstorm a spec, plan it, then build it.",
            defaults: ParamSet(model: "sonnet", effort: .high, permissionMode: .acceptEdits),
            params: [RunInput(name: "feature", prompt: "What are we building?", required: true)],
            nodes: [
                NodeDef(id: "spec",
                        recipe: Recipe(skill: "brainstorming", promptTemplate: "Write a design spec for: {{feature}}"),
                        outputs: ["spec": "docs/superpowers/specs/*-design.md"], gate: .manual),
                NodeDef(id: "plan", needs: ["spec"],
                        recipe: Recipe(skill: "writing-plans", promptTemplate: "Plan from {{spec}}"),
                        inputs: ["spec": ArtifactBinding(from: "spec.spec")],
                        outputs: ["plan": "docs/superpowers/plans/*.md"], gate: .manual),
                NodeDef(id: "build", needs: ["plan"],
                        recipe: Recipe(skill: "executing-plans", promptTemplate: "Execute {{plan}}."),
                        params: ParamSet(model: "opus"),
                        inputs: ["plan": ArtifactBinding(from: "plan.plan")], gate: .auto),
            ])
        let yaml = try WorkflowYAML.encode(doc)
        let back = try WorkflowParser.parse(yaml: yaml)
        XCTAssertEqual(back, doc)
    }

    func testInheritedParamsAndDefaultsEmitNothing() throws {
        let doc = WorkflowDocument(name: "w", nodes: [
            NodeDef(id: "a", recipe: Recipe(promptTemplate: "hi"))
        ])
        let yaml = try WorkflowYAML.encode(doc)
        XCTAssertFalse(yaml.contains("model:"))
        XCTAssertFalse(yaml.contains("gate:"))     // .auto omitted
        XCTAssertFalse(yaml.contains("needs:"))    // empty omitted
        XCTAssertFalse(yaml.contains("type:"))     // .session omitted
        let back = try WorkflowParser.parse(yaml: yaml)
        XCTAssertNil(back.nodes[0].params.model)
        XCTAssertEqual(back.nodes[0].gate, .auto)
        XCTAssertEqual(back.nodes[0].type, .session)
    }

    func testPromptWithSpecialCharactersRoundTrips() throws {
        let tricky = "Line one: \"quoted\" & 'apostrophe'\nLine two - with: a colon"
        let doc = WorkflowDocument(name: "w", nodes: [
            NodeDef(id: "a", recipe: Recipe(promptTemplate: tricky))
        ])
        let back = try WorkflowParser.parse(yaml: try WorkflowYAML.encode(doc))
        XCTAssertEqual(back.nodes[0].recipe.promptTemplate, tricky)
    }

    func testEncodedYamlCarriesGeneratedHeader() throws {
        let doc = WorkflowDocument(name: "w", nodes: [
            NodeDef(id: "a", recipe: Recipe(promptTemplate: "hi"))
        ])
        XCTAssertTrue(try WorkflowYAML.encode(doc).hasPrefix("# Generated by Helm"))
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter WorkflowSerializationTests`
Expected: FAIL — `cannot find 'WorkflowYAML' in scope` (and encode errors once that resolves).

- [ ] **Step 3: Add `Encodable` to `RunInput`**

In `Sources/HelmCore/Workflow/WorkflowModels.swift`, change the `RunInput` declaration from `Decodable` to `Codable`:

```swift
public struct RunInput: Codable, Sendable, Equatable {
```

and add this `encode` method inside `RunInput` (after its `init(name:prompt:required:)`):

```swift
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(prompt, forKey: .prompt)
        try c.encode(required, forKey: .required)
    }
```

- [ ] **Step 4: Add `Encodable` to `NodeDef`**

Change the `NodeDef` declaration from `Decodable` to `Codable`:

```swift
public struct NodeDef: Codable, Sendable, Equatable {
```

and add this `encode` method inside `NodeDef` (after its programmatic `init`). It re-flattens `ParamSet` to the node's top level, mirroring `init(from:)`, and omits structural defaults so the YAML stays minimal:

```swift
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        if !needs.isEmpty { try c.encode(needs, forKey: .needs) }
        if type != .session { try c.encode(type, forKey: .type) }
        try c.encode(recipe, forKey: .recipe)
        if !inputs.isEmpty { try c.encode(inputs, forKey: .inputs) }
        if !outputs.isEmpty { try c.encode(outputs, forKey: .outputs) }
        if gate != .auto { try c.encode(gate, forKey: .gate) }
        // Param fields live at the node's top level (same as decode).
        try params.encode(to: encoder)
    }
```

- [ ] **Step 5: Add `Encodable` to `WorkflowDocument`**

Change the `WorkflowDocument` declaration from `Decodable` to `Codable`:

```swift
public struct WorkflowDocument: Codable, Sendable, Equatable {
```

and add this `encode` method inside `WorkflowDocument` (after its programmatic `init`):

```swift
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(apiVersion, forKey: .apiVersion)
        try c.encode(name, forKey: .name)
        try c.encode(version, forKey: .version)
        try c.encodeIfPresent(description, forKey: .description)
        if defaults != ParamSet() { try c.encode(defaults, forKey: .defaults) }
        if !params.isEmpty { try c.encode(params, forKey: .params) }
        try c.encode(nodes, forKey: .nodes)
    }
```

- [ ] **Step 6: Add the `WorkflowYAML` encoder helper**

Create `Sources/HelmCore/Workflow/WorkflowWriter.swift` with just the encoder for now:

```swift
import Foundation
import Yams

/// Serializes a ``WorkflowDocument`` to YAML. Yams owns all string escaping,
/// quoting, and multiline handling; a single header comment marks the file as
/// tool-generated but hand-editable.
public enum WorkflowYAML {
    public static func encode(_ doc: WorkflowDocument) throws -> String {
        let body = try YAMLEncoder().encode(doc)
        return "# Generated by Helm — safe to edit\n" + body
    }
}
```

- [ ] **Step 7: Run test to verify it passes**

Run: `swift test --filter WorkflowSerializationTests`
Expected: PASS (all 4 tests). If `testFullNewFeatureShapeRoundTrips` fails on equality, print `yaml` and diff the re-parsed doc — the usual cause is a structural default being encoded when it should be omitted.

- [ ] **Step 8: Run the model + parser tests for regression**

Run: `swift test --filter WorkflowModelsTests && swift test --filter WorkflowParserTests`
Expected: PASS.

- [ ] **Step 9: Commit**

```bash
git add Sources/HelmCore/Workflow/WorkflowModels.swift Sources/HelmCore/Workflow/WorkflowWriter.swift Tests/HelmCoreTests/Workflow/WorkflowSerializationTests.swift
git commit -m "feat(workflow): Encodable models + round-trip YAML emission"
```

---

## Task 3: `WorkflowWriter` — scope-aware persistence

**Files:**
- Modify: `Sources/HelmCore/Workflow/WorkflowWriter.swift` (add the `WorkflowWriter` struct next to `WorkflowYAML`)
- Test: `Tests/HelmCoreTests/Workflow/WorkflowWriterTests.swift`

- [ ] **Step 1: Write the failing test**

Create `Tests/HelmCoreTests/Workflow/WorkflowWriterTests.swift`:

```swift
import XCTest
@testable import HelmCore

final class WorkflowWriterTests: XCTestCase {
    private var root: URL!
    private var support: URL!
    private var projectPath: String!

    override func setUpWithError() throws {
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("helm-wf-writer-\(UUID().uuidString)")
        support = root.appendingPathComponent("support")
        projectPath = root.appendingPathComponent("project").path
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func writer(project: Bool = true, space: UUID? = nil) -> WorkflowWriter {
        WorkflowWriter(scopes: WorkflowScopes(
            supportDir: support, spaceID: space, projectPath: project ? projectPath : nil))
    }
    private func doc(_ name: String) -> WorkflowDocument {
        WorkflowDocument(name: name, nodes: [NodeDef(id: "a", recipe: Recipe(promptTemplate: "hi"))])
    }

    func testSaveWritesParseableFileToProjectScope() throws {
        let url = try writer().save(doc("my-flow"), scope: .project)
        XCTAssertEqual(url.lastPathComponent, "my-flow.yaml")
        XCTAssertTrue(url.path.hasSuffix("/project/.helm/workflows/my-flow.yaml"))
        let back = try WorkflowParser.parse(yaml: String(contentsOf: url, encoding: .utf8))
        XCTAssertEqual(back.name, "my-flow")
    }

    func testSameScopeCollisionIsBlocked() throws {
        _ = try writer().save(doc("dup"), scope: .project)
        XCTAssertThrowsError(try writer().save(doc("dup"), scope: .project)) {
            XCTAssertEqual($0 as? WorkflowWriter.WriteError, .nameExists("dup", .project))
        }
    }

    func testOverwritingTheEditedFileIsAllowed() throws {
        let url = try writer().save(doc("edit-me"), scope: .project)
        let edited = WorkflowDocument(name: "edit-me", nodes: [
            NodeDef(id: "a", recipe: Recipe(promptTemplate: "changed"))
        ])
        let url2 = try writer().save(edited, scope: .project, overwriting: url)
        XCTAssertEqual(url, url2)
        let back = try WorkflowParser.parse(yaml: String(contentsOf: url2, encoding: .utf8))
        XCTAssertEqual(back.nodes[0].recipe.promptTemplate, "changed")
    }

    func testRefusesToOverwriteBuiltInInGlobal() {
        XCTAssertThrowsError(try writer(project: false).save(doc("new-feature"), scope: .global)) {
            XCTAssertEqual($0 as? WorkflowWriter.WriteError, .isBuiltIn("new-feature"))
        }
    }

    func testBuiltInNameIsFineOutsideGlobal() throws {
        let url = try writer().save(doc("new-feature"), scope: .project)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testRejectsUnsafeNames() {
        for bad in ["", "../evil", "Has Space", "UPPER", "dots.in.name", "sub/dir"] {
            XCTAssertThrowsError(try writer().save(doc(bad), scope: .project),
                                 "expected \(bad) to be rejected")
        }
    }

    func testRejectsInvalidDocument() {
        let invalid = WorkflowDocument(name: "bad", nodes: [NodeDef(id: "a", recipe: Recipe())])
        XCTAssertThrowsError(try writer().save(invalid, scope: .project)) {
            guard case .invalidDocument = ($0 as? WorkflowWriter.WriteError) else {
                return XCTFail("expected .invalidDocument, got \($0)")
            }
        }
    }

    func testScopeUnavailableWhenDirMissing() {
        // project=false → no projectDir, so a .project save has nowhere to go.
        XCTAssertThrowsError(try writer(project: false).save(doc("x"), scope: .project)) {
            XCTAssertEqual($0 as? WorkflowWriter.WriteError, .scopeUnavailable(.project))
        }
    }

    func testDeleteRemovesFile() throws {
        let url = try writer().save(doc("gone"), scope: .project)
        try writer().delete(at: url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testDeleteMissingFileThrows() {
        let ghost = URL(fileURLWithPath: projectPath)
            .appendingPathComponent(".helm/workflows/ghost.yaml")
        XCTAssertThrowsError(try writer().delete(at: ghost))
    }

    func testDeleteRefusesBuiltInInGlobal() throws {
        let w = writer(project: false)
        let globalDir = support.appendingPathComponent("workflows")
        try FileManager.default.createDirectory(at: globalDir, withIntermediateDirectories: true)
        let url = globalDir.appendingPathComponent("new-feature.yaml")
        try "name: new-feature\nnodes: []\n".write(to: url, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try w.delete(at: url)) {
            XCTAssertEqual($0 as? WorkflowWriter.WriteError, .isBuiltIn("new-feature"))
        }
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter WorkflowWriterTests`
Expected: FAIL — `cannot find 'WorkflowWriter' in scope`.

- [ ] **Step 3: Implement `WorkflowWriter`**

Append to `Sources/HelmCore/Workflow/WorkflowWriter.swift` (below the existing `WorkflowYAML` enum):

```swift
/// The only code that writes workflow *definition* files. Pure I/O over the three
/// scope directories from ``WorkflowScopes``. Guards every write: safe-slug names,
/// same-scope collision, built-in protection, and a round-trip parse check so a file
/// that would not parse never reaches disk.
public struct WorkflowWriter {
    public enum WriteError: Error, Equatable {
        case invalidName(String)
        case nameExists(String, WorkflowScope)
        case isBuiltIn(String)
        case invalidDocument(String)
        case roundTripMismatch
        case scopeUnavailable(WorkflowScope)
    }

    private let scopes: WorkflowScopes
    public init(scopes: WorkflowScopes) { self.scopes = scopes }

    /// The directory backing a scope, or nil when this scope has no target
    /// (e.g. `.project` with no project path, `.space` with no space id).
    public func directory(for scope: WorkflowScope) -> URL? {
        switch scope {
        case .global:  return scopes.globalDir
        case .space:   return scopes.spaceDir
        case .project: return scopes.projectDir
        }
    }

    public func path(forName name: String, scope: WorkflowScope) throws -> URL {
        guard Self.isSafeName(name) else { throw WriteError.invalidName(name) }
        guard let dir = directory(for: scope) else { throw WriteError.scopeUnavailable(scope) }
        return dir.appendingPathComponent("\(name).yaml")
    }

    /// Persist `document` to `scope`. `overwriting` is the URL of the file being
    /// edited — the only case where an existing file may be replaced.
    @discardableResult
    public func save(_ document: WorkflowDocument,
                     scope: WorkflowScope,
                     overwriting existing: URL? = nil) throws -> URL {
        guard Self.isSafeName(document.name) else { throw WriteError.invalidName(document.name) }
        if let first = WorkflowValidator.validate(document).first {
            throw WriteError.invalidDocument(describe(first))
        }
        // Built-ins are Duplicate-only: never writable in their global home.
        if scope == .global, BuiltInWorkflows.all[document.name] != nil {
            throw WriteError.isBuiltIn(document.name)
        }
        guard let dir = directory(for: scope) else { throw WriteError.scopeUnavailable(scope) }
        let url = dir.appendingPathComponent("\(document.name).yaml")
        if FileManager.default.fileExists(atPath: url.path), url != existing {
            throw WriteError.nameExists(document.name, scope)
        }

        let yaml = try WorkflowYAML.encode(document)
        guard let reparsed = try? WorkflowParser.parse(yaml: yaml), reparsed == document else {
            throw WriteError.roundTripMismatch
        }

        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try yaml.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    public func delete(at url: URL) throws {
        let name = url.deletingPathExtension().lastPathComponent
        if BuiltInWorkflows.all[name] != nil,
           url.path.hasPrefix(scopes.globalDir.path + "/") {
            throw WriteError.isBuiltIn(name)
        }
        try FileManager.default.removeItem(at: url)
    }

    /// Slug rule: `[a-z0-9-]+`, non-empty — no separators, spaces, dots, or uppercase,
    /// so a name can never escape its scope directory.
    public static func isSafeName(_ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
        return name.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private func describe(_ error: WorkflowError) -> String {
        switch error {
        case .parse(let m), .validation(let m): return m
        }
    }
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter WorkflowWriterTests`
Expected: PASS (all 12 tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/HelmCore/Workflow/WorkflowWriter.swift Tests/HelmCoreTests/Workflow/WorkflowWriterTests.swift
git commit -m "feat(workflow): scope-aware WorkflowWriter with collision + built-in guards"
```

---

## Task 4: AppState glue

**Files:**
- Modify: `Sources/Helm/AppState.swift` (add to the `// MARK: - Workflows` section, after line ~668)

- [ ] **Step 1: Add the writer/loader glue**

In `Sources/Helm/AppState.swift`, immediately after the existing `startWorkflow(_ location:in:inputs:)` method (ends ~line 668), add:

```swift
    // MARK: - Workflow authoring

    /// Parse a located workflow file back into a document (for editing / duplicating).
    func loadWorkflowDocument(_ location: WorkflowLocation) -> WorkflowDocument? {
        guard let yaml = try? String(contentsOf: location.url, encoding: .utf8) else { return nil }
        return try? WorkflowParser.parse(yaml: yaml)
    }

    /// Whether a location is a shipped built-in (Duplicate-only in the UI).
    func isBuiltIn(_ location: WorkflowLocation) -> Bool {
        location.scope == .global && BuiltInWorkflows.all[location.name] != nil
    }

    /// Persist an authored/edited workflow. `project` supplies the project scope path;
    /// `spaceID` the space scope. `overwriting` is set only when editing in place.
    @discardableResult
    func saveWorkflow(_ document: WorkflowDocument,
                      scope: WorkflowScope,
                      project: Project?,
                      spaceID: UUID?,
                      overwriting: URL?) throws -> URL {
        let scopes = WorkflowScopes(supportDir: WorkflowScopes.supportDir(),
                                    spaceID: spaceID, projectPath: project?.path)
        return try WorkflowWriter(scopes: scopes)
            .save(document, scope: scope, overwriting: overwriting)
    }

    func deleteWorkflow(at url: URL) throws {
        let scopes = WorkflowScopes(supportDir: WorkflowScopes.supportDir(),
                                    spaceID: nil, projectPath: nil)
        try WorkflowWriter(scopes: scopes).delete(at: url)
    }

    /// Spaces available as save targets (for the space-scope picker).
    var authoringSpaces: [Space] { workspace.spaces }

    /// All projects (for the project-scope picker when authoring globally).
    var authoringProjects: [Project] { workspace.spaces.flatMap(\.projects) }
```

- [ ] **Step 2: Build to verify it compiles**

Run: `swift build`
Expected: builds with no errors.

- [ ] **Step 3: Commit**

```bash
git add Sources/Helm/AppState.swift
git commit -m "feat(workflow): AppState glue for authoring (save/delete/load)"
```

---

## Task 5: `WorkflowDraftModel` — editable draft ↔ document

**Files:**
- Create: `Sources/Helm/Views/Workflow/WorkflowDraftModel.swift`

- [ ] **Step 1: Create the draft model**

Create `Sources/Helm/Views/Workflow/WorkflowDraftModel.swift`:

```swift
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
            params: params.map {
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
```

- [ ] **Step 2: Build to verify it compiles**

Run: `swift build`
Expected: builds with no errors.

- [ ] **Step 3: Commit**

```bash
git add Sources/Helm/Views/Workflow/WorkflowDraftModel.swift
git commit -m "feat(workflow-ui): editable draft model bridging form and document"
```

---

## Task 6: `WorkflowBuilderSheet` — the structured form

**Files:**
- Create: `Sources/Helm/Views/Workflow/WorkflowBuilderSheet.swift`

- [ ] **Step 1: Create the builder sheet**

Create `Sources/Helm/Views/Workflow/WorkflowBuilderSheet.swift`:

```swift
import SwiftUI
import HelmCore

/// Structured node-builder form. Authors a `WorkflowDocument` visually and saves it
/// through `AppState.saveWorkflow`. Live-validates via `WorkflowValidator`; Save is
/// disabled while any error remains.
struct WorkflowBuilderSheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss

    /// The file being edited (nil for New / Duplicate → a fresh file).
    let editing: URL?
    /// Project preselected when opened from a project tab (drives default scope).
    let defaultProject: Project?

    @State private var draft: WorkflowDraftModel
    @State private var targetProject: Project?
    @State private var targetSpace: Space?
    @State private var saveError: String?

    private static let skillSuggestions = [
        "brainstorming", "writing-plans", "executing-plans",
        "systematic-debugging", "test-driven-development", "requesting-code-review",
    ]

    init(editing: URL?, defaultProject: Project?, initialDraft: WorkflowDraftModel) {
        self.editing = editing
        self.defaultProject = defaultProject
        _draft = State(initialValue: initialDraft)
    }

    private var errors: [WorkflowError] { WorkflowValidator.validate(draft.toDocument()) }
    private var nameValid: Bool { WorkflowWriter.isSafeName(draft.name) }
    private var scopeTargetReady: Bool {
        switch draft.scope {
        case .global:  return true
        case .project: return targetProject != nil
        case .space:   return targetSpace != nil
        }
    }
    private var canSave: Bool { nameValid && errors.isEmpty && scopeTargetReady }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.stroke)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    metadataSection
                    runParamsSection
                    nodesSection
                    if !nameValid && !draft.name.isEmpty {
                        errorLine("Name must be lowercase letters, digits, or hyphens.")
                    }
                    ForEach(errors.map(errorText), id: \.self) { errorLine($0) }
                }
                .padding(16)
            }
            Divider().overlay(Theme.stroke)
            footer
        }
        .frame(width: 640, height: 640)
        .background(Theme.bg)
        .onAppear(perform: seedTargets)
    }

    // MARK: Sections

    private var header: some View {
        HStack {
            Text(editing == nil ? "Create workflow" : "Edit workflow")
                .font(.headline)
            Spacer()
        }
        .padding(14).background(Theme.surface)
    }

    private var metadataSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Workflow")
            TextField("name (lowercase-hyphen)", text: $draft.name)
                .textFieldStyle(.roundedBorder)
                .disabled(editing != nil)   // name = filename identity; rename = new file
            TextField("description (optional)", text: $draft.descriptionText)
                .textFieldStyle(.roundedBorder)
            Picker("Scope", selection: $draft.scope) {
                Text("Project").tag(WorkflowScope.project)
                Text("Space").tag(WorkflowScope.space)
                Text("Global").tag(WorkflowScope.global)
            }
            .pickerStyle(.segmented)
            .disabled(editing != nil)       // scope is fixed once a file exists
            if draft.scope == .project {
                scopePicker(app.authoringProjects, selection: $targetProject,
                            label: { $0.name }, id: { $0.id })
            } else if draft.scope == .space {
                scopePicker(app.authoringSpaces, selection: $targetSpace,
                            label: { $0.name }, id: { $0.id })
            }
        }
    }

    private var runParamsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionTitle("Run parameters")
                Spacer()
                Button { draft.params.append(RunParamDraft()) } label: { Image(systemName: "plus") }
                    .buttonStyle(.helmSoft)
            }
            ForEach($draft.params) { $p in
                HStack(spacing: 6) {
                    TextField("name", text: $p.name).textFieldStyle(.roundedBorder).frame(width: 120)
                    TextField("prompt", text: $p.prompt).textFieldStyle(.roundedBorder)
                    Toggle("req", isOn: $p.required).toggleStyle(.checkbox)
                    Button { draft.params.removeAll { $0.id == p.id } } label: { Image(systemName: "trash") }
                        .buttonStyle(.helmSoft)
                }
            }
        }
    }

    private var nodesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionTitle("Nodes")
                Spacer()
                Button { draft.nodes.append(NodeDraft()) } label: { Image(systemName: "plus") }
                    .buttonStyle(.helmSoft)
            }
            ForEach($draft.nodes) { $node in
                nodeCard(node: $node)
            }
        }
    }

    private func nodeCard(node: Binding<NodeDraft>) -> some View {
        // Index is derived from the stable row id — binding-based ForEach gives no index.
        let index = draft.nodes.firstIndex { $0.id == node.wrappedValue.id } ?? 0
        let priorIDs = draft.nodes.prefix(index).map(\.nodeID).filter { !$0.isEmpty }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("node id", text: node.nodeID).textFieldStyle(.roundedBorder).frame(width: 150)
                Spacer()
                Button { move(node.wrappedValue.id, by: -1) } label: { Image(systemName: "arrow.up") }
                    .buttonStyle(.helmSoft).disabled(index == 0)
                Button { move(node.wrappedValue.id, by: 1) } label: { Image(systemName: "arrow.down") }
                    .buttonStyle(.helmSoft).disabled(index == draft.nodes.count - 1)
                Button { draft.nodes.removeAll { $0.id == node.wrappedValue.id } } label: { Image(systemName: "trash") }
                    .buttonStyle(.helmSoft)
            }
            HStack(spacing: 6) {
                skillField(node.skill)
                TextField("prompt", text: node.prompt, axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(1...4)
            }
            HStack(spacing: 12) {
                needsMenu(node: node, priorIDs: priorIDs)
                Picker("gate", selection: node.gate) {
                    Text("auto").tag(GateKind.auto)
                    Text("manual").tag(GateKind.manual)
                }.frame(width: 150)
            }
            outputsEditor(node: node)
            inputsEditor(node: node, index: index)
            advancedDisclosure(node: node)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous).stroke(Theme.stroke, lineWidth: 1))
    }

    private func skillField(_ skill: Binding<String>) -> some View {
        HStack(spacing: 4) {
            TextField("skill (optional)", text: skill).textFieldStyle(.roundedBorder).frame(width: 170)
            Menu {
                ForEach(Self.skillSuggestions, id: \.self) { s in
                    Button(s) { skill.wrappedValue = s }
                }
            } label: { Image(systemName: "chevron.down") }
            .menuStyle(.borderlessButton).frame(width: 18)
        }
    }

    private func needsMenu(node: Binding<NodeDraft>, priorIDs: [String]) -> some View {
        Menu {
            if priorIDs.isEmpty {
                Text("no earlier nodes").foregroundStyle(Theme.textTertiary)
            } else {
                ForEach(priorIDs, id: \.self) { pid in
                    Button {
                        if node.wrappedValue.needs.contains(pid) { node.wrappedValue.needs.remove(pid) }
                        else { node.wrappedValue.needs.insert(pid) }
                    } label: {
                        Label(pid, systemImage: node.wrappedValue.needs.contains(pid) ? "checkmark" : "")
                    }
                }
            }
        } label: {
            Text(node.wrappedValue.needs.isEmpty ? "needs: none"
                 : "needs: " + node.wrappedValue.needs.sorted().joined(separator: ", "))
                .font(.caption)
        }
        .menuStyle(.borderlessButton)
    }

    private func outputsEditor(node: Binding<NodeDraft>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Outputs").font(.caption2).foregroundStyle(Theme.textTertiary)
                Button { node.wrappedValue.outputs.append(OutputDraft()) } label: { Image(systemName: "plus") }
                    .buttonStyle(.helmSoft)
            }
            ForEach(node.outputs) { $o in
                HStack(spacing: 6) {
                    TextField("name", text: $o.name).textFieldStyle(.roundedBorder).frame(width: 120)
                    Text("=").foregroundStyle(Theme.textTertiary)
                    TextField("glob e.g. docs/**/*.md", text: $o.glob).textFieldStyle(.roundedBorder)
                    Button { node.wrappedValue.outputs.removeAll { $0.id == o.id } } label: { Image(systemName: "trash") }
                        .buttonStyle(.helmSoft)
                }
            }
        }
    }

    private func inputsEditor(node: Binding<NodeDraft>, index: Int) -> some View {
        // Inputs may bind to any output declared by an earlier node.
        let priorOutputs: [(node: String, output: String)] = draft.nodes.prefix(index).flatMap { n in
            n.outputs.filter { !$0.name.isEmpty }.map { (n.nodeID, $0.name) }
        }
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Inputs").font(.caption2).foregroundStyle(Theme.textTertiary)
                Button { node.wrappedValue.inputs.append(InputDraft()) } label: { Image(systemName: "plus") }
                    .buttonStyle(.helmSoft).disabled(priorOutputs.isEmpty)
            }
            ForEach(node.inputs) { $inp in
                HStack(spacing: 6) {
                    TextField("name", text: $inp.name).textFieldStyle(.roundedBorder).frame(width: 100)
                    Text("←").foregroundStyle(Theme.textTertiary)
                    Menu {
                        ForEach(priorOutputs.indices, id: \.self) { i in
                            let po = priorOutputs[i]
                            Button("\(po.node).\(po.output)") {
                                inp.fromNode.wrappedValue = po.node
                                inp.fromOutput.wrappedValue = po.output
                            }
                        }
                    } label: {
                        Text(inp.fromNode.wrappedValue.isEmpty ? "pick source"
                             : "\(inp.fromNode.wrappedValue).\(inp.fromOutput.wrappedValue)").font(.caption)
                    }
                    .menuStyle(.borderlessButton)
                    Button { node.wrappedValue.inputs.removeAll { $0.id == inp.id } } label: { Image(systemName: "trash") }
                        .buttonStyle(.helmSoft)
                }
            }
        }
    }

    private func advancedDisclosure(node: Binding<NodeDraft>) -> some View {
        DisclosureGroup(isExpanded: node.showAdvanced) {
            HStack(spacing: 8) {
                TextField("model (inherit)", text: node.model).textFieldStyle(.roundedBorder).frame(width: 140)
                Picker("effort", selection: node.effort) {
                    Text("inherit").tag(Effort?.none)
                    ForEach([Effort.low, .medium, .high, .xhigh, .max], id: \.self) { e in
                        Text(e.rawValue).tag(Effort?.some(e))
                    }
                }.frame(width: 150)
                Picker("perm", selection: node.permission) {
                    Text("inherit").tag(WorkflowPermissionMode?.none)
                    ForEach([WorkflowPermissionMode.default, .acceptEdits, .plan, .bypassPermissions], id: \.self) { p in
                        Text(p.rawValue).tag(WorkflowPermissionMode?.some(p))
                    }
                }.frame(width: 170)
            }
            .padding(.top, 4)
        } label: {
            Text("Advanced").font(.caption).foregroundStyle(Theme.textSecondary)
        }
    }

    private var footer: some View {
        HStack {
            if let saveError { Text(saveError).font(.caption).foregroundStyle(Theme.warn) }
            Spacer()
            Button("Cancel") { dismiss() }.buttonStyle(.helmSoft)
            Button("Save") { save() }.buttonStyle(.helmPrimary).disabled(!canSave)
        }
        .padding(14).background(Theme.surface)
    }

    // MARK: Helpers

    private func seedTargets() {
        targetProject = defaultProject ?? app.authoringProjects.first
        targetSpace = app.authoringSpaces.first { $0.projects.contains { $0.id == defaultProject?.id } }
            ?? app.authoringSpaces.first
    }

    private func move(_ id: UUID, by delta: Int) {
        guard let i = draft.nodes.firstIndex(where: { $0.id == id }) else { return }
        let j = i + delta
        guard draft.nodes.indices.contains(j) else { return }
        draft.nodes.swapAt(i, j)
    }

    private func save() {
        saveError = nil
        do {
            _ = try app.saveWorkflow(draft.toDocument(),
                                     scope: draft.scope,
                                     project: draft.scope == .project ? targetProject : nil,
                                     spaceID: draft.scope == .space ? targetSpace?.id : nil,
                                     overwriting: editing)
            dismiss()
        } catch let e as WorkflowWriter.WriteError {
            saveError = message(for: e)
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func message(for e: WorkflowWriter.WriteError) -> String {
        switch e {
        case .invalidName(let n):        return "'\(n)' is not a valid name."
        case .nameExists(let n, let s):  return "A workflow named '\(n)' already exists in \(s.rawValue)."
        case .isBuiltIn(let n):          return "'\(n)' is a built-in; duplicate it into another scope."
        case .invalidDocument(let m):    return m
        case .roundTripMismatch:         return "Internal error serializing the workflow."
        case .scopeUnavailable(let s):   return "No target for \(s.rawValue) scope."
        }
    }

    private func errorText(_ e: WorkflowError) -> String {
        switch e { case .parse(let m), .validation(let m): return m }
    }

    private func sectionTitle(_ t: String) -> some View {
        Text(t.uppercased()).font(.caption2).tracking(0.6).foregroundStyle(Theme.textTertiary)
    }
    private func errorLine(_ t: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warn)
            Text(t).font(.caption).foregroundStyle(Theme.warn)
        }
    }

    @ViewBuilder
    private func scopePicker<T: Identifiable, ID: Hashable>(
        _ items: [T], selection: Binding<T?>, label: @escaping (T) -> String, id: @escaping (T) -> ID
    ) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                ForEach(items) { item in
                    let isSel = selection.wrappedValue.map { id($0) == id(item) } ?? false
                    Text(label(item)).font(.caption)
                        .padding(.horizontal, 11).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous).fill(Theme.surface))
                        .overlay(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
                            .stroke(isSel ? Theme.accent : Theme.stroke, lineWidth: isSel ? 2 : 1))
                        .onTapGesture { selection.wrappedValue = item }
                }
            }
        }
    }
}
```

- [ ] **Step 2: Build to verify it compiles**

Run: `swift build`
Expected: builds with no errors. If `Effort` or `WorkflowPermissionMode` need `Hashable` for `ForEach(id:)`/`.tag`, they are `String`-raw `Codable` enums; add `Hashable` to their declarations in `WorkflowModels.swift` if the compiler asks (they conform implicitly via `String` raw value, so this is usually unnecessary).

- [ ] **Step 3: Manual smoke check (build the app)**

Run: `./scripts/bundle.sh release && open Helm.app`
Expected: app launches. (Full authoring is exercised after Task 7 wires the entry points; this step just confirms the sheet compiles into the bundle.)

- [ ] **Step 4: Commit**

```bash
git add Sources/Helm/Views/Workflow/WorkflowBuilderSheet.swift
git commit -m "feat(workflow-ui): structured node-builder sheet"
```

---

## Task 7: `WorkflowLibrarySheet` + toolbar/empty-state wiring

**Files:**
- Create: `Sources/Helm/Views/Workflow/WorkflowLibrarySheet.swift`
- Modify: `Sources/Helm/Views/Workflow/WorkflowsTabView.swift`
- Modify: `Sources/Helm/Views/Workflow/WorkflowsMissionControlView.swift`

- [ ] **Step 1: Create the library sheet**

Create `Sources/Helm/Views/Workflow/WorkflowLibrarySheet.swift`:

```swift
import SwiftUI
import HelmCore

/// Manage workflow *definitions*: list by scope, create / edit / duplicate / delete.
/// Built-ins are Duplicate-only. Separate from the runs list.
struct WorkflowLibrarySheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss

    let locations: [WorkflowLocation]
    /// Project context (drives the builder's default scope). nil = mission control.
    let project: Project?

    @State private var builder: BuilderRequest?
    @State private var pendingDelete: WorkflowLocation?

    /// Identifies which builder configuration to present.
    struct BuilderRequest: Identifiable {
        let id = UUID()
        let editing: URL?
        let draft: WorkflowDraftModel
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Workflows").font(.headline)
                Spacer()
                Button { newWorkflow() } label: { Label("New workflow", systemImage: "plus") }
                    .buttonStyle(.helmPrimary)
            }
            .padding(14).background(Theme.surface)
            Divider().overlay(Theme.stroke)

            if locations.isEmpty {
                WorkflowEmptyState("No workflows yet",
                                   message: "Create one to orchestrate multi-session work.",
                                   actionTitle: "New workflow", action: { newWorkflow() })
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(locations, id: \.url) { row($0) }
                    }.padding(14)
                }
            }
            Divider().overlay(Theme.stroke)
            HStack { Spacer(); Button("Done") { dismiss() }.buttonStyle(.helmSoft) }
                .padding(14).background(Theme.surface)
        }
        .frame(width: 560, height: 520)
        .background(Theme.bg)
        .sheet(item: $builder) { req in
            WorkflowBuilderSheet(editing: req.editing, defaultProject: project, initialDraft: req.draft)
        }
        .alert("Delete workflow?",
               isPresented: Binding(get: { pendingDelete != nil },
                                    set: { if !$0 { pendingDelete = nil } }),
               presenting: pendingDelete) { loc in
            Button("Delete", role: .destructive) { performDelete(loc) }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: { loc in Text("Remove '\(loc.name)' (\(loc.scope.rawValue)). This cannot be undone.") }
    }

    private func row(_ loc: WorkflowLocation) -> some View {
        let builtIn = app.isBuiltIn(loc)
        return HStack(spacing: 10) {
            Image(systemName: "sparkles").foregroundStyle(Theme.accent)
            Text(loc.name).font(.callout.weight(.medium)).foregroundStyle(Theme.textPrimary)
            Text(loc.scope.rawValue).font(.caption2).pill(scopeColor(loc.scope))
            if builtIn { Text("built-in").font(.caption2).pill(Theme.textTertiary) }
            Spacer()
            Button("Duplicate") { duplicate(loc) }.buttonStyle(.helmSoft)
            if !builtIn {
                Button("Edit") { edit(loc) }.buttonStyle(.helmSoft)
                Button("Delete") { pendingDelete = loc }.buttonStyle(.helmSoft)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous).stroke(Theme.stroke, lineWidth: 1))
    }

    // MARK: Actions

    private func newWorkflow() {
        builder = BuilderRequest(editing: nil,
                                 draft: .blank(scope: project != nil ? .project : .global))
    }

    private func edit(_ loc: WorkflowLocation) {
        guard let doc = app.loadWorkflowDocument(loc) else { return }
        builder = BuilderRequest(editing: loc.url,
                                 draft: .from(doc, name: loc.name, scope: loc.scope))
    }

    private func duplicate(_ loc: WorkflowLocation) {
        guard let doc = app.loadWorkflowDocument(loc) else { return }
        // A copy is a brand-new file (editing: nil), pre-named to avoid colliding
        // with the source, scoped to the current project when we have one.
        let d = WorkflowDraftModel.from(doc, name: loc.name + "-copy",
                                        scope: project != nil ? .project : loc.scope)
        builder = BuilderRequest(editing: nil, draft: d)
    }

    private func performDelete(_ loc: WorkflowLocation) {
        try? app.deleteWorkflow(at: loc.url)
        pendingDelete = nil
    }

    private func scopeColor(_ s: WorkflowScope) -> Color {
        switch s { case .global: Theme.accent; case .space: Theme.warn; case .project: Theme.running }
    }
}
```

- [ ] **Step 2: Wire the toolbar menu + empty-state link in the project tab**

In `Sources/Helm/Views/Workflow/WorkflowsTabView.swift`:

Add a state var next to `@State private var showLaunch = false`:

```swift
    @State private var showLibrary = false
```

Replace the `.toolbar { ... }` block with a menu:

```swift
        .toolbar {
            ToolbarItem {
                Menu {
                    Button { showLaunch = true } label: { Label("New run", systemImage: "play") }
                    Button { showLibrary = true } label: { Label("Manage workflows…", systemImage: "square.and.pencil") }
                } label: { Label("Workflows", systemImage: "plus") }
            }
        }
```

Add a second sheet after the existing `.sheet(isPresented: $showLaunch)`:

```swift
        .sheet(isPresented: $showLibrary) {
            WorkflowLibrarySheet(locations: app.availableWorkflows(forProject: project), project: project)
        }
```

In the runs empty state, add a secondary "create" affordance below the existing `WorkflowEmptyState(...)` in `runList` — wrap the existing empty state:

```swift
        if runs.isEmpty {
            VStack(spacing: 8) {
                WorkflowEmptyState(
                    "No runs in this project",
                    message: "Run a workflow here to orchestrate multi-session work.",
                    actionTitle: "New run", action: { showLaunch = true }
                )
                Button("or create a workflow") { showLibrary = true }
                    .buttonStyle(.helmSoft)
            }
            .background(Theme.sidebar)
        } else {
```

- [ ] **Step 3: Wire the same into mission control**

In `Sources/Helm/Views/Workflow/WorkflowsMissionControlView.swift`, apply the identical changes:

Add:
```swift
    @State private var showLibrary = false
```

Replace `.toolbar { ... }` with:
```swift
        .toolbar {
            ToolbarItem {
                Menu {
                    Button { showLaunch = true } label: { Label("New run", systemImage: "play") }
                    Button { showLibrary = true } label: { Label("Manage workflows…", systemImage: "square.and.pencil") }
                } label: { Label("Workflows", systemImage: "plus") }
            }
        }
```

Add after the `showLaunch` sheet:
```swift
        .sheet(isPresented: $showLibrary) {
            WorkflowLibrarySheet(locations: app.availableWorkflowsForMissionControl(), project: nil)
        }
```

And the empty-state link, wrapping the existing `WorkflowEmptyState` in `runList`:
```swift
        if runs.isEmpty {
            VStack(spacing: 8) {
                WorkflowEmptyState(
                    "No workflow runs yet",
                    message: "Chain Claude sessions into a repeatable pipeline.",
                    actionTitle: "New run", action: { showLaunch = true }
                )
                Button("or create a workflow") { showLibrary = true }
                    .buttonStyle(.helmSoft)
            }
            .background(Theme.sidebar)
        } else {
```

- [ ] **Step 4: Build**

Run: `swift build`
Expected: builds with no errors.

- [ ] **Step 5: Commit**

```bash
git add Sources/Helm/Views/Workflow/WorkflowLibrarySheet.swift Sources/Helm/Views/Workflow/WorkflowsTabView.swift Sources/Helm/Views/Workflow/WorkflowsMissionControlView.swift
git commit -m "feat(workflow-ui): manage-workflows library sheet + toolbar/empty-state entry points"
```

---

## Task 8: Completion-sentinel — a per-node UUID marks step end

> **Supersedes the original expected-output version of this task.** Execution-engine change (not authoring UI). Authored `outputs` remain, but a **model-emitted sentinel UUID** — not a file — marks when a step is done.

**Motivation / bug:** Claude's Stop hook fires at the end of *every* turn, so the current engine (`complete`/`fail`) kills a node the instant it stops without its declared outputs. Instead, amend each node's prompt with a unique completion **UUID** and instruct the model to end its final message with exactly `Task completed, uuid: <uuid>`. The host watches the session transcript on each Stop hook; the step is done only when that sentinel appears. Declared `outputs` are still resolved **best-effort** for `{{binding}}` hand-off, but they no longer gate completion or fail the run.

**Architecture:**
- **Engine (pure):** generates the token, injects it into the prompt, exposes it on `NodeLaunch`/`NodeRun`, and completes on a host-confirmed `.sessionCompleted` event (renamed from `.sessionStopped`).
- **Host (`WorkflowManager`):** on the Stop hook, a `CompletionProbe` seam decides whether the sentinel is present; only a match feeds `.sessionCompleted` to the engine. The real probe substring-scans `<transcriptDir>/<sessionID>.jsonl` — the sentinel line the model prints appears verbatim there.

**Decisions baked in (flag if you disagree before this task runs):**
1. The sentinel — not the output file — is the completion signal; a missing declared output is no longer a failure (`ArtifactStore.resolveAvailableOutputs` binds what exists).
2. `EngineEvent.sessionStopped` → `.sessionCompleted`; the engine only ever hears confirmed completions, the manager filters via the probe.
3. The completion instruction text is exactly: `When this task is fully complete, end your final message with exactly this line and nothing after it:\nTask completed, uuid: <token>`.

---

### Part A — models + engine (pure, TDD)

**Files:** `Sources/HelmCore/Workflow/SessionLauncher.swift`, `WorkflowRun.swift`, `ArtifactStore.swift`, `WorkflowEngine.swift`; test `Tests/HelmCoreTests/Workflow/WorkflowEngineTests.swift`.

- [ ] **Step A1 — carry the token on the launch + node, rename the event.**

In `SessionLauncher.swift`: add `public var completionToken: String` to `NodeLaunch` (as the last stored property + init param), and rename the event `case sessionStopped(sessionID: String)` → `case sessionCompleted(sessionID: String)`.

In `WorkflowRun.swift`: add `public var completionToken: String?` to `NodeRun` (default `nil`, include in the memberwise init and its argument list).

- [ ] **Step A2 — best-effort output resolution.**

In `ArtifactStore.swift`, add (reusing the existing private `filesMatching`/`modificationDate`):

```swift
    /// Like ``resolveOutputs`` but never throws: returns only the outputs that
    /// currently have a match. Used once a step is confirmed complete by its sentinel,
    /// where a missing declared output is not fatal — just an unbound artifact.
    public func resolveAvailableOutputs(_ outputs: [String: String], since: Date) -> [String: String] {
        var result: [String: String] = [:]
        for (name, glob) in outputs {
            let newest = filesMatching(glob: glob)
                .compactMap { url -> (URL, Date)? in
                    guard let d = modificationDate(url), d >= since.addingTimeInterval(-0.001) else { return nil }
                    return (url, d)
                }
                .sorted { $0.1 > $1.1 }.first?.0
            if let newest { result[name] = newest.path }
        }
        return result
    }
```

- [ ] **Step A3 — engine: token factory, prompt injection, completion.**

In `WorkflowEngine.swift`:
- Add a stored `private let completionToken: () -> String` and an init parameter `completionTokenFactory: @escaping () -> String = { UUID().uuidString }` (store it into `completionToken`).
- In `launchEffect(for:)`: generate `let token = completionToken()`, set `$0.completionToken = token` in the `run.update` block, pass `completionToken: token` to `NodeLaunch(...)`, and call `buildPrompt(for: def, completionToken: token)`.
- Change `buildPrompt(for:)` to `buildPrompt(for def: NodeDef, completionToken: String)` and, just before `return prompt`, append:

```swift
        prompt += "\n\nWhen this task is fully complete, end your final message with " +
                  "exactly this line and nothing after it:\nTask completed, uuid: \(completionToken)"
```

- Replace the `.sessionStopped` case in `handle(_:)`:

```swift
        case .sessionCompleted(let sessionID):
            guard let nodeID = sessionToNode[sessionID] else { return [] }
            // Ignore completions for a node no longer running (gate-approved, cancelled,
            // or a duplicate confirmation).
            guard run.nodeRun(id: nodeID)?.status == .running else { return [] }
            sessionToNode[sessionID] = nil
            return onCompleted(nodeID: nodeID)
```

- Replace the entire `// MARK: - Completion` section (`complete` + `fail`) with:

```swift
    // MARK: - Completion

    /// The host confirmed the node's completion sentinel appeared in its transcript.
    /// Bind whatever declared outputs exist (best-effort — a missing output is no longer
    /// a failure now that the sentinel, not the file, marks the end), then gate/advance.
    private func onCompleted(nodeID: String) -> [EngineEffect] {
        guard let def = node(nodeID) else { return [] }
        let started = run.nodeRun(id: nodeID)?.startedAt ?? run.startedAt
        run.update(nodeID) { $0.artifacts = artifacts.resolveAvailableOutputs(def.outputs, since: started) }
        if def.gate == .manual {
            run.update(nodeID) { $0.status = .awaitingGate }
            run.status = .paused
            return [.awaitGate(nodeID: nodeID)]
        }
        run.update(nodeID) { $0.status = .succeeded; $0.endedAt = Date() }
        return advance()
    }
```

(The `fail` method is now unreferenced — delete it. `advance()`'s scheduler-cycle path and the inline gate-rejection failure set `run.status = .failed` themselves.)

- [ ] **Step A4 — engine tests (TDD).**

In `WorkflowEngineTests.swift`: rename every `.sessionStopped(` to `.sessionCompleted(` (in the `drain` helper and all tests — `drain` now drives confirmed completions). **Delete** `testMissingOutputFailsRunUnderHaltPolicy` and add:

```swift
    func testCompletionBindsAvailableOutputsAndDoesNotFailOnMissing() {
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = [:]   // spec produces no file this run
        let engine = WorkflowEngine(document: doc(specGate: .auto), runID: UUID(),
                                    projectRoot: root, inputs: ["feature": "x"])
        let start = engine.start()
        let specLaunch = start.compactMap { if case .launch(let l) = $0 { l } else { nil } }.first!
        launcher.record(specLaunch)
        // Host confirmed the sentinel -> the step ends and succeeds even with no output file.
        let after = engine.handle(.sessionCompleted(sessionID: specLaunch.sessionID))
        XCTAssertEqual(engine.run.nodeRun(id: "spec")?.status, .succeeded)
        XCTAssertTrue(after.contains { if case .launch(let l) = $0 { l.nodeID == "plan" } else { false } })
    }

    func testLaunchPromptCarriesCompletionSentinel() {
        let engine = WorkflowEngine(document: doc(specGate: .auto), runID: UUID(),
                                    projectRoot: root, inputs: ["feature": "x"],
                                    completionTokenFactory: { "TOKEN-123" })
        let specLaunch = engine.start().compactMap { if case .launch(let l) = $0 { l } else { nil } }.first!
        XCTAssertEqual(specLaunch.completionToken, "TOKEN-123")
        XCTAssertTrue(specLaunch.prompt.contains("Task completed, uuid: TOKEN-123"))
        XCTAssertEqual(engine.run.nodeRun(id: "spec")?.completionToken, "TOKEN-123")
    }
```

Run `swift test --filter WorkflowEngineTests` → PASS. Commit Part A:
```bash
git add Sources/HelmCore/Workflow/{SessionLauncher,WorkflowRun,ArtifactStore,WorkflowEngine}.swift Tests/HelmCoreTests/Workflow/WorkflowEngineTests.swift
git commit -m "feat(workflow): per-node completion sentinel + best-effort outputs (engine)"
```

---

### Part B — host detection (`WorkflowManager` + probe, TDD)

**Files:** new `Sources/HelmCore/Workflow/CompletionProbe.swift`; modify `WorkflowManager.swift`; tests `Tests/HelmCoreTests/Workflow/WorkflowManagerTests.swift`, `WorkflowGoldenRunTests.swift`.

- [ ] **Step B1 — the probe seam + real implementation.**

Create `Sources/HelmCore/Workflow/CompletionProbe.swift`:

```swift
import Foundation

/// Decides whether a node's session has emitted its completion sentinel. A seam so
/// ``WorkflowManager`` stays testable without real transcript files.
public protocol CompletionProbe: Sendable {
    func sawCompletion(sessionID: String, token: String, projectRoot: URL) -> Bool
}

/// Real probe: the sentinel line the model was asked to print (`Task completed,
/// uuid: <token>`) appears verbatim in the session's JSONL transcript, so a
/// substring scan of that file suffices.
public struct TranscriptCompletionProbe: CompletionProbe {
    public init() {}
    public func sawCompletion(sessionID: String, token: String, projectRoot: URL) -> Bool {
        let file = TranscriptPath.transcriptDirectory(forProjectPath: projectRoot.path)
            .appendingPathComponent("\(sessionID).jsonl")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return false }
        return text.contains("Task completed, uuid: \(token)")
    }
}
```

- [ ] **Step B2 — manager: probe injection + per-session metadata + filtered Stop.**

In `WorkflowManager.swift`:
- Add `private let probe: CompletionProbe` and init param `probe: CompletionProbe = TranscriptCompletionProbe()`.
- Replace `private var sessionToRun: [String: UUID] = [:]` with a small metadata map:

```swift
    private struct SessionInfo { let runID: UUID; let token: String; let projectRoot: URL }
    private var sessionInfo: [String: SessionInfo] = [:]
```

- In `interpret`'s `.launch` case, record it:

```swift
            case .launch(let nodeLaunch):
                sessionInfo[nodeLaunch.sessionID] = SessionInfo(
                    runID: runID, token: nodeLaunch.completionToken,
                    projectRoot: URL(fileURLWithPath: nodeLaunch.workingDirectory))
                launcher.launch(nodeLaunch)
```

- Replace `sessionStopped(sessionID:)`:

```swift
    /// The Stop hook fired for `sessionID`. A Stop fires every turn, so advance the run
    /// only once the model has emitted its completion sentinel into the transcript.
    public func sessionStopped(sessionID: String) {
        guard let info = sessionInfo[sessionID], let engine = engines[info.runID] else { return }
        guard probe.sawCompletion(sessionID: sessionID, token: info.token, projectRoot: info.projectRoot)
        else { return }   // just a turn boundary — keep waiting
        interpret(engine.handle(.sessionCompleted(sessionID: sessionID)), runID: info.runID)
    }
```

(No `AppState` change needed: the default `probe` is the real `TranscriptCompletionProbe`, and the hook path still calls `workflows.sessionStopped(sessionID:)`.)

- [ ] **Step B3 — manager tests (TDD).**

Add a controllable fake probe to `WorkflowManagerTests.swift`:

```swift
    private final class FakeCompletionProbe: CompletionProbe {
        var completed = Set<String>()   // sessionIDs whose sentinel is "present"
        func sawCompletion(sessionID: String, token: String, projectRoot: URL) -> Bool {
            completed.contains(sessionID)
        }
    }
```

Existing tests that drive completion (`testFullRunSucceeds…`, `testManualGatePausesUntilApproved`, `testCancel…`) must construct the manager with a fake probe and mark sessions complete before each `sessionStopped`. Update `drainStops` to mark-then-stop:

```swift
    private func drainStops(_ manager: WorkflowManager, _ launcher: FakeSessionLauncher,
                            _ probe: FakeCompletionProbe) {
        var stopped = Set<String>()
        while true {
            guard let next = launcher.launches.map(\.sessionID).first(where: { !stopped.contains($0) })
            else { break }
            stopped.insert(next)
            probe.completed.insert(next)                 // sentinel present
            manager.sessionStopped(sessionID: next)
        }
    }
```

Thread a `FakeCompletionProbe` through each manager construction (`WorkflowManager(launcher: launcher, probe: probe)`) and pass it to `drainStops`. **Replace** `testMissingOutputFailsRunAndBlocksDependents` with:

```swift
    func testStopWithoutSentinelWaits_thenCompletesWhenSentinelAppears() throws {
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = ["spec": ["spec.md"], "plan": ["plan.md"]]
        let probe = FakeCompletionProbe()
        let manager = WorkflowManager(launcher: launcher, probe: probe)
        let runID = manager.startRun(document: doc(), projectRoot: root, inputs: ["feature": "x"])
        let specSession = launcher.launches[0].sessionID

        // A Stop with no sentinel is just a turn boundary — spec stays running, no plan.
        manager.sessionStopped(sessionID: specSession)
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "spec")?.status, .running)
        XCTAssertFalse(launcher.launches.contains { $0.nodeID == "plan" })

        // Sentinel appears; the next Stop completes spec and launches plan.
        probe.completed.insert(specSession)
        manager.sessionStopped(sessionID: specSession)
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "spec")?.status, .succeeded)
        XCTAssertTrue(launcher.launches.contains { $0.nodeID == "plan" })
    }
```

- [ ] **Step B4 — golden e2e: inject an always-complete probe.**

The stub in `WorkflowGoldenRunTests.swift` is a one-shot binary (writes its file, exits) and produces no `~/.claude` transcript, so the real probe can't see a sentinel. Add a tiny test probe and inject it — a Stop for the one-shot stub *is* its completion:

```swift
    private struct AlwaysCompleteProbe: CompletionProbe {
        func sawCompletion(sessionID: String, token: String, projectRoot: URL) -> Bool { true }
    }
```

Change the manager construction to `WorkflowManager(launcher: launcher, probe: AlwaysCompleteProbe())`. The rest of the test is unchanged: the stub writes `out/spec.md`/`out/plan.md`, `resolveAvailableOutputs` binds them, and the run reaches `.succeeded` with the artifacts persisted.

- [ ] **Step B5 — full suite + commit.**

Run: `swift test`
Expected: PASS, zero failures (engine, manager, golden, and all authoring tests).

```bash
git add Sources/HelmCore/Workflow/CompletionProbe.swift Sources/HelmCore/Workflow/WorkflowManager.swift Tests/HelmCoreTests/Workflow/WorkflowManagerTests.swift Tests/HelmCoreTests/Workflow/WorkflowGoldenRunTests.swift
git commit -m "feat(workflow): host detects completion sentinel in the transcript before advancing"
```

---

## Task 9: Full-suite regression + manual verification

**Files:** none (verification only)

- [ ] **Step 1: Run the entire test suite**

Run: `swift test`
Expected: PASS — the pre-existing suite (159 tests) plus the new `WorkflowValidatorTests`, `WorkflowSerializationTests`, `WorkflowWriterTests`. Zero failures.

- [ ] **Step 2: Build and install the app**

Run: `./scripts/install.sh` (or `./scripts/bundle.sh release && open Helm.app`)
Expected: app builds and launches.

- [ ] **Step 3: Manual verification checklist**

Perform each and confirm:

- [ ] Open a project's **Workflows** tab → toolbar `+` shows **New run** and **Manage workflows…**.
- [ ] **Manage workflows…** → the built-in `new-feature` shows a `Duplicate` action and a "built-in" tag (no Edit/Delete).
- [ ] **New workflow** → author a 2-node workflow: node `spec` (prompt only, one output `spec = docs/**/*.md`, gate manual) and node `plan` (needs `spec`, one input `spec ← spec.spec`). Save to **project** scope. Confirm no validation errors and Save enables only when both nodes are valid.
- [ ] The saved workflow appears in the **New run** launch sheet and starts a run.
- [ ] **Edit** the custom workflow → change a prompt → Save → reopen to confirm the change persisted; the name/scope fields are disabled during edit.
- [ ] **Duplicate** the built-in `new-feature` into project scope (name `new-feature`), then confirm it wins over the global built-in in the launch sheet (project ▸ space ▸ global precedence).
- [ ] **Delete** a custom workflow → confirm dialog → it disappears from the list and the launch sheet; any existing runs are unaffected.
- [ ] Try saving a name with spaces/uppercase → Save stays disabled with the "lowercase letters, digits, or hyphens" hint.
- [ ] Repeat **Manage workflows…** from top-level **mission control** (project-scoped rows won't appear there by design; global/space do).
- [ ] **Edit routing (T6 review #1):** edit a custom workflow and Save → confirm it updates the *original* file, not a duplicate written to a different project/space.
- [ ] **Node delete/reorder (T6 review #2):** delete the first / middle / last node and reorder nodes without a crash.
- [ ] **Dangling refs (T6 review #5):** rename or delete an upstream node that a later node `needs`/binds to → confirm the downstream validation message is understandable and Save is correctly disabled.
- [ ] **Duplicate names (T6 review #3/#6):** two identically-named outputs, and two empty-id nodes, read/behave sensibly (no crash; validation guides the fix).
- [ ] **Empty-target edge (T6 review #9):** switching scope to Space with zero spaces (or Project with zero projects) leaves Save disabled without a dead-end crash.

- [ ] **Step 4: Update the project memory**

Update `helm-workflow-engine.md` memory: the "no in-app authoring / scope assignment" gap (item (a)) is now closed by a `WorkflowWriter` + `WorkflowValidator` + builder/library sheets.

- [ ] **Step 5: Finish the branch**

Use superpowers:finishing-a-development-branch to merge/PR `feat/workflow-authoring`.

---

## Self-Review

**Spec coverage:**
- Structured node builder (full depth: run params, recipe, needs, gate, inputs/outputs, advanced) → Tasks 5, 6. ✓
- Create / Edit / Delete + Duplicate built-ins → Task 7 (library) + Task 3 (writer guards). ✓
- Scope-aware writer (project/space/global), safe slug, collision, built-in protection, delete, atomic → Task 3. ✓
- Extract `WorkflowValidator`, parser delegates → Task 1. ✓
- `Codable` models + round-trip-verified YAML → Task 2. ✓
- Shared validator drives live form errors → Task 6 (`errors` computed via `WorkflowValidator`). ✓
- Entry points: toolbar menu on both surfaces + empty-state affordance → Task 7. ✓
- Editable skill combo box → Task 6 (`skillField`). ✓
- `needs` earlier-nodes-only; inputs bound via pickers → Task 6 (`needsMenu`, `inputsEditor`). ✓
- Completion sentinel (per-node UUID emitted by the model) marks the end of a workflow step; host detects it in the transcript (execution fix) → Task 8. ✓
- Testing: validator table, serialization round-trip, writer FS tests, engine sentinel + prompt tests, manager probe-filtered Stop test, golden e2e, full-suite regression, manual checklist → Tasks 1-3, 8, 9. ✓

**Placeholder scan:** No TBD/TODO; every code step shows complete code and an exact command with expected output.

**Type consistency:** `WorkflowWriter.WriteError` cases (`invalidName`, `nameExists`, `isBuiltIn`, `invalidDocument`, `roundTripMismatch`, `scopeUnavailable`) are used identically in the writer, its tests, and the builder's `message(for:)`. `WorkflowDraftModel.toDocument()/from(_:)` field names match `NodeDraft`/`RunParamDraft`/`OutputDraft`/`InputDraft`. `WorkflowValidator.validate` returns `[WorkflowError]` and is consumed as such in the parser, writer, and builder. `WorkflowYAML.encode` signature matches its uses.
