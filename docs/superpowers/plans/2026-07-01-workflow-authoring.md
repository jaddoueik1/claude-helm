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

## Task 8: Expected-output-gated step completion (execution bug fix)

> **Added after the initial plan.** This is an **execution-engine** fix (not authoring UI). It pairs with the authoring work: authoring lets a user *declare* a node's expected `outputs`; this makes that declared output actually *mark the end of the step* at runtime.

**Bug:** `WorkflowEngine.complete(nodeID:)` resolves a node's declared `outputs` the instant the Stop hook fires and, if any are missing, calls `fail(...)` → the node and the whole run go `.failed`. But Claude's **Stop hook fires at the end of every turn**, not only when the node's work is done. So a node whose expected output isn't produced in its very first turn dies prematurely — and `sessionStopped` also clears `sessionToNode[sessionID]`, discarding the mapping so *later* Stops (after the output finally appears) are ignored.

**Fix:** The **expected output presence** marks the end of a step. On a Stop for a running node, resolve its declared outputs; if they aren't all present yet, treat the Stop as an intermediate turn boundary — keep the node `.running` (and its session mapping) and wait for a later Stop. Only when the outputs are present does the step end (succeed, or pause at a manual gate). A node with **no** declared outputs has nothing to wait for, so its first Stop still ends it (unchanged).

**Design note / non-goal:** With this change, a node whose output *never* appears waits indefinitely rather than failing — the escape hatches are the manual gate, run cancel, and a future per-node `timeout` (Phase 2). Reintroducing a bounded "give up after N turns / timeout" failure is explicitly out of scope for this task and tracked with the known "stranded run" issue.

**Files:**
- Modify: `Sources/HelmCore/Workflow/WorkflowEngine.swift` (the `.sessionStopped` case in `handle(_:)`; replace `complete(nodeID:)` and `fail(nodeID:reason:)` with `onStop(nodeID:sessionID:)`)
- Test: `Tests/HelmCoreTests/Workflow/WorkflowEngineTests.swift` (replace `testMissingOutputFailsRunUnderHaltPolicy`; add two turn-boundary tests)

- [ ] **Step 1: Update the tests (TDD — these fail against current code)**

