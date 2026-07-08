# Orchestrator reject → re-prompt (revise loop) — Phase 2, slice D2a — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a **Revise** action at an orchestrator's gate — send feedback → the orchestrator's session re-runs with that feedback (and a pointer to its prior proposal) → it proposes a revised team → back to the gate — and route the orchestrator's **Reject** through `onFailure` (default still fails, `skip` continues the workflow).

**Architecture:** Two new pure-engine events — `.reviseTeam(nodeID, feedback)` (re-launches the orchestrator session via the existing `launchEffect`, threading feedback into `buildPrompt`) and `.rejectTeam(nodeID)` (routes through the existing `handleFailure`/`onFailure`). Feedback rides on a new `NodeRun.rejectionFeedback`. The manager adds `reviseGate` and an orchestrator branch in `rejectGate`; the inspector's gate box gains a feedback field + Revise button for orchestrator nodes.

**Tech Stack:** Swift 6 package (Swift 5 language mode), XCTest, `HelmCore` library + `Helm` app targets.

**Spec:** `docs/superpowers/specs/2026-07-08-workflow-orchestrator-reprompt-design.md`

---

## Background the implementer needs

- At an orchestrator's `.awaitingGate`, D1 offers Approve (`.gateApproved` → run the team) and Reject (`.gateRejected` → hard-fail node + run). D2a adds Revise and re-routes Reject.
- `launchEffect(for: def)` (engine) takes the session path for an orchestrator: resets `childRunID = nil`, bumps `attempts`, appends a `sessionID`, sets node `.running`, and calls `buildPrompt` (which is invoked *before* `launchEffect`'s own `run.update`, so a field set on the NodeRun just before `launchEffect` is visible to `buildPrompt`).
- `handleFailure(def, resolved:, reason:)` applies `onFailure` (`halt` → node+run `.failed`; `skip` → node `.skipped`, returns `[]`; `retry` → a fresh `launchEffect`).
- `.teamInvalid` already routes an orchestrator failure through `handleFailure`, but it guards `status == .running` — so it can't be reused for reject, which fires from `.awaitingGate`. Hence a distinct `.rejectTeam` guarding `.awaitingGate`.
- `discardProposal(childRunID)` (manager) removes a `.proposed` preview from `runs`/`documents`/`subRunParent`. `WorkflowManagerTests` has helpers `writeTeam(_:_:node:yaml:)` and `orchDoc(_:)` (from the D1 tests); `WorkflowEngineTests` has `orchEngine(depth:chain:maxDepth:)`.

Baseline: `swift build` clean, `swift test` = **271 tests, 0 failures**. Ignore stale editor diagnostics — trust `swift build`/`swift test`.

## File map

- `Sources/HelmCore/Workflow/WorkflowRun.swift` — `NodeRun.rejectionFeedback`.
- `Sources/HelmCore/Workflow/SessionLauncher.swift` — `.reviseTeam`/`.rejectTeam` events.
- `Sources/HelmCore/Workflow/WorkflowEngine.swift` — the two handlers + feedback in `buildPrompt`.
- `Sources/HelmCore/Workflow/WorkflowManager.swift` — `reviseGate` + `rejectGate` orchestrator branch.
- `Sources/Helm/Views/Workflow/NodeInspectorView.swift` — feedback field + Revise button.
- `Sources/Helm/Views/Workflow/WorkflowRunView.swift` — wire `onRevise`.
- Tests under `Tests/HelmCoreTests/Workflow/`.

---

## Task 1: Engine — `NodeRun.rejectionFeedback`, `.reviseTeam`/`.rejectTeam`, feedback in the prompt

**Files:**
- Modify: `Sources/HelmCore/Workflow/WorkflowRun.swift` (`NodeRun`, lines 12-35)
- Modify: `Sources/HelmCore/Workflow/SessionLauncher.swift` (`EngineEvent`, lines 54-63)
- Modify: `Sources/HelmCore/Workflow/WorkflowEngine.swift` (`handle`, `buildPrompt`)
- Test: `Tests/HelmCoreTests/Workflow/WorkflowEngineTests.swift`

- [ ] **Step 1: Write the failing tests**

Add to `WorkflowEngineTests.swift` (uses the existing `orchEngine(...)` helper):

```swift
    func testReviseTeamRelaunchesWithFeedback() {
        let (engine, _, _) = orchEngine()
        _ = engine.start(); _ = engine.handle(.sessionCompleted(sessionID: "s1"))
        _ = engine.handle(.teamProposed(nodeID: "orch", childRunID: UUID()))   // → .awaitingGate
        let effects = engine.handle(.reviseTeam(nodeID: "orch", feedback: "add a test step"))
        guard case .launch(let nl)? = effects.first else { return XCTFail("expected relaunch .launch") }
        XCTAssertEqual(nl.nodeID, "orch")
        XCTAssertTrue(nl.prompt.contains("add a test step"), "feedback must be in the prompt")
        XCTAssertTrue(nl.prompt.contains("team-orch.yaml"), "team path must be in the prompt")
        XCTAssertEqual(engine.run.nodeRun(id: "orch")?.status, .running)
        XCTAssertEqual(engine.run.status, .running)
        XCTAssertEqual(engine.run.nodeRun(id: "orch")?.rejectionFeedback, "add a test step")
    }

    func testReviseThenSessionCompletionReproposes() {
        let (engine, _, _) = orchEngine()
        _ = engine.start(); _ = engine.handle(.sessionCompleted(sessionID: "s1"))
        _ = engine.handle(.teamProposed(nodeID: "orch", childRunID: UUID()))
        guard case .launch(let nl)? = engine.handle(.reviseTeam(nodeID: "orch", feedback: "fix it")).first
        else { return XCTFail("expected relaunch") }
        let effects = engine.handle(.sessionCompleted(sessionID: nl.sessionID))
        XCTAssertTrue(effects.contains { if case .proposeTeam = $0 { return true }; return false })
    }

    func testRejectTeamRoutesThroughOnFailureDefaultFails() {
        let (engine, _, _) = orchEngine()
        _ = engine.start(); _ = engine.handle(.sessionCompleted(sessionID: "s1"))
        _ = engine.handle(.teamProposed(nodeID: "orch", childRunID: UUID()))
        _ = engine.handle(.rejectTeam(nodeID: "orch"))
        XCTAssertEqual(engine.run.nodeRun(id: "orch")?.status, .failed)
        XCTAssertEqual(engine.run.status, .failed)
    }

    func testRejectTeamSkipUnderSkipPolicy() {
        let doc = WorkflowDocument(name: "root", defaults: ParamSet(onFailure: .skip), nodes: [
            NodeDef(id: "orch", type: .orchestrator, recipe: Recipe(promptTemplate: "plan")),
        ])
        let engine = WorkflowEngine(document: doc, runID: UUID(), projectRoot: URL(fileURLWithPath: "/tmp/helm-orch"),
                                    inputs: [:], sessionIDFactory: { "s1" })
        _ = engine.start(); _ = engine.handle(.sessionCompleted(sessionID: "s1"))
        _ = engine.handle(.teamProposed(nodeID: "orch", childRunID: UUID()))
        _ = engine.handle(.rejectTeam(nodeID: "orch"))
        XCTAssertEqual(engine.run.nodeRun(id: "orch")?.status, .skipped)
        XCTAssertNotEqual(engine.run.status, .failed)
    }

    func testReviseAndRejectAreNoOpsWhenNotAwaitingGate() {
        let (engine, _, _) = orchEngine()
        _ = engine.start()   // orch is .running (its session), NOT .awaitingGate
        XCTAssertTrue(engine.handle(.reviseTeam(nodeID: "orch", feedback: "x")).isEmpty)
        XCTAssertTrue(engine.handle(.rejectTeam(nodeID: "orch")).isEmpty)
        XCTAssertEqual(engine.run.nodeRun(id: "orch")?.status, .running)
    }
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `swift test --filter WorkflowEngineTests.testReviseTeamRelaunchesWithFeedback`
Expected: FAIL to compile — `.reviseTeam`/`.rejectTeam` and `rejectionFeedback` don't exist.

- [ ] **Step 3: Add `NodeRun.rejectionFeedback`**

In `Sources/HelmCore/Workflow/WorkflowRun.swift`, add the field to `NodeRun` (a stored prop + init param). Replace the `NodeRun` struct's stored props + `init` so it reads:

```swift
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
    public var childRunID: UUID?             // the nested run a .workflow node launched (or attempted to)
    public var rejectionFeedback: String?    // latest Revise feedback (orchestrator re-prompt)

    public init(nodeID: String, status: NodeRunStatus = .pending,
                resolvedParams: ParamSet = ParamSet(), sessionIDs: [String] = [],
                artifacts: [String: String] = [:], attempts: Int = 0,
                startedAt: Date? = nil, endedAt: Date? = nil, error: String? = nil,
                completionToken: String? = nil, childRunID: UUID? = nil,
                rejectionFeedback: String? = nil) {
        self.nodeID = nodeID; self.status = status; self.resolvedParams = resolvedParams
        self.sessionIDs = sessionIDs; self.artifacts = artifacts; self.attempts = attempts
        self.startedAt = startedAt; self.endedAt = endedAt; self.error = error
        self.completionToken = completionToken; self.childRunID = childRunID
        self.rejectionFeedback = rejectionFeedback
    }
}
```

(`rejectionFeedback` is `Optional`, so synthesized `Codable` decodes old `run.json` with the key absent → `nil`.)

- [ ] **Step 4: Add the events**

In `Sources/HelmCore/Workflow/SessionLauncher.swift`, add two cases to `EngineEvent` (after `.teamInvalid`, before `.gateApproved`):

```swift
    case reviseTeam(nodeID: String, feedback: String)
    case rejectTeam(nodeID: String)
