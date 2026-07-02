# Workflow step system prompt + task-id completion contract — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Every workflow node launches with an appended system prompt that carries its task id (= the existing completion token) and a forceful mandate to call `helm_complete`, and `helm_complete` requires a `task_id` argument the shim validates against `HELM_TOKEN`.

**Architecture:** The pure `WorkflowEngine` builds the system prompt and threads it through `NodeLaunch`; `SessionManager` renders it as `--append-system-prompt`; the Python completion-MCP shim is extracted from the untestable `Helm` app target into a pure `HelmCore` generator (`CompletionMCPScript`) so it can be unit-tested, and gains a required `task_id` that it validates locally before signalling Helm.

**Tech Stack:** Swift 6 package (Swift 5 language mode), XCTest, `HelmCore` library + `Helm` executable targets, a generated Python 3 stdio MCP server.

**Spec:** `docs/superpowers/specs/2026-07-02-workflow-step-system-prompt-and-taskid-contract-design.md`

---

## File Structure

- `Sources/HelmCore/Workflow/SessionLauncher.swift` — add `systemPrompt` to `NodeLaunch`.
- `Sources/HelmCore/Workflow/WorkflowEngine.swift` — `buildSystemPrompt`, wire into `launchEffect`, change `buildPrompt` suffix.
- `Sources/HelmCore/Services/SessionManager.swift` — `makeNewSessionLaunch(systemPrompt:)` → `--append-system-prompt`.
- `Sources/HelmCore/Workflow/CompletionMCPScript.swift` — **new** pure generator of the shim's Python source (task_id schema + validation).
- `Sources/Helm/TerminalSessionLauncher.swift` — pass `nodeLaunch.systemPrompt` through.
- `Sources/Helm/HookBridge.swift` — write `CompletionMCPScript.python`; delete inline `completionScriptContents()`.
- `Tests/HelmCoreTests/Workflow/WorkflowEngineTests.swift` — rewrite the completion-tool test.
- `Tests/HelmCoreTests/Workflow/SessionLaunchInjectionTests.swift` — add `--append-system-prompt` tests.
- `Tests/HelmCoreTests/Workflow/CompletionMCPScriptTests.swift` — **new** string + python round-trip tests.

---

## Task 1: `NodeLaunch.systemPrompt` + engine builds the contract

**Files:**
- Modify: `Sources/HelmCore/Workflow/SessionLauncher.swift:5-19`
- Modify: `Sources/HelmCore/Workflow/WorkflowEngine.swift:116-146`
- Test: `Tests/HelmCoreTests/Workflow/WorkflowEngineTests.swift:119-126`

- [ ] **Step 1: Rewrite the existing engine test to assert the system prompt**

Replace the whole `testLaunchPromptAsksForCompletionTool()` method (currently at `WorkflowEngineTests.swift:119-126`) with:

