# `onFailure` policies (halt / skip / retry) — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** When a `.workflow` node fails, consult its resolved `onFailure` policy — `halt` (fail the run, default), `retry(n)` (relaunch up to n attempts then halt), or `skip` (mark the node skipped, cascade to dependents, finish the run as the new `RunStatus.completedWithSkips`) — instead of unconditionally halting.

**Architecture:** All `.workflow` failure sites funnel through one pure-engine `handleFailure`. Skipping never re-enters `advance()` (avoids a batch double-launch): the batch loop and an explicit event-path `advance()` do skip-propagation + run-finalization. The manager treats `completedWithSkips` as terminal success so a nested run that skipped still completes the parent's `.workflow` node.

**Tech Stack:** Swift 6 package (Swift 5 language mode), XCTest, `HelmCore` library + `Helm` app targets.

**Spec:** `docs/superpowers/specs/2026-07-05-workflow-onfailure-policies-design.md`

---

## Background the implementer needs

- Today only `.workflow` nodes fail: `workflowEffect` guard failures (maxDepth/cycle) and the
  `.subRunFinished(success: false)` arm of `handle(_:)` (a nested run failed, or the manager's
  `failParent`). Session completion always succeeds; gate rejection is a deliberate halt. This slice
  governs `.workflow`-node failures only.
- `OnFailure` (`.halt | .skip | .retry(Int)`), `NodeRunStatus.skipped`, `ParamSet.onFailure`, and
  `NodeRun.resolvedParams` all already exist. `resolvedParams` is stored at launch, so the
  `.subRunFinished` handler can read the node's policy without re-resolving.
- `WorkflowStatus.runColor` (`Sources/Helm/Views/Workflow/WorkflowStatus.swift`) is an **exhaustive**
  `switch` over `RunStatus`; adding a case breaks the app build until it's handled.
- `advance()` already guards `run.status == .running || .paused` at entry.

## File map

- `Sources/HelmCore/Workflow/WorkflowRun.swift` — `RunStatus.completedWithSkips`.
- `Sources/HelmCore/Workflow/WorkflowEngine.swift` — `advance`/`propagateSkips`/`finalizeIfDone`
  refactor, `launchEffect`/`workflowEffect` → `[EngineEffect]`, `handleFailure`, `.subRunFinished`
  funnel.
- `Sources/HelmCore/Workflow/WorkflowManager.swift` — `notifyParentIfTerminal` terminal set + success.
- `Sources/Helm/Views/Workflow/WorkflowStatus.swift` — `runColor(.completedWithSkips)`.
- Tests under `Tests/HelmCoreTests/Workflow/`.

---

## Task 1: `RunStatus.completedWithSkips` + `advance` terminal refactor (behavior-preserving)

Adds the new run status and restructures `advance()` to a skip-aware terminal check, plus the
`[EngineEffect]` return-shape refactor. No failure yet routes through a policy, so **behavior is
preserved and every existing test stays green** — that is this task's proof.

**Files:**
- Modify: `Sources/HelmCore/Workflow/WorkflowRun.swift` (`RunStatus`, lines 3-5)
- Modify: `Sources/HelmCore/Workflow/WorkflowEngine.swift` (`advance`, `launchEffect`, `workflowEffect`)
- Modify: `Sources/Helm/Views/Workflow/WorkflowStatus.swift` (`runColor`)
- Test: `Tests/HelmCoreTests/Workflow/WorkflowEngineTests.swift`

- [ ] **Step 1: Write the test (all-success run still finalizes `.succeeded` via the new path)**

Add to `WorkflowEngineTests.swift`:

```swift
    func testAllSuccessRunStillFinalizesSucceeded() {
        // The terminal-logic refactor must be behavior-preserving for the no-skip case.
        let doc = WorkflowDocument(name: "lin", nodes: [
            NodeDef(id: "a", recipe: Recipe(promptTemplate: "a")),
            NodeDef(id: "b", needs: ["a"], recipe: Recipe(promptTemplate: "b")),
        ])
        let engine = WorkflowEngine(document: doc, runID: UUID(), projectRoot: root, inputs: [:])
        let a = engine.start().compactMap { if case .launch(let l) = $0 { l } else { nil } }.first!
        _ = engine.handle(.sessionCompleted(sessionID: a.sessionID))
        let bLaunch = { engine.run.nodeRun(id: "b")?.sessionIDs.last! }()!
        let last = engine.handle(.sessionCompleted(sessionID: bLaunch))
        XCTAssertEqual(engine.run.status, .succeeded)
        XCTAssertTrue(last.contains { if case .finished(let ok) = $0 { ok } else { false } })
    }
```