```

- [ ] **Step 5: Handle the events in the engine**

In `Sources/HelmCore/Workflow/WorkflowEngine.swift`, in `handle(_:)`, add the two cases (place them after the `.teamInvalid` case, before `.gateApproved`):

```swift
        case .reviseTeam(let nodeID, let feedback):
            guard node(nodeID)?.type == .orchestrator,
                  run.nodeRun(id: nodeID)?.status == .awaitingGate,
                  let def = node(nodeID) else { return [] }
            run.update(nodeID) { $0.rejectionFeedback = feedback }
            run.status = .running
            return launchEffect(for: def)   // re-launch the session; buildPrompt threads the feedback
        case .rejectTeam(let nodeID):
            guard let def = node(nodeID), run.nodeRun(id: nodeID)?.status == .awaitingGate else { return [] }
            let resolved = run.nodeRun(id: nodeID)?.resolvedParams ?? ParamSet()
            let effects = handleFailure(def, resolved: resolved, reason: "team rejected")
            // Skip → advance to propagate + finalize; halt → run already .failed; retry → a fresh .launch.
            return run.status == .running ? effects + advance() : effects
```

- [ ] **Step 6: Thread the feedback into `buildPrompt`**

In `buildPrompt(for:completionToken:)`, inside the `if def.type == .orchestrator { … }` block, after the existing team-writing instruction and before the block closes, append the feedback block:

```swift
        if def.type == .orchestrator {
            prompt += """
            \n\nYou are the orchestrator for this step. Design a team of workflow steps to accomplish \
            the task above — do NOT do the work yourself. Express the team as a workflow YAML document \
            in the standard schema (a top-level `name:` and a `nodes:` list; each node has an `id`, an \
            optional `needs:` list, and a `recipe` with a `skill` or `prompt`). Write that YAML to the \
            absolute path `\(teamPath(def.id))`.
            """
            if let feedback = run.nodeRun(id: def.id)?.rejectionFeedback, !feedback.isEmpty {
                prompt += """
                \n\nYour PREVIOUS proposal (at `\(teamPath(def.id))`) was rejected with this feedback: \
                \(feedback)
                Read that file, revise the team accordingly, and write the updated YAML to the same path.
                """
            }
        }