```swift
    func testLaunchCarriesSystemPromptMandateAndTaskId() {
        let engine = WorkflowEngine(document: doc(specGate: .auto), runID: UUID(),
                                    projectRoot: root, inputs: ["feature": "x"],
                                    completionTokenFactory: { "TOKEN-123" })
        let specLaunch = engine.start().compactMap { if case .launch(let l) = $0 { l } else { nil } }.first!
        XCTAssertEqual(specLaunch.completionToken, "TOKEN-123")
        // Task id (= completion token) is surfaced to the model in the system prompt,
        // with a forceful, unmissable mandate to call helm_complete.
        XCTAssertTrue(specLaunch.systemPrompt.contains("TOKEN-123"))
        XCTAssertTrue(specLaunch.systemPrompt.contains("helm_complete"))
        XCTAssertTrue(specLaunch.systemPrompt.contains("task_id=\"TOKEN-123\""))
        XCTAssertTrue(specLaunch.systemPrompt.uppercased().contains("MUST"))
        // The old soft suffix is gone; the user prompt keeps only a short reminder.
        XCTAssertFalse(specLaunch.prompt.contains("call the `helm_complete` tool to signal completion"))
        XCTAssertTrue(specLaunch.prompt.contains("Remember"))
        XCTAssertTrue(specLaunch.prompt.contains("helm_complete"))
        XCTAssertEqual(engine.run.nodeRun(id: "spec")?.completionToken, "TOKEN-123")
    }
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `swift test --filter WorkflowEngineTests.testLaunchCarriesSystemPromptMandateAndTaskId`
Expected: FAIL — `value of type 'NodeLaunch' has no member 'systemPrompt'` (compile error).

- [ ] **Step 3: Add `systemPrompt` to `NodeLaunch`**

In `Sources/HelmCore/Workflow/SessionLauncher.swift`, replace the struct body (lines 5-19) with:

```swift
public struct NodeLaunch: Sendable, Equatable {
    public var nodeID: String
    public var sessionID: String          // pre-assigned UUID string
    public var prompt: String
    public var systemPrompt: String       // appended via `--append-system-prompt`
    public var params: ParamSet           // fully resolved
    public var workingDirectory: String
    public var completionToken: String