- [ ] **Step 2: Run it — it passes today (guards the refactor)**

Run: `swift test --filter WorkflowEngineTests.testAllSuccessRunStillFinalizesSucceeded`
Expected: PASS (this behavior exists today; the test locks it before the refactor).

- [ ] **Step 3: Add the `completedWithSkips` run status**

In `Sources/HelmCore/Workflow/WorkflowRun.swift`, change (lines 3-5):

```swift
public enum RunStatus: String, Codable, Sendable {
    case running, paused, succeeded, failed, cancelled
}
```

to:

```swift
public enum RunStatus: String, Codable, Sendable {
    case running, paused, succeeded, failed, cancelled, completedWithSkips
}
```

- [ ] **Step 4: Handle the new case in the app's exhaustive `RunStatus` switch**

In `Sources/Helm/Views/Workflow/WorkflowStatus.swift`, the `runColor(_:)` switch is exhaustive. Add
the case (amber, matching the "done but not clean" meaning):

```swift
    static func runColor(_ s: RunStatus) -> Color {
        switch s {
        case .running: return Theme.accent
        case .paused: return Theme.warn
        case .succeeded: return Theme.running
        case .failed: return Theme.danger
        case .cancelled: return Theme.textTertiary
        case .completedWithSkips: return Theme.warn
        }
    }
```

Then grep for any OTHER exhaustive switch over `RunStatus` and add the case: run
`grep -rn "switch .*status" Sources/ | grep -i run` and inspect; add `case .completedWithSkips:` where
a `switch` over a `RunStatus` value has no `default`. (If a run-status text label is rendered anywhere,
use `"done · skips"`.)

- [ ] **Step 5: Refactor `advance()` + add `propagateSkips`/`finalizeIfDone`; make launch effects arrays**

In `Sources/HelmCore/Workflow/WorkflowEngine.swift`, replace the entire `advance()` method with:

```swift
    private func advance() -> [EngineEffect] {
        // A terminal run never advances again; a late completion for an orphaned
        // session (e.g. a sibling launched before a guard failure) is a no-op.
        guard run.status == .running || run.status == .paused else { return [] }
        propagateSkips()

        let completed = Set(run.nodeRuns.filter { $0.status == .succeeded }.map(\.nodeID))
        let runnable: [NodeDef]
        do { runnable = try WorkflowScheduler.runnable(nodes: document.nodes, completed: completed) }
        catch { run.status = .failed; return [.finished(success: false)] }

        let pending = runnable.filter { run.nodeRun(id: $0.id)?.status == .pending }
        var effects: [EngineEffect] = []
        for def in pending {
            effects.append(contentsOf: launchEffect(for: def))
            if run.status == .failed { break }
        }
        if run.status == .failed { return effects }
        // A node just skipped in this batch cascades to its dependents; then finalize if done.
        propagateSkips()
        effects.append(contentsOf: finalizeIfDone())
        return effects
    }

    /// A still-pending node whose any dependency is `.skipped` becomes `.skipped`, to a fixpoint.
    private func propagateSkips() {
        var changed = true
        while changed {
            changed = false
            let skipped = Set(run.nodeRuns.filter { $0.status == .skipped }.map(\.nodeID))
            for def in document.nodes where run.nodeRun(id: def.id)?.status == .pending {
                if def.needs.contains(where: { skipped.contains($0) }) {
                    run.update(def.id) { $0.status = .skipped; $0.error = "upstream skipped"; $0.endedAt = Date() }
                    changed = true
                }
            }
        }
    }

    /// If no node is still active, finalize the run: any failure → `.failed`; else any skip →
    /// `.completedWithSkips`; else `.succeeded`.
    private func finalizeIfDone() -> [EngineEffect] {
        let active = run.nodeRuns.contains {
            $0.status == .pending || $0.status == .running
                || $0.status == .blocked || $0.status == .awaitingGate
        }
        if active { return [] }
        if run.nodeRuns.contains(where: { $0.status == .failed }) {
            run.status = .failed; return [.finished(success: false)]
        }
        if run.nodeRuns.contains(where: { $0.status == .skipped }) {
            run.status = .completedWithSkips; return [.finished(success: true)]
        }
        run.status = .succeeded
        return [.finished(success: true)]
    }
```

