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

    func testUnsupportedGateReported() {
        // `.orchestrator` is now a supported node type (given a recipe); only the
        // 'conditional' gate remains unsupported in this version.
        let errs = WorkflowValidator.validate(doc([
            NodeDef(id: "a", type: .orchestrator, recipe: Recipe(promptTemplate: "x"), gate: .conditional)
        ]))
        XCTAssertTrue(errs.contains(.validation("node a: 'conditional' gate is not supported in this version")))
    }

    func testDuplicateIdsDoNotCrashOutputLookup() {
        // Regression: the original parser threw before building the outputs map;
        // the validator must not crash on duplicate ids (no uniqueKeysWithValues on node ids).
        let errs = WorkflowValidator.validate(doc([
            NodeDef(id: "a", recipe: Recipe(promptTemplate: "x"), outputs: ["o": "*.md"]),
            NodeDef(id: "a", recipe: Recipe(promptTemplate: "y"), outputs: ["o": "*.md"]),
        ]))
        XCTAssertTrue(errs.contains(.validation("duplicate node id: a")))   // reports the dup; does not trap
    }

    func testBlankIdNodeDoesNotEmitBlankInterpolatedErrors() {
        let errs = WorkflowValidator.validate(doc([NodeDef(id: "", recipe: Recipe())]))
        XCTAssertTrue(errs.contains(.validation("node id is required")))
        XCTAssertFalse(errs.contains { if case .validation(let m) = $0 { return m.contains("node  ") } else { return false } })
    }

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

    func testOrchestratorNoLongerRejected() {
        // Superseded behavior: an orchestrator node with a recipe used to be
        // unconditionally rejected; it is now accepted like a session node.
        // (See testOrchestratorNodeWithPromptIsValid / testOrchestratorNodeWithoutRecipeIsInvalid
        // for the full new contract.)
        let doc = WorkflowDocument(name: "w", nodes: [
            NodeDef(id: "o", type: .orchestrator, recipe: Recipe(promptTemplate: "x"))])
        XCTAssertFalse(WorkflowValidator.validate(doc).contains {
            if case .validation(let m) = $0 { return m.contains("is not supported in this version") }
            return false
        })
    }

    func testWorkflowRefOnNonWorkflowNodeRejected() {
        let doc = WorkflowDocument(name: "w", nodes: [
            NodeDef(id: "s", recipe: Recipe(promptTemplate: "x"), workflowRef: "sub")])
        XCTAssertTrue(WorkflowValidator.validate(doc)
            .contains(.validation("node s: 'workflow' is only valid on a workflow node")))
    }

    func testOrchestratorNodeWithPromptIsValid() {
        let doc = WorkflowDocument(name: "w", nodes: [
            NodeDef(id: "o", type: .orchestrator, recipe: Recipe(promptTemplate: "plan a team")),
        ])
        XCTAssertTrue(WorkflowValidator.validate(doc).isEmpty)
    }

    func testOrchestratorNodeWithoutRecipeIsInvalid() {
        let doc = WorkflowDocument(name: "w", nodes: [
            NodeDef(id: "o", type: .orchestrator, recipe: Recipe()),
        ])
        XCTAssertTrue(WorkflowValidator.validate(doc).contains {
            if case .validation(let m) = $0 { return m.contains("needs a skill or prompt") }
            return false
        })
    }
}