    public init(nodeID: String, sessionID: String, prompt: String, systemPrompt: String = "",
                params: ParamSet, workingDirectory: String, completionToken: String) {
        self.nodeID = nodeID; self.sessionID = sessionID; self.prompt = prompt
        self.systemPrompt = systemPrompt
        self.params = params; self.workingDirectory = workingDirectory
        self.completionToken = completionToken
    }
}
```

- [ ] **Step 4: Build the system prompt in the engine and update the user-prompt suffix**

In `Sources/HelmCore/Workflow/WorkflowEngine.swift`, replace `launchEffect(for:)` (lines 116-130) with:

```swift
    private func launchEffect(for def: NodeDef) -> EngineEffect {
        let sessionID = nextSessionID()
        sessionToNode[sessionID] = def.id
        let resolved = resolver.resolve(layers: [def.params, document.defaults])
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
```

Then, in the same file, change the final line of `buildPrompt(for:completionToken:)` (line 144) from:

```swift
        prompt += "\n\nWhen this task is fully complete, call the `helm_complete` tool to signal completion."
```

to:

```swift
        prompt += "\n\nRemember: end this step by calling the `helm_complete` tool with your task_id (given in your system prompt)."
```

Finally, add `buildSystemPrompt` immediately after `buildPrompt` (after line 146, before `private func node`):

```swift
    /// The mandatory workflow contract, appended to Claude Code's default system prompt.
    /// Carries the node's task id (= its completion token) and forces the run's only
    /// exit — the `helm_complete` tool call — so a node reliably reaches its end state.
    private func buildSystemPrompt(for def: NodeDef, completionToken token: String) -> String {
        """
        You are running as an automated step in a Helm workflow. Your task id for this \
        step is `\(token)`. This step does not end until you call the `helm_complete` tool \
        with task_id="\(token)". You MUST call it exactly once, as your final action, after \
        the task is fully complete — do not stop, yield, or hand back control without calling it.
        """
    }
```

- [ ] **Step 5: Run the test to verify it passes**

Run: `swift test --filter WorkflowEngineTests.testLaunchCarriesSystemPromptMandateAndTaskId`
Expected: PASS.

- [ ] **Step 6: Run the full engine + manager suites to catch fallout**

Run: `swift test --filter WorkflowEngineTests && swift test --filter WorkflowManagerTests`
Expected: PASS (no other test asserts the old suffix — verified: only `WorkflowEngineTests` referenced it).

- [ ] **Step 7: Commit**

```bash
git add Sources/HelmCore/Workflow/SessionLauncher.swift Sources/HelmCore/Workflow/WorkflowEngine.swift Tests/HelmCoreTests/Workflow/WorkflowEngineTests.swift
git commit -m "feat(workflow): engine builds per-node system prompt with task id + helm_complete mandate"
```

---

## Task 2: Render the system prompt as `--append-system-prompt`

**Files:**
- Modify: `Sources/HelmCore/Services/SessionManager.swift:76-95`
- Modify: `Sources/Helm/TerminalSessionLauncher.swift:41-48`
- Test: `Tests/HelmCoreTests/Workflow/SessionLaunchInjectionTests.swift`

- [ ] **Step 1: Write the failing tests**

In `Tests/HelmCoreTests/Workflow/SessionLaunchInjectionTests.swift`, add these two methods inside the class (after `testOmittedSessionIDStillMintsALoweredUUID`):

```swift
    func testAppendSystemPromptFlagIncludedWhenProvided() {
        let sm = manager()
        let launch = sm.makeNewSessionLaunch(
            project: Project(name: "p", path: "/tmp/p"),
            prompt: "hi", systemPrompt: "CONTRACT", sessionID: "s1")
        let args = try! XCTUnwrap(launch?.arguments)
        let idx = try! XCTUnwrap(args.firstIndex(of: "--append-system-prompt"))
        XCTAssertEqual(args[idx + 1], "CONTRACT")
        // The flag must precede the positional prompt.
        XCTAssertLessThan(idx, try! XCTUnwrap(args.firstIndex(of: "hi")))
    }

    func testAppendSystemPromptFlagOmittedWhenNilOrBlank() {
        let sm = manager()
        let launch = sm.makeNewSessionLaunch(
            project: Project(name: "p", path: "/tmp/p"), prompt: "hi")
        XCTAssertFalse(try! XCTUnwrap(launch?.arguments).contains("--append-system-prompt"))
    }
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `swift test --filter SessionLaunchInjectionTests.testAppendSystemPromptFlagIncludedWhenProvided`
Expected: FAIL — `extra argument 'systemPrompt' in call` (compile error).

- [ ] **Step 3: Add the `systemPrompt` parameter and flag**

In `Sources/HelmCore/Services/SessionManager.swift`, change the `makeNewSessionLaunch` signature (lines 76-83) to add `systemPrompt` after `prompt`:

```swift
    public func makeNewSessionLaunch(
        project: Project,
        prompt: String? = nil,
        systemPrompt: String? = nil,
        model: String? = nil,
        permissionMode: PermissionMode = .default,
        mcpConfigPath: String? = nil,
        sessionID: String? = nil
    ) -> SessionLaunch? {
```

Then, in the same method, insert the flag immediately after the `permissionMode` block (after line 92, before the `if let prompt` block at line 93):

```swift
        if let systemPrompt, !systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            args.append(contentsOf: ["--append-system-prompt", systemPrompt])
        }
```

- [ ] **Step 4: Thread it through the real launcher**

In `Sources/Helm/TerminalSessionLauncher.swift`, update the `makeNewSessionLaunch` call (lines 41-48) to pass the system prompt:

```swift
        guard let launch = sessions.makeNewSessionLaunch(
            project: project,
            prompt: nodeLaunch.prompt,
            systemPrompt: nodeLaunch.systemPrompt,
            model: nodeLaunch.params.model,
            permissionMode: nodeLaunch.params.permissionMode?.sessionMode ?? .default,
            mcpConfigPath: mcpConfigPath,
            sessionID: nodeLaunch.sessionID
        ) else {
```

- [ ] **Step 5: Run the tests to verify they pass**

Run: `swift test --filter SessionLaunchInjectionTests`
Expected: PASS (all four methods).

- [ ] **Step 6: Commit**

```bash
git add Sources/HelmCore/Services/SessionManager.swift Sources/Helm/TerminalSessionLauncher.swift Tests/HelmCoreTests/Workflow/SessionLaunchInjectionTests.swift
git commit -m "feat(workflow): pass node system prompt to claude via --append-system-prompt"
```

---

## Task 3: Extract the shim into `HelmCore` with a required, validated `task_id`

**Files:**
- Create: `Sources/HelmCore/Workflow/CompletionMCPScript.swift`
- Test: `Tests/HelmCoreTests/Workflow/CompletionMCPScriptTests.swift`

- [ ] **Step 1: Write the failing string-content test**

Create `Tests/HelmCoreTests/Workflow/CompletionMCPScriptTests.swift`:

```swift
import XCTest
@testable import HelmCore

final class CompletionMCPScriptTests: XCTestCase {
    func testSchemaRequiresTaskId() {
        let s = CompletionMCPScript.python
        XCTAssertTrue(s.contains("\"required\": [\"task_id\"]"))
        XCTAssertTrue(s.contains("\"task_id\""))
        XCTAssertTrue(s.contains("\"additionalProperties\": False"))
    }

    func testShimValidatesTaskIdAgainstToken() {
        let s = CompletionMCPScript.python
        XCTAssertTrue(s.contains("task_id != TOKEN"))
        XCTAssertTrue(s.contains("task_id mismatch"))
        // On mismatch it must NOT signal completion.
        XCTAssertTrue(s.contains("\"isError\": True"))
    }
}
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `swift test --filter CompletionMCPScriptTests.testSchemaRequiresTaskId`
Expected: FAIL — `cannot find 'CompletionMCPScript' in scope` (compile error).

- [ ] **Step 3: Create the generator with the upgraded shim**

Create `Sources/HelmCore/Workflow/CompletionMCPScript.swift`:

```swift
import Foundation

/// The source of the `helm_complete` stdio MCP server (newline-delimited JSON-RPC),
/// generated as text so the app installer (`HookBridge`) and unit tests share one
/// definition. The tool now REQUIRES a `task_id` argument; the shim validates it
/// against the baked-in `HELM_TOKEN` and only POSTs the token to Helm's
/// `/internal/complete` endpoint on a match, so the model must explicitly and
/// correctly name the task it is completing.
public enum CompletionMCPScript {
    public static let python: String = """
        #!/usr/bin/env python3
        # Helm workflow completion MCP server (stdio, newline-delimited JSON-RPC).
        import sys, json, os, urllib.request
        TOKEN = os.environ.get("HELM_TOKEN", "")
        PORT = os.environ.get("HELM_PORT", "8765")
        PAIRING = os.environ.get("HELM_PAIRING", "")
        TOOL = {
            "name": "helm_complete",
            "description": "End the current Helm workflow step. Pass task_id exactly as given in your instructions.",
            "inputSchema": {
                "type": "object",
                "properties": {"task_id": {"type": "string", "description": "The task id given in your instructions."}},
                "required": ["task_id"],
                "additionalProperties": False,
            },
        }
        def send(obj):
            sys.stdout.write(json.dumps(obj) + "\\n"); sys.stdout.flush()
        def ok(mid, res):
            send({"jsonrpc": "2.0", "id": mid, "result": res})
        def post_complete():
            try:
                body = json.dumps({"token": TOKEN}).encode()
                req = urllib.request.Request(
                    "http://127.0.0.1:" + PORT + "/internal/complete", data=body,
                    headers={"Content-Type": "application/json", "x-helm-token": PAIRING})
                urllib.request.urlopen(req, timeout=5)
                return True
            except Exception:
                return False
        def main():
            for line in sys.stdin:
                line = line.strip()
                if not line:
                    continue
                try:
                    msg = json.loads(line)
                except Exception:
                    continue
                method = msg.get("method"); mid = msg.get("id")
                if method == "initialize":
                    ok(mid, {"protocolVersion": msg.get("params", {}).get("protocolVersion", "2025-06-18"),
                             "capabilities": {"tools": {}},
                             "serverInfo": {"name": "helm", "version": "1.0.0"}})
                elif method == "tools/list":
                    ok(mid, {"tools": [TOOL]})
                elif method == "tools/call":
                    params = msg.get("params", {})
                    name = params.get("name")
                    if name == "helm_complete":
                        task_id = (params.get("arguments") or {}).get("task_id", "")
                        if task_id != TOKEN:
                            ok(mid, {"content": [{"type": "text",
                                "text": "task_id mismatch — call helm_complete with task_id='" + TOKEN + "'"}],
                                "isError": True})
                        else:
                            done = post_complete()
                            text = "recorded" if done else "could not reach Helm (it may not be running)"
                            ok(mid, {"content": [{"type": "text", "text": text}]})
                    else:
                        ok(mid, {"content": [{"type": "text", "text": "unknown tool"}], "isError": True})
                elif mid is not None:
                    send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": "method not found"}})
            return 0
        if __name__ == "__main__":
            sys.exit(main())
        """
}
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `swift test --filter CompletionMCPScriptTests`
Expected: PASS (both string tests).

- [ ] **Step 5: Commit**

```bash
git add Sources/HelmCore/Workflow/CompletionMCPScript.swift Tests/HelmCoreTests/Workflow/CompletionMCPScriptTests.swift
git commit -m "feat(workflow): add HelmCore CompletionMCPScript with required, validated task_id"
```

---

## Task 4: Behavioral round-trip test of the shim (best-effort, python3-gated)

**Files:**
- Test: `Tests/HelmCoreTests/Workflow/CompletionMCPScriptTests.swift`

- [ ] **Step 1: Add the round-trip test**

Append these helpers + test to the `CompletionMCPScriptTests` class in `Tests/HelmCoreTests/Workflow/CompletionMCPScriptTests.swift`:

```swift
    /// Runs the shim under python3, feeding newline-delimited JSON-RPC on stdin and
    /// returning stdout. Returns nil when python3 is unavailable (test skips itself).
    private func runShim(requests: [String], token: String) -> String? {
        guard ProcessRunner.run(executable: "/usr/bin/env",
                                arguments: ["python3", "--version"]).succeeded else { return nil }
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("helm-shim-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("helm-complete-mcp.py")
        try? CompletionMCPScript.python.write(to: script, atomically: true, encoding: .utf8)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        proc.arguments = ["python3", script.path]
        // Port 1 has nothing listening, so a validated call's POST fails and returns
        // "could not reach Helm" — which still proves validation was passed.
        proc.environment = ["HELM_TOKEN": token, "HELM_PORT": "1", "HELM_PAIRING": "pair"]
        let inPipe = Pipe(); let outPipe = Pipe()
        proc.standardInput = inPipe; proc.standardOutput = outPipe
        try? proc.run()
        inPipe.fileHandleForWriting.write(Data((requests.joined(separator: "\n") + "\n").utf8))
        try? inPipe.fileHandleForWriting.close()
        let out = outPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return String(data: out, encoding: .utf8)
    }

    func testRoundTripListsTaskIdSchemaAndRejectsWrongId() throws {
        let list = #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#
        let wrong = #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"helm_complete","arguments":{"task_id":"WRONG"}}}"#
        guard let out = runShim(requests: [list, wrong], token: "TOKEN-XYZ") else {
            throw XCTSkip("python3 not available")
        }
        XCTAssertTrue(out.contains("\"required\""), out)
        XCTAssertTrue(out.contains("task_id"), out)
        // Wrong id → isError, and it names the correct id to retry with.
        XCTAssertTrue(out.contains("task_id mismatch"), out)
        XCTAssertTrue(out.contains("TOKEN-XYZ"), out)
    }

    func testRoundTripAcceptsMatchingId() throws {
        let call = #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"helm_complete","arguments":{"task_id":"TOKEN-XYZ"}}}"#
        guard let out = runShim(requests: [call], token: "TOKEN-XYZ") else {
            throw XCTSkip("python3 not available")
        }
        // Matching id passes validation (no mismatch); the POST then fails to the dead
        // port, so we see the reach-Helm message — proof it got past validation.
        XCTAssertFalse(out.contains("task_id mismatch"), out)
        XCTAssertTrue(out.contains("could not reach Helm"), out)
    }
```

- [ ] **Step 2: Run the round-trip tests**

Run: `swift test --filter CompletionMCPScriptTests`
Expected: PASS — all four tests, or `testRoundTrip*` self-skip if python3 is absent (they will pass on macOS where `/usr/bin/env python3` resolves).

- [ ] **Step 3: Commit**

```bash
git add Tests/HelmCoreTests/Workflow/CompletionMCPScriptTests.swift
git commit -m "test(workflow): python round-trip verifying task_id schema + validation in the shim"
```

---

## Task 5: Rewire `HookBridge` to the shared generator + full build/test gate

**Files:**
- Modify: `Sources/Helm/HookBridge.swift:27-32, 128-187`

- [ ] **Step 1: Point `install` at the shared generator**

In `Sources/Helm/HookBridge.swift`, change the completion-script write inside `install(token:port:)` (line 30) from:

```swift
        try? completionScriptContents().write(to: scriptCompletionURL, atomically: true, encoding: .utf8)
```

to:

```swift
        try? CompletionMCPScript.python.write(to: scriptCompletionURL, atomically: true, encoding: .utf8)
```

- [ ] **Step 2: Delete the now-duplicated inline generator**

In the same file, delete the entire `completionScriptContents()` function (the doc comment at line 128-129 plus `private static func completionScriptContents() -> String { … }` at lines 130-187). `HookBridge` already `import HelmCore` (line 2), so `CompletionMCPScript` resolves.

- [ ] **Step 3: Build the whole package (both targets compile)**

Run: `swift build`
Expected: `Build complete!` — confirms `HookBridge` (Helm target) resolves `CompletionMCPScript` and `TerminalSessionLauncher` compiles against the new `makeNewSessionLaunch` signature.

- [ ] **Step 4: Run the full test suite**

Run: `swift test`
Expected: PASS — all pre-existing tests plus the new engine, injection, and shim tests. No test still references the removed suffix `"call the \`helm_complete\` tool to signal completion"`.

- [ ] **Step 5: Commit**

```bash
git add Sources/Helm/HookBridge.swift
git commit -m "refactor(workflow): HookBridge installs shared CompletionMCPScript (single source of truth)"
```

---

## Self-Review (completed by plan author)

**Spec coverage:**
- Spec A (per-node system prompt with task id + mandate) → Task 1.
- Spec B (`--append-system-prompt` threading, defaulted so other callers untouched; suffix replaced) → Task 1 (suffix) + Task 2 (flag + launcher).
- Spec C (`task_id` required + shim validation, `isError` retry on mismatch, unchanged env/routing/allow-list) → Task 3 (schema+validation) + Task 4 (behavioral proof).
- Spec "no migration / HookBridge rewrite on launch" → Task 5 (single source of truth; the extraction keeps `HookBridge.install` rewriting the script each launch).
- Spec testing items 1-4 → Tasks 1, 2, 3, 4 respectively; fixture note (no test constructs `NodeLaunch` directly; the added `systemPrompt` init default keeps `StubSessionLauncher`/`FakeSessionLauncher` compiling) verified.

**Placeholder scan:** none — every code step shows complete code; every run step names an exact command + expected output.

**Type consistency:** `systemPrompt: String` (NodeLaunch, non-optional, default `""`) vs `systemPrompt: String?` (SessionManager param, defaulted `nil`) is intentional — the engine always supplies a value; the CLI builder treats empty/blank as "omit the flag". `CompletionMCPScript.python` is referenced identically in the test, `HookBridge`, and its definition. `makeNewSessionLaunch` label order (`project, prompt, systemPrompt, model, permissionMode, mcpConfigPath, sessionID`) matches every call site updated in Tasks 2 and 5.