In `Tests/HelmCoreTests/Workflow/WorkflowEngineTests.swift`, **delete** `testMissingOutputFailsRunUnderHaltPolicy` (its "missing output → fail" assertion is exactly the behavior we're removing) and add:

```swift
    func testStopWithoutExpectedOutputKeepsNodeRunning() {
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = [:]   // spec's session writes nothing this turn
        let engine = WorkflowEngine(
            document: doc(specGate: .auto), runID: UUID(), projectRoot: root,
            inputs: ["feature": "x"])
        let start = engine.start()
        let specLaunch = start.compactMap { if case .launch(let l) = $0 { l } else { nil } }.first!
        launcher.record(specLaunch)
        // Claude's Stop hook fires at the end of a turn, but the expected output isn't
        // there yet — so the step has NOT ended: the node stays running, nothing fails.
        let afterStop = engine.handle(.sessionStopped(sessionID: specLaunch.sessionID))
        XCTAssertTrue(afterStop.isEmpty)
        XCTAssertEqual(engine.run.status, .running)
        XCTAssertEqual(engine.run.nodeRun(id: "spec")?.status, .running)
        XCTAssertFalse(launcher.launches.contains { $0.nodeID == "plan" })
    }

    func testNodeCompletesOnceExpectedOutputAppears() {
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = [:]   // first turn: no output
        let engine = WorkflowEngine(
            document: doc(specGate: .auto), runID: UUID(), projectRoot: root,
            inputs: ["feature": "x"])
        let start = engine.start()
        let specLaunch = start.compactMap { if case .launch(let l) = $0 { l } else { nil } }.first!
        launcher.record(specLaunch)
        // First stop: no output yet -> still running (mapping preserved).
        XCTAssertTrue(engine.handle(.sessionStopped(sessionID: specLaunch.sessionID)).isEmpty)
        XCTAssertEqual(engine.run.nodeRun(id: "spec")?.status, .running)
        // The session eventually writes the expected output, then stops again.
        try? Data("done".utf8).write(to: root.appendingPathComponent("spec.md"))
        launcher.artifactsToWrite = ["plan": ["plan.md"]]
        let afterSecondStop = engine.handle(.sessionStopped(sessionID: specLaunch.sessionID))
        // spec now succeeds (output present) and plan launches.
        XCTAssertEqual(engine.run.nodeRun(id: "spec")?.status, .succeeded)
        XCTAssertTrue(afterSecondStop.contains { if case .launch(let l) = $0 { l.nodeID == "plan" } else { false } })
    }
```

- [ ] **Step 2: Run to verify the new tests fail**

Run: `swift test --filter WorkflowEngineTests`
Expected: `testStopWithoutExpectedOutputKeepsNodeRunning` FAILS (current code fails the node/run on the empty-output Stop) and `testNodeCompletesOnceExpectedOutputAppears` FAILS (current code discards the session→node mapping on the first Stop, so the second Stop is ignored).

- [ ] **Step 3: Implement the fix in `WorkflowEngine.swift`**

Replace the `.sessionStopped` case in `handle(_:)` with:

```swift
        case .sessionStopped(let sessionID):
            guard let nodeID = sessionToNode[sessionID] else { return [] }
            // Ignore stops for a node no longer running (gate-approved, cancelled, or a
            // duplicate/out-of-order Stop hook — real Stop hooks can fire more than once).
            guard run.nodeRun(id: nodeID)?.status == .running else { return [] }
            return onStop(nodeID: nodeID, sessionID: sessionID)
```

Replace the entire `// MARK: - Completion` section (the `complete(nodeID:)` and `fail(nodeID:reason:)` methods) with:

```swift
    // MARK: - Completion

    /// A Stop hook fired for a running node. Claude fires Stop at the end of *every*
    /// turn, so a Stop marks the end of a step only when the node's declared outputs
    /// are present. If they aren't yet, this is an intermediate turn boundary: keep the
    /// node running (and its session mapping) and wait for a later Stop. A node with no
    /// declared outputs has nothing to wait for, so its first Stop ends it.
    private func onStop(nodeID: String, sessionID: String) -> [EngineEffect] {
        guard let def = node(nodeID) else { return [] }
        let started = run.nodeRun(id: nodeID)?.startedAt ?? run.startedAt
        let resolved: [String: String]
        do {
            resolved = try artifacts.resolveOutputs(def.outputs, since: started)
        } catch {
            return []   // expected output not present yet — the step has not ended
        }
        sessionToNode[sessionID] = nil
        run.update(nodeID) { $0.artifacts = resolved }
        if def.gate == .manual {
            run.update(nodeID) { $0.status = .awaitingGate }
            run.status = .paused
            return [.awaitGate(nodeID: nodeID)]
        }
        run.update(nodeID) { $0.status = .succeeded; $0.endedAt = Date() }
        return advance()
    }
```

(There are now no other callers of `fail`; the scheduler-cycle path in `advance()` and the inline gate-rejection failure already set `run.status = .failed` themselves.)

- [ ] **Step 4: Run to verify the engine tests pass**

Run: `swift test --filter WorkflowEngineTests`
Expected: PASS. The unchanged tests still pass because `FakeSessionLauncher.record` writes each node's artifacts at launch, so the output is already present when the single Stop fires — those nodes complete on the first Stop exactly as before.

- [ ] **Step 5: Run the full suite (incl. the golden e2e)**

Run: `swift test`
Expected: PASS with zero failures, including `WorkflowGoldenRunTests` (the stub binary writes its artifact before Stop, so the success path is unchanged).

- [ ] **Step 6: Commit**

```bash
git add Sources/HelmCore/Workflow/WorkflowEngine.swift Tests/HelmCoreTests/Workflow/WorkflowEngineTests.swift
git commit -m "fix(workflow): expected output marks step end; Stop without it keeps waiting"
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
- Expected output marks the end of a workflow step (execution fix) → Task 8. ✓
- Testing: validator table, serialization round-trip, writer FS tests, engine turn-boundary tests, full-suite regression, manual checklist → Tasks 1-3, 8, 9. ✓

**Placeholder scan:** No TBD/TODO; every code step shows complete code and an exact command with expected output.

**Type consistency:** `WorkflowWriter.WriteError` cases (`invalidName`, `nameExists`, `isBuiltIn`, `invalidDocument`, `roundTripMismatch`, `scopeUnavailable`) are used identically in the writer, its tests, and the builder's `message(for:)`. `WorkflowDraftModel.toDocument()/from(_:)` field names match `NodeDraft`/`RunParamDraft`/`OutputDraft`/`InputDraft`. `WorkflowValidator.validate` returns `[WorkflowError]` and is consumed as such in the parser, writer, and builder. `WorkflowYAML.encode` signature matches its uses.
