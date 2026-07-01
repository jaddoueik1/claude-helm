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
        XCTAssertTrue(errs.contains(.validation("duplicate node id: a")))   // reports the dup; does not trap
    }

    func testBlankIdNodeDoesNotEmitBlankInterpolatedErrors() {
        let errs = WorkflowValidator.validate(doc([NodeDef(id: "", recipe: Recipe())]))
        XCTAssertTrue(errs.contains(.validation("node id is required")))
        XCTAssertFalse(errs.contains { if case .validation(let m) = $0 { return m.contains("node  ") } else { return false } })
    }
}