```

- [ ] **Step 7: Run the tests to verify they pass**

Run: `swift test --filter WorkflowEngineTests`
Expected: PASS — the 5 new tests + all prior engine tests (a first-proposal prompt has no feedback block since `rejectionFeedback` is `nil`; existing orchestrator/session/gate behavior unchanged).

- [ ] **Step 8: Full suite + commit**

Run: `swift build && swift test`
Expected: `Build complete!`, 276 tests, 0 failures (271 + 5).

```bash
git add Sources/HelmCore/Workflow/WorkflowRun.swift Sources/HelmCore/Workflow/SessionLauncher.swift Sources/HelmCore/Workflow/WorkflowEngine.swift Tests/HelmCoreTests/Workflow/WorkflowEngineTests.swift
git commit -m "feat(workflow): orchestrator revise/reject engine events (re-prompt with feedback; reject via onFailure)"
```

---

## Task 2: Manager — `reviseGate` + `rejectGate` orchestrator routing

**Files:**
- Modify: `Sources/HelmCore/Workflow/WorkflowManager.swift` (`rejectGate`, lines 113-119)
- Test: `Tests/HelmCoreTests/Workflow/WorkflowManagerTests.swift`

- [ ] **Step 1: Write the failing tests**

Add to `WorkflowManagerTests.swift` (uses `root`, `FakeSessionLauncher`, and the D1 helpers `writeTeam`/`orchDoc`):

```swift
    func testOrchestratorReviseLoopThenApprove() throws {
        let launcher = FakeSessionLauncher(projectRoot: root)
        let manager = WorkflowManager(launcher: launcher)
        let runID = manager.startRun(document: orchDoc(), projectRoot: root, inputs: [:])
        try writeTeam(manager, runID, node: "orch", yaml: "name: team\nnodes:\n  - id: worker\n    recipe: { prompt: v1 }\n")
        manager.completeByToken(manager.run(id: runID)!.nodeRun(id: "orch")!.completionToken!)
        let firstChild = manager.run(id: runID)!.nodeRun(id: "orch")!.childRunID!
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "orch")?.status, .awaitingGate)

        // Revise → old preview discarded, a new orchestrator session launches.
        manager.reviseGate(runID: runID, nodeID: "orch", feedback: "use two workers")
        XCTAssertNil(manager.run(id: firstChild))   // old preview gone
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "orch")?.status, .running)

        // The revised session writes a new team + completes → a new proposal at a new childRunID.
        try writeTeam(manager, runID, node: "orch", yaml: "name: team2\nnodes:\n  - id: worker\n    recipe: { prompt: v2 }\n")
        manager.completeByToken(manager.run(id: runID)!.nodeRun(id: "orch")!.completionToken!)
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "orch")?.status, .awaitingGate)
        let secondChild = manager.run(id: runID)!.nodeRun(id: "orch")!.childRunID!
        XCTAssertNotEqual(secondChild, firstChild)
        XCTAssertEqual(manager.run(id: secondChild)?.workflowName, "team2")

        // Approve → the revised team runs.
        manager.approveGate(runID: runID, nodeID: "orch")
        XCTAssertTrue(launcher.launches.contains { $0.nodeID == "worker" })
    }

    func testOrchestratorRejectSkipsUnderSkipPolicy() throws {
        let manager = WorkflowManager(launcher: FakeSessionLauncher(projectRoot: root))
        let runID = manager.startRun(document: orchDoc(ParamSet(onFailure: .skip)), projectRoot: root, inputs: [:])
        try writeTeam(manager, runID, node: "orch", yaml: "name: team\nnodes:\n  - id: worker\n    recipe: { prompt: go }\n")
        manager.completeByToken(manager.run(id: runID)!.nodeRun(id: "orch")!.completionToken!)
        let childID = manager.run(id: runID)!.nodeRun(id: "orch")!.childRunID!
        manager.rejectGate(runID: runID, nodeID: "orch")
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "orch")?.status, .skipped)
        XCTAssertNil(manager.run(id: childID))   // preview discarded
        XCTAssertNotEqual(manager.run(id: runID)?.status, .failed)
    }
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `swift test --filter WorkflowManagerTests.testOrchestratorReviseLoopThenApprove`
Expected: FAIL to compile — `reviseGate` doesn't exist.