Then change `launchEffect(for:)` to return `[EngineEffect]` — replace its signature and the two
returns. Replace the whole method with:

```swift
    private func launchEffect(for def: NodeDef) -> [EngineEffect] {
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
        return [.launch(NodeLaunch(nodeID: def.id, sessionID: sessionID, prompt: prompt,
                                   systemPrompt: systemPrompt, params: resolved,
                                   workingDirectory: projectRoot.path, completionToken: token))]
    }
```

Then change `workflowEffect(for:resolved:)` to return `[EngineEffect]` (keep the inline halt for now —
Task 2 routes it through `handleFailure`). Replace the whole method with:

```swift
    private func workflowEffect(for def: NodeDef, resolved: ParamSet) -> [EngineEffect] {
        let ref = def.workflowRef ?? ""
        func fail(_ msg: String) -> [EngineEffect] {
            run.update(def.id) {
                $0.status = .failed; $0.error = msg
                $0.startedAt = Date(); $0.endedAt = Date()
                $0.attempts += 1; $0.resolvedParams = resolved
            }
            run.status = .failed
            return [.nodeFailed(nodeID: def.id, reason: msg)]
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
        return [.startSubRun(SubRunLaunch(parentNodeID: def.id, childRunID: childRunID,
                                          workflowRef: ref, inputs: inputs,
                                          depth: depth + 1, chain: chain + [ref],
                                          workingDirectory: projectRoot.path))]
    }
```

- [ ] **Step 6: Build + full suite (behavior preserved)**

Run: `swift build` then `swift test`
Expected: `Build complete!` and all tests pass (baseline 227 + 1 new = 228). The refactor changed no
observable behavior; the new `testAllSuccessRunStillFinalizesSucceeded` and every prior engine/manager
test pass.

- [ ] **Step 7: Commit**

```bash
git add Sources/HelmCore/Workflow/WorkflowRun.swift Sources/HelmCore/Workflow/WorkflowEngine.swift Sources/Helm/Views/Workflow/WorkflowStatus.swift Tests/HelmCoreTests/Workflow/WorkflowEngineTests.swift
git commit -m "refactor(workflow): completedWithSkips status + skip-aware advance/finalize (behavior-preserving)"
```

---

## Task 2: `handleFailure` funnel — halt / retry / skip

**Files:**
- Modify: `Sources/HelmCore/Workflow/WorkflowEngine.swift` (`workflowEffect`, `handle(.subRunFinished)`, add `handleFailure`)
- Test: `Tests/HelmCoreTests/Workflow/WorkflowEngineTests.swift`

- [ ] **Step 1: Write the failing tests**

Add to `WorkflowEngineTests.swift`:

