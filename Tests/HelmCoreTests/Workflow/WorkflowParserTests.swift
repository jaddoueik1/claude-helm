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

    func testInputBindingToUnknownOutputThrows() {
        let bad = """
        name: w
        nodes:
          - id: a
            recipe: { prompt: "a" }
            outputs: { spec: "*.md" }
          - id: b
            needs: [a]
            recipe: { prompt: "b {{spec}}" }
            inputs: { spec: { from: a.wrongname } }
        """
        XCTAssertThrowsError(try WorkflowParser.parse(yaml: bad))
    }

    func testOrchestratorNodeWithRecipeParses() throws {
        // `.orchestrator` is now a supported node type (given a recipe), like `.session`.
        let good = """
        name: w
        nodes:
          - id: a
            type: orchestrator
            recipe: { prompt: "a" }
        """
        let doc = try WorkflowParser.parse(yaml: good)
        XCTAssertEqual(doc.nodes.first?.type, .orchestrator)
    }

    func testOrchestratorNodeWithoutRecipeThrows() {
        let bad = """
        name: w
        nodes:
          - id: a
            type: orchestrator
        """
        XCTAssertThrowsError(try WorkflowParser.parse(yaml: bad))
    }

    func testConditionalGateThrows() {
        let bad = """
        name: w
        nodes:
          - id: a
            recipe: { prompt: "a" }
            gate: conditional
        """
        XCTAssertThrowsError(try WorkflowParser.parse(yaml: bad))
    }
}