- [ ] **Step 3: Add `reviseGate` + route the orchestrator's `rejectGate`**

In `Sources/HelmCore/Workflow/WorkflowManager.swift`, add `reviseGate` (place it right after `rejectGate`) and rewrite `rejectGate` to branch on orchestrator. Replace the current `rejectGate(...)` method with:

```swift
    public func rejectGate(runID: UUID, nodeID: String) {
        guard let engine = engines[runID] else { return }
        let isOrchestrator = documents[runID]?.nodes.first { $0.id == nodeID }?.type == .orchestrator
        let childID = run(id: runID)?.nodeRun(id: nodeID)?.childRunID
        if isOrchestrator {
            if let childID { discardProposal(childID) }
            interpret(engine.handle(.rejectTeam(nodeID: nodeID)), runID: runID)   // routes through onFailure
        } else {
            interpret(engine.handle(.gateRejected(nodeID: nodeID)), runID: runID)   // plain manual gate: hard fail
        }
    }

    /// Revise an orchestrator's proposed team: drop the rejected preview and re-run the orchestrator
    /// session with the user's feedback (threaded into its prompt), which proposes a revised team.
    public func reviseGate(runID: UUID, nodeID: String, feedback: String) {
        guard let engine = engines[runID] else { return }
        if let childID = run(id: runID)?.nodeRun(id: nodeID)?.childRunID { discardProposal(childID) }
        interpret(engine.handle(.reviseTeam(nodeID: nodeID, feedback: feedback)), runID: runID)
    }
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `swift test --filter WorkflowManagerTests`
Expected: PASS — the 2 new tests + all prior manager tests. Note `testOrchestratorRejectDiscardsProposal` (D1, default `onFailure`) still passes: `.rejectTeam` with default `halt` fails the node + run and the preview is discarded — identical observable outcome to the old `.gateRejected` path.

- [ ] **Step 5: Full suite + commit**

Run: `swift build && swift test`
Expected: `Build complete!`, 278 tests, 0 failures (276 + 2).

```bash
git add Sources/HelmCore/Workflow/WorkflowManager.swift Tests/HelmCoreTests/Workflow/WorkflowManagerTests.swift
git commit -m "feat(workflow): manager reviseGate + orchestrator rejectGate routes through onFailure"
```

---

## Task 3: UI — Revise button + feedback field at the gate

**Files:**
- Modify: `Sources/Helm/Views/Workflow/NodeInspectorView.swift`
- Modify: `Sources/Helm/Views/Workflow/WorkflowRunView.swift`

SwiftUI — build-verified + manual (no snapshot infra), per Phase 1C convention.

- [ ] **Step 1: Add the Revise closure + feedback field to the inspector**

In `Sources/Helm/Views/Workflow/NodeInspectorView.swift`:

(a) Add the closure prop after `onReject` (line 11) and a feedback `@State` + an `isOrchestrator` helper:

```swift
    var onApprove: () -> Void
    var onReject: () -> Void
    var onRevise: (String) -> Void
    var onOpenSession: (String) -> Void   // sessionID

    @State private var feedback = ""
    private var isOrchestrator: Bool { nodeDef?.type == .orchestrator }