```swift
    private func wfFailDoc(_ policy: OnFailure) -> WorkflowDocument {
        WorkflowDocument(name: "outer", nodes: [
            NodeDef(id: "build", type: .workflow, recipe: Recipe(),
                    params: ParamSet(onFailure: policy), workflowRef: "sub", with: [:]),
        ])
    }

    func testRetryRelaunchesThenHalts() {
        let engine = WorkflowEngine(document: wfFailDoc(.retry(2)), runID: UUID(),
                                    projectRoot: root, inputs: [:])
        let s1 = engine.start().compactMap { if case .startSubRun(let s) = $0 { s } else { nil } }.first!
        XCTAssertEqual(engine.run.nodeRun(id: "build")?.attempts, 1)
        // 1st failure → attempts 1 < 2 → relaunch (fresh sub-run)
        let e2 = engine.handle(.subRunFinished(childRunID: s1.childRunID, success: false))
        let s2 = e2.compactMap { if case .startSubRun(let s) = $0 { s } else { nil } }.first
        XCTAssertNotNil(s2, "expected a relaunch")
        XCTAssertEqual(engine.run.nodeRun(id: "build")?.attempts, 2)
        XCTAssertEqual(engine.run.nodeRun(id: "build")?.status, .running)
        // 2nd failure → attempts 2, 2 < 2 false → halt
        let e3 = engine.handle(.subRunFinished(childRunID: s2!.childRunID, success: false))
        XCTAssertEqual(engine.run.nodeRun(id: "build")?.status, .failed)
        XCTAssertEqual(engine.run.status, .failed)
        XCTAssertTrue(e3.contains { if case .nodeFailed = $0 { true } else { false } })
    }

    func testRetryThenSucceed() {
        let engine = WorkflowEngine(document: wfFailDoc(.retry(2)), runID: UUID(),
                                    projectRoot: root, inputs: [:])
        let s1 = engine.start().compactMap { if case .startSubRun(let s) = $0 { s } else { nil } }.first!
        let e2 = engine.handle(.subRunFinished(childRunID: s1.childRunID, success: false))
        let s2 = e2.compactMap { if case .startSubRun(let s) = $0 { s } else { nil } }.first!
        _ = engine.handle(.subRunFinished(childRunID: s2.childRunID, success: true))
        XCTAssertEqual(engine.run.nodeRun(id: "build")?.status, .succeeded)
    }

    func testSkipCascadesAndCompletesWithSkips() {
        let doc = WorkflowDocument(name: "outer", nodes: [
            NodeDef(id: "build", type: .workflow, recipe: Recipe(),
                    params: ParamSet(onFailure: .skip), workflowRef: "sub", with: [:]),
            NodeDef(id: "after", needs: ["build"], recipe: Recipe(promptTemplate: "x")),
            NodeDef(id: "indep", recipe: Recipe(promptTemplate: "y")),
        ])
        let engine = WorkflowEngine(document: doc, runID: UUID(), projectRoot: root, inputs: [:])
        let e1 = engine.start()
        let sub = e1.compactMap { if case .startSubRun(let s) = $0 { s } else { nil } }.first!
        let indep = e1.compactMap { if case .launch(let l) = $0 { l } else { nil } }.first!
        // build's sub-run fails with skip policy → build .skipped; "after" cascades; run still running (indep in flight)
        _ = engine.handle(.subRunFinished(childRunID: sub.childRunID, success: false))
        XCTAssertEqual(engine.run.nodeRun(id: "build")?.status, .skipped)
        XCTAssertEqual(engine.run.nodeRun(id: "after")?.status, .skipped)
        XCTAssertEqual(engine.run.status, .running)
        // indep completes → run finalizes .completedWithSkips
        let e3 = engine.handle(.sessionCompleted(sessionID: indep.sessionID))
        XCTAssertEqual(engine.run.nodeRun(id: "indep")?.status, .succeeded)
        XCTAssertEqual(engine.run.status, .completedWithSkips)
        XCTAssertTrue(e3.contains { if case .finished(let ok) = $0 { ok } else { false } })
    }
```

- [ ] **Step 2: Run them to verify they fail**

Run: `swift test --filter WorkflowEngineTests.testRetryRelaunchesThenHalts`
Expected: FAIL — with the inline halt from Task 1, `retry(2)` still halts on the first failure, so no
relaunch `.startSubRun` is emitted (`s2` is nil → `XCTAssertNotNil` fails).

- [ ] **Step 3: Add `handleFailure` and route both failure sites through it**

In `Sources/HelmCore/Workflow/WorkflowEngine.swift`, add the funnel (place it right after
`workflowEffect`):

```swift
    /// A `.workflow` node's execution failed. Consult `onFailure`: retry relaunches up to n
    /// attempts, skip marks the node `.skipped` (finalization happens in `advance()`), halt (or an
    /// exhausted retry) fails the node and the run. NEVER calls `advance()` — see the design's
    /// re-entrancy note: a guard failure runs inside `advance()`'s batch loop.
    private func handleFailure(_ def: NodeDef, resolved: ParamSet, reason: String) -> [EngineEffect] {
        let attempts = run.nodeRun(id: def.id)?.attempts ?? 0
        switch resolved.onFailure ?? .halt {
        case .retry(let n) where attempts < n:
            return launchEffect(for: def)   // fresh attempt; launchEffect increments attempts
        case .skip:
            run.update(def.id) {
                $0.status = .skipped; $0.error = reason
                if $0.startedAt == nil { $0.startedAt = Date() }
                $0.endedAt = Date()
            }
            return []
        default:   // .halt, or .retry exhausted
            run.update(def.id) {
                $0.status = .failed; $0.error = reason
                if $0.startedAt == nil { $0.startedAt = Date() }
                $0.endedAt = Date()
            }
            run.status = .failed
            return [.nodeFailed(nodeID: def.id, reason: reason)]
        }
    }
```

Then in `workflowEffect`, replace the inline `fail(_:)` closure and its two call sites with
`handleFailure`. The method becomes:

```swift
    private func workflowEffect(for def: NodeDef, resolved: ParamSet) -> [EngineEffect] {
        let ref = def.workflowRef ?? ""
        let maxDepth = resolved.maxDepth ?? 2
        if depth + 1 > maxDepth {
            return handleFailure(def, resolved: resolved, reason: "maxDepth \(maxDepth) exceeded")
        }
        if chain.contains(ref) {
            return handleFailure(def, resolved: resolved, reason: "workflow '\(ref)' would recurse (cycle)")
        }
        let childRunID = childRunIDFactory()
        childRunToNode[childRunID] = def.id
        let vars = resolveVars(for: def)
        var inputs: [String: String] = [:]
        for (key, template) in def.with { inputs[key] = applyVars(template, vars) }
        run.update(def.id) {
            $0.status = .running; $0.startedAt = Date(); $0.attempts += 1
            $0.resolvedParams = resolved; $0.childRunID = childRunID
        }
        return [.startSubRun(SubRunLaunch(parentNodeID: def.id, childRunID: childRunID,
                                          workflowRef: ref, inputs: inputs,
                                          depth: depth + 1, chain: chain + [ref],
                                          workingDirectory: projectRoot.path))]
    }
```

Then in `handle(_:)`, replace the `.subRunFinished` arm's failure branch. The whole case becomes:

```swift
        case .subRunFinished(let childRunID, let success):
            guard let nodeID = childRunToNode[childRunID] else { return [] }
            guard run.nodeRun(id: nodeID)?.status == .running else { return [] }
            childRunToNode[childRunID] = nil
            if success { return onCompleted(nodeID: nodeID) }
            guard let def = node(nodeID) else { return [] }
            let resolved = run.nodeRun(id: nodeID)?.resolvedParams ?? ParamSet()
            let effects = handleFailure(def, resolved: resolved, reason: "nested workflow failed")
            // Skip left the run running with a newly-skipped node — advance to propagate + finalize.
            // Halt set run.status = .failed (advance no-ops). Retry returns a fresh .startSubRun.
            return run.status == .running ? effects + advance() : effects
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `swift test --filter WorkflowEngineTests`
Expected: PASS — the three new tests + all prior engine tests (the default-halt path is unchanged, so
`testSubRunFinishedFailureFailsNode` etc. still pass).

- [ ] **Step 5: Full suite**

Run: `swift test`
Expected: all pass (231 = 228 + 3 new).

- [ ] **Step 6: Commit**

```bash
git add Sources/HelmCore/Workflow/WorkflowEngine.swift Tests/HelmCoreTests/Workflow/WorkflowEngineTests.swift
git commit -m "feat(workflow): onFailure halt/retry/skip funnel for .workflow node failures"
```

---

## Task 3: Manager treats `completedWithSkips` as terminal success

**Files:**
- Modify: `Sources/HelmCore/Workflow/WorkflowManager.swift` (`notifyParentIfTerminal`)
- Test: `Tests/HelmCoreTests/Workflow/WorkflowManagerTests.swift`

- [ ] **Step 1: Write the failing test**

Add to `WorkflowManagerTests.swift`:

```swift
    func testNestedRunCompletedWithSkipsCompletesParent() {
        // mid runs a .workflow node "step" that references a non-existent workflow with skip policy,
        // so mid ends .completedWithSkips — which must still complete outer's "build" node.
        let mid = WorkflowDocument(name: "mid", nodes: [
            NodeDef(id: "step", type: .workflow, recipe: Recipe(),
                    params: ParamSet(onFailure: .skip), workflowRef: "ghost", with: [:])])
        let outer = WorkflowDocument(name: "outer", nodes: [
            NodeDef(id: "build", type: .workflow, recipe: Recipe(), workflowRef: "mid", with: [:]),
            NodeDef(id: "ship", needs: ["build"], recipe: Recipe(promptTemplate: "ship")),
        ])
        let launcher = FakeSessionLauncher(projectRoot: root)
        let manager = WorkflowManager(launcher: launcher,
                                      workflowResolver: { $0 == "mid" ? mid : nil })  // "ghost" → nil
        let runID = manager.startRun(document: outer, projectRoot: root, inputs: [:])
        let midID = manager.run(id: runID)!.nodeRun(id: "build")!.childRunID!
        XCTAssertEqual(manager.run(id: midID)?.status, .completedWithSkips)
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "build")?.status, .succeeded)
        XCTAssertTrue(launcher.launches.contains { $0.nodeID == "ship" })
    }