```

(b) Replace `gateBox` (lines 96-110) so an orchestrator gets a feedback field + Revise button:

```swift
    private var gateBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(isOrchestrator ? "Review the proposed team" : "Manual gate — review before proceeding",
                  systemImage: "hand.raised.fill")
                .font(.caption).foregroundStyle(Theme.warn)
            if isOrchestrator {
                TextField("Feedback for a revised team…", text: $feedback, axis: .vertical)
                    .textFieldStyle(.roundedBorder).font(.caption).lineLimit(2...5)
            }
            HStack {
                Button("Approve", action: onApprove).buttonStyle(.helmPrimary)
                if isOrchestrator {
                    Button("Revise") { onRevise(feedback); feedback = "" }
                        .buttonStyle(.helmSoft(Theme.accent))
                        .disabled(feedback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Button("Reject", action: onReject).buttonStyle(.helmSoft(Theme.danger))
            }
        }
        .padding(11)
        .background(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
            .fill(Theme.warn.opacity(0.09)))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
            .stroke(Theme.warn.opacity(0.35), lineWidth: 1))
    }
```

- [ ] **Step 2: Wire `onRevise` at every `NodeInspectorView` call site**

`onRevise` has no default, so the build will flag any call site missing it. In
`Sources/Helm/Views/Workflow/WorkflowRunView.swift`, the `NodeInspectorView(...)` call (lines 30-34) gains
`onRevise`:

```swift
                        NodeInspectorView(
                            run: run, document: document, nodeID: sel,
                            onApprove: { app.workflows.approveGate(runID: runID, nodeID: sel) },
                            onReject: { app.workflows.rejectGate(runID: runID, nodeID: sel) },
                            onRevise: { app.workflows.reviseGate(runID: runID, nodeID: sel, feedback: $0) },
                            onOpenSession: { app.openSession(projectID: projectID(run), sessionID: $0) })
```

If `swift build` reports any OTHER `NodeInspectorView(...)` call site (e.g. a `#Preview`) missing
`onRevise`, add `onRevise: { _ in }` there. Report any such site.

- [ ] **Step 3: Build + full suite**

Run: `swift build && swift test`
Expected: `Build complete!`, 278 tests, 0 failures (no new tests — the revise/reject data paths are unit-tested in Tasks 1-2; the button + field are app-layer).

- [ ] **Step 4: Manual verification note + commit**

Manually verify (or note pending, per convention): at an orchestrator's proposed-team gate, the inspector
shows a feedback field + Approve / Revise / Reject; Revise is disabled until feedback is entered; entering
feedback and pressing Revise re-runs the orchestrator (the inline sub-graph is replaced by a new proposal
after it re-plans); Approve runs the shown team; Reject fails the orchestrator (or skips it under
`onFailure: skip`). A plain `.session`/`.workflow` manual gate shows only Approve / Reject (no feedback
field), unchanged.

```bash
git add Sources/Helm/Views/Workflow/NodeInspectorView.swift Sources/Helm/Views/Workflow/WorkflowRunView.swift
git commit -m "feat(workflow): Revise button + feedback field at the orchestrator gate"
```

---

## Self-Review (completed by plan author)

**Spec coverage:**
- §1 state machine (Approve/Revise/Reject) → Task 1 (engine transitions) + Task 3 (UI).
- §2 `NodeRun.rejectionFeedback` → Task 1 Step 3.
- §3 `.reviseTeam` (set feedback → `launchEffect`) + `.rejectTeam` (guard `.awaitingGate` → `handleFailure`) → Task 1 Step 5.
- §4 `buildPrompt` feedback block (with the prior team path) → Task 1 Step 6.
- §5 manager `reviseGate` + `rejectGate` orchestrator branch → Task 2.
- §6 UI Revise button + feedback field (orchestrator only) → Task 3.
- Edge cases: Reject default = D1 fail (Task 2 Step 4 note + engine `testRejectTeamRoutesThroughOnFailureDefaultFails`); Reject skip (both `testRejectTeamSkipUnderSkipPolicy` and `testOrchestratorRejectSkipsUnderSkipPolicy`); revise/reject guarded to `.awaitingGate` (`testReviseAndRejectAreNoOpsWhenNotAwaitingGate`); empty feedback → Revise disabled (Task 3).
- Testing matrix (engine revise-relaunch/re-propose/reject-fail/reject-skip/no-op; manager revise-loop + reject-skip; UI build+manual) → Tasks 1-3.

**Placeholder scan:** none — every code step is complete; every run step has an exact command + expected count. Task 3's SwiftUI is manual-verified per convention, over the Task-1/2 unit-tested transitions.

**Type consistency:** `EngineEvent.reviseTeam(nodeID:feedback:)` / `.rejectTeam(nodeID:)`, `NodeRun.rejectionFeedback`, `WorkflowManager.reviseGate(runID:nodeID:feedback:)`, and `NodeInspectorView.onRevise: (String) -> Void` are used identically across Tasks 1-3. `.reviseTeam` sets `rejectionFeedback` before `launchEffect` so `buildPrompt` (called inside `launchEffect` before its own `run.update`) reads it. `.rejectTeam` mirrors `.teamInvalid`'s `handleFailure` + `advance()` shape but guards `.awaitingGate` (the reason `.teamInvalid` — which guards `.running` — can't be reused). The `discardProposal`/`orchDoc`/`writeTeam`/`orchEngine` helpers already exist from D1.