```

- [ ] **Step 2: Run it to verify it fails**

Run: `swift test --filter WorkflowManagerTests.testNestedRunCompletedWithSkipsCompletesParent`
Expected: FAIL — `notifyParentIfTerminal` doesn't recognize `.completedWithSkips` as terminal, so mid
never reports to build; build stays `.running` and `ship` never launches.

- [ ] **Step 3: Recognize `completedWithSkips` in `notifyParentIfTerminal`**

In `Sources/HelmCore/Workflow/WorkflowManager.swift`, replace the guard + notify in
`notifyParentIfTerminal`. The method becomes:

```swift
    private func notifyParentIfTerminal(runID: UUID) {
        guard let run = run(id: runID),
              run.status == .succeeded || run.status == .failed
                || run.status == .cancelled || run.status == .completedWithSkips,
              let parent = subRunParent[runID] else { return }
        // Clear the link BEFORE recursing: interpret() tail-calls notifyParentIfTerminal again,
        // so a cascading failure must not re-fire .subRunFinished for this same child.
        subRunParent[runID] = nil
        guard let parentEngine = engines[parent.parentRunID] else { return }
        let ok = run.status == .succeeded || run.status == .completedWithSkips
        interpret(parentEngine.handle(.subRunFinished(childRunID: runID, success: ok)),
                  runID: parent.parentRunID)
    }
```

- [ ] **Step 4: Run the test to verify it passes**

Run: `swift test --filter WorkflowManagerTests`
Expected: PASS — the new test + all prior manager tests (cancel/rehydrate/hide guards on
`.running`/`.paused` are unaffected by the new terminal status).

- [ ] **Step 5: Build + full suite**

Run: `swift build && swift test`
Expected: `Build complete!` and all pass (232 = 231 + 1 new).

- [ ] **Step 6: Commit**

```bash
git add Sources/HelmCore/Workflow/WorkflowManager.swift Tests/HelmCoreTests/Workflow/WorkflowManagerTests.swift
git commit -m "feat(workflow): manager treats completedWithSkips as terminal success for nested runs"
```

---

## Self-Review (completed by plan author)

**Spec coverage:**
- §1 failure funnel (handleFailure: halt/retry/skip; both call sites) → Task 2.
- §2 skip cascade + `completedWithSkips` (propagateSkips, finalizeIfDone, new RunStatus) → Task 1
  (scaffolding, behavior-preserving) + Task 2 (produces skips).
- §3 advance terminal refactor + array-return + the `.subRunFinished` `+ advance()` continuation →
  Task 1 (advance/arrays) + Task 2 (continuation).
- §4 effect-shape refactor + `RunStatus.completedWithSkips` → Task 1.
- §5 manager `completedWithSkips` terminal + success mapping → Task 3.
- §6 UI (`runColor` case) → Task 1; node `.skipped` glyph already present in `WorkflowStatus`
  (`color`/`label` already handle `.skipped`), verified in Task 1 Step 4.
- §"known limitations" (retry supersedes child link; deterministic guards) — no task; documented,
  accepted.
- Testing matrix (retry-then-halt, retry-then-succeed, skip+cascade+completedWithSkips, halt
  default unchanged, manager completedWithSkips→parent) → Tasks 2 + 3.

**Placeholder scan:** none — every code step is complete; every run step names an exact command +
expected output. The UI grep in Task 1 Step 4 targets the one known exhaustive switch (`runColor`)
with a concrete case to add.

**Type consistency:** `handleFailure(_:resolved:reason:) -> [EngineEffect]`, `propagateSkips()`,
`finalizeIfDone() -> [EngineEffect]`, `launchEffect(for:) -> [EngineEffect]`,
`workflowEffect(for:resolved:) -> [EngineEffect]`, and `RunStatus.completedWithSkips` are used
identically across Tasks 1-3. `node(_:)` (existing `private func node(_ id:) -> NodeDef?`) is reused
in the `.subRunFinished` arm. `ParamSet(onFailure:)` and `OnFailure.retry`/`.skip` are the existing
model types.
