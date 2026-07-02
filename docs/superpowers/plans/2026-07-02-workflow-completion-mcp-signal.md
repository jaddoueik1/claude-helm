# Workflow Completion via MCP Tool — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the transcript-sentinel completion signal with a direct `helm_complete` MCP tool call keyed by a per-node token.

**Architecture:** Each workflow session gets a one-tool stdio MCP server (`helm-complete-mcp.py`) with the node's completion token baked into its env. The model calls `helm_complete`; the shim POSTs the token to Helm's always-on local server (`POST /internal/complete`); `WorkflowManager.completeByToken(_:)` maps token → running node and drives the existing `.sessionCompleted` engine event. The pure engine is unchanged except for the prompt instruction. The old `WorkflowSentinel` / `CompletionProbe` / `sessionStopped` machinery is deleted.

**Tech Stack:** Swift (SwiftPM: `HelmCore` library + `Helm` app target), XCTest, Swifter (embedded HTTP), a small Python stdio MCP shim. Spec: `docs/superpowers/specs/2026-07-02-workflow-completion-mcp-signal-design.md`.

**Branch:** `feat/workflow-completion-mcp-signal` (already based on the committed transport fix). Work here.

**Ordering rationale:** Tasks are ordered so the build + test suite stay green at every commit — `completeByToken` is added first (Task 1), all tests migrate onto it (Task 2), and only then is the old machinery removed (Task 3). Host + shim wiring (Tasks 4–5) are app-target changes verified by `swift build`, then a real run (Task 6).

---

## File Structure

**Modify:**
- `Sources/HelmCore/Workflow/WorkflowManager.swift` — add `completeByToken`; later remove `probe` + `sessionStopped`.
- `Sources/HelmCore/Workflow/WorkflowEngine.swift:132-146` — `buildPrompt` instruction change.
- `Sources/Helm/RemoteServer.swift` — add `POST /internal/complete` route; drop the `handleHookEvent` call in the attention route.
- `Sources/Helm/AppState.swift` — add `handleWorkflowComplete`; remove `handleHookEvent`; wire `launcher.mcpConfigProvider`.
- `Sources/Helm/TerminalSessionLauncher.swift` — add `mcpConfigProvider`; pass `mcpConfigPath`.
- `Sources/Helm/HookBridge.swift` — write `helm-complete-mcp.py`; add `writeCompletionMCPConfig`; add `permissions.allow` to settings.
- Tests: `WorkflowManagerTests.swift`, `WorkflowGoldenRunTests.swift`, `StubSessionLauncher.swift` — migrate to `completeByToken`.

**Create:**
- (none as Swift files) — `helm-complete-mcp.py` is emitted as a string literal from `HookBridge`, not committed as a standalone script.

**Delete:**
- `Sources/HelmCore/Workflow/WorkflowSentinel.swift`
- `Sources/HelmCore/Workflow/CompletionProbe.swift`
- `Tests/HelmCoreTests/Workflow/CompletionProbeTests.swift`

---

## Task 1: `WorkflowManager.completeByToken` (add alongside the old path)

**Files:**
- Modify: `Sources/HelmCore/Workflow/WorkflowManager.swift`
- Test: `Tests/HelmCoreTests/Workflow/WorkflowManagerTests.swift`

- [ ] **Step 1: Write the failing test**

Add this method to `WorkflowManagerTests` (after `testStopWithoutSentinelWaits_thenCompletesWhenSentinelAppears`):

```swift
    func testCompleteByTokenAdvancesRun_andIgnoresUnknownToken() throws {
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = ["spec": ["spec.md"], "plan": ["plan.md"]]
        let manager = WorkflowManager(launcher: launcher)
        let runID = manager.startRun(document: doc(), projectRoot: root, inputs: ["feature": "x"])
        let specToken = launcher.launches[0].completionToken

        // Unknown/stale token → harmless no-op.
        manager.completeByToken("no-such-token")
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "spec")?.status, .running)
        XCTAssertFalse(launcher.launches.contains { $0.nodeID == "plan" })

        // The node's real token → spec completes, plan launches.
        manager.completeByToken(specToken)
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "spec")?.status, .succeeded)
        XCTAssertTrue(launcher.launches.contains { $0.nodeID == "plan" })

        // Duplicate call for an already-completed node is ignored.
        manager.completeByToken(specToken)
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "spec")?.status, .succeeded)
    }
```

- [ ] **Step 2: Run test to verify it fails**

Run: `swift test --filter "WorkflowManagerTests/testCompleteByTokenAdvancesRun_andIgnoresUnknownToken"`
Expected: FAIL to compile — `value of type 'WorkflowManager' has no member 'completeByToken'`.

- [ ] **Step 3: Implement `completeByToken`**

In `Sources/HelmCore/Workflow/WorkflowManager.swift`, add this method right after `sessionStopped(sessionID:)` (currently ends at line 59):

```swift
    /// The workflow completion MCP tool fired for a node, identified by its unique
    /// completion token (delivered via `POST /internal/complete`). Advance the owning
    /// run. A call for an unknown/stale token — already-completed node, cancelled run,
    /// or a duplicate — is a harmless no-op (the engine ignores completions for a node
    /// that is not `.running`).
    public func completeByToken(_ token: String) {
        guard let entry = sessionInfo.first(where: { $0.value.token == token }),
              let engine = engines[entry.value.runID] else { return }
        interpret(engine.handle(.sessionCompleted(sessionID: entry.key)), runID: entry.value.runID)
    }
```

- [ ] **Step 4: Run test to verify it passes**

Run: `swift test --filter "WorkflowManagerTests/testCompleteByTokenAdvancesRun_andIgnoresUnknownToken"`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/HelmCore/Workflow/WorkflowManager.swift Tests/HelmCoreTests/Workflow/WorkflowManagerTests.swift
git commit -m "feat(workflow): add completeByToken (token-keyed node completion)"
```

---

## Task 2: Migrate all tests + StubSessionLauncher onto `completeByToken`

This decouples the tests from the probe/`sessionStopped` so Task 3 can delete them. After this task the suite still exercises `sessionStopped` nowhere.

**Files:**
- Modify: `Tests/HelmCoreTests/Workflow/StubSessionLauncher.swift`
- Modify: `Tests/HelmCoreTests/Workflow/WorkflowGoldenRunTests.swift`
- Modify: `Tests/HelmCoreTests/Workflow/WorkflowManagerTests.swift`

- [ ] **Step 1: Point `StubSessionLauncher` at `completeByToken`**

In `StubSessionLauncher.launch(_:)`, replace the completion call. Change:

```swift
        let sid = nodeLaunch.sessionID
        DispatchQueue.global().async { [weak self] in
            _ = ProcessRunner.run(executable: launch.executable,
                                  arguments: launch.arguments,
                                  currentDirectory: launch.workingDirectory,
                                  environment: launch.environment)
            DispatchQueue.main.async { self?.manager?.sessionStopped(sessionID: sid) }
        }
```

to:

```swift
        let token = nodeLaunch.completionToken
        DispatchQueue.global().async { [weak self] in
            _ = ProcessRunner.run(executable: launch.executable,
                                  arguments: launch.arguments,
                                  currentDirectory: launch.workingDirectory,
                                  environment: launch.environment)
            DispatchQueue.main.async { self?.manager?.completeByToken(token) }
        }
```

Also update the doc comment at the top of the file: change `and on exit calls `manager.sessionStopped` — the Stop hook's stand-in.` to `and on exit calls `manager.completeByToken` — the completion tool's stand-in.`

- [ ] **Step 2: Remove `AlwaysCompleteProbe` from the golden test**

In `WorkflowGoldenRunTests.swift`, delete the probe struct (lines 27-29):

```swift
    private struct AlwaysCompleteProbe: CompletionProbe {
        func sawCompletion(sessionID: String, token: String, projectRoot: URL) -> Bool { true }
    }
```

and change the manager construction from:

```swift
        let manager = WorkflowManager(launcher: launcher, probe: AlwaysCompleteProbe())
```

to:

```swift
        let manager = WorkflowManager(launcher: launcher)
```

- [ ] **Step 3: Migrate `WorkflowManagerTests` off the probe**

(a) Delete the `FakeCompletionProbe` class (lines 31-36).

(b) Replace the `drainStops` helper with a token-driven `drainCompletions`:

```swift
    /// Complete every launched-but-not-yet-completed session by its token — mirroring
    /// how the real `helm_complete` tool calls arrive.
    private func drainCompletions(_ manager: WorkflowManager, _ launcher: FakeSessionLauncher) {
        var done = Set<String>()
        while true {
            guard let next = launcher.launches.first(where: { !done.contains($0.sessionID) })
            else { break }
            done.insert(next.sessionID)
            manager.completeByToken(next.completionToken)
        }
    }
```

(c) In every test, replace `WorkflowManager(launcher: launcher, probe: probe)` with `WorkflowManager(launcher: launcher)`, delete the `let probe = FakeCompletionProbe()` lines, and rewrite the completion calls:

- `testFullRunSucceedsPersistsAndSubstitutesArtifactPath`: replace `drainStops(manager, launcher, probe)` with `drainCompletions(manager, launcher)`.
- `testManualGatePausesUntilApproved`: replace
  ```swift
        probe.completed.insert(launcher.launches[0].sessionID)
        manager.sessionStopped(sessionID: launcher.launches[0].sessionID)
  ```
  with
  ```swift
        manager.completeByToken(launcher.launches[0].completionToken)
  ```
  and replace `drainStops(manager, launcher, probe)` with `drainCompletions(manager, launcher)`.
- `testStopWithoutSentinelWaits_thenCompletesWhenSentinelAppears`: rename to `testCompletionAdvancesRunAndLaunchesNext` and rewrite the body to:
  ```swift
        let launcher = FakeSessionLauncher(projectRoot: root)
        launcher.artifactsToWrite = ["spec": ["spec.md"], "plan": ["plan.md"]]
        let manager = WorkflowManager(launcher: launcher)
        let runID = manager.startRun(document: doc(), projectRoot: root, inputs: ["feature": "x"])
        let specToken = launcher.launches[0].completionToken

        // Completion for spec advances the run and launches plan.
        manager.completeByToken(specToken)
        XCTAssertEqual(manager.run(id: runID)?.nodeRun(id: "spec")?.status, .succeeded)
        XCTAssertTrue(launcher.launches.contains { $0.nodeID == "plan" })
  ```
- `testCancelStopsAdvancementAndPersistsCancelled`: replace
  ```swift
        probe.completed.insert(launcher.launches[0].sessionID)
        manager.sessionStopped(sessionID: launcher.launches[0].sessionID)
  ```
  with
  ```swift
        manager.completeByToken(launcher.launches[0].completionToken)
  ```
- `testRehydratedRunCompletesOnStopAfterRelaunch`: rename to `testRehydratedRunCompletesOnTokenCallAfterRelaunch` and replace
  ```swift
        probe.completed.insert(specSession)
        manager.sessionStopped(sessionID: specSession)
  ```
  with
  ```swift
        manager.completeByToken("TOKEN-1")
  ```
  (`TOKEN-1` is the `completionToken` already set on the persisted spec `NodeRun` in that test). Also delete the now-unused `let probe = FakeCompletionProbe()` and its use, and the `probe.completed`-based assertions' setup lines.

- [ ] **Step 4: Run the full suite**

Run: `swift test`
Expected: PASS (same count as before this task; no test references `sessionStopped` or a probe fake anymore).

- [ ] **Step 5: Commit**

```bash
git add Tests/HelmCoreTests/Workflow/
git commit -m "test(workflow): drive completion via completeByToken instead of the probe"
```

---

## Task 3: Delete the sentinel/probe machinery + change the prompt

**Files:**
- Delete: `Sources/HelmCore/Workflow/WorkflowSentinel.swift`, `Sources/HelmCore/Workflow/CompletionProbe.swift`, `Tests/HelmCoreTests/Workflow/CompletionProbeTests.swift`
- Modify: `Sources/HelmCore/Workflow/WorkflowManager.swift`, `Sources/HelmCore/Workflow/WorkflowEngine.swift`

- [ ] **Step 1: Change the prompt instruction (failing build first)**

In `WorkflowEngine.buildPrompt` (`WorkflowEngine.swift:132-146`), replace the last line before `return prompt`:

```swift
        prompt += "\n\n" + WorkflowSentinel.instruction(token: completionToken)
```

with:

```swift
        prompt += "\n\nWhen this task is fully complete, call the `helm_complete` tool to signal completion."
```

The `completionToken` parameter stays (it still keys `NodeLaunch`); it is simply no longer written into the prompt.

- [ ] **Step 2: Remove the probe + `sessionStopped` from `WorkflowManager`**

In `WorkflowManager.swift`:

(a) Delete the stored property `private let probe: CompletionProbe`.

(b) Change the initializer from:
```swift
    public init(launcher: SessionLauncher,
                sessionIDFactory: @escaping () -> String = { UUID().uuidString.lowercased() },
                probe: CompletionProbe = TranscriptCompletionProbe()) {
        self.launcher = launcher
        self.sessionIDFactory = sessionIDFactory
        self.probe = probe
    }
```
to:
```swift
    public init(launcher: SessionLauncher,
                sessionIDFactory: @escaping () -> String = { UUID().uuidString.lowercased() }) {
        self.launcher = launcher
        self.sessionIDFactory = sessionIDFactory
    }
```

(c) Delete the entire `sessionStopped(sessionID:)` method (currently lines 52-59, the `/// The Stop hook fired…` block ending at the closing brace before `approveGate`).

- [ ] **Step 3: Delete the dead files**

Run:
```bash
git rm Sources/HelmCore/Workflow/WorkflowSentinel.swift \
       Sources/HelmCore/Workflow/CompletionProbe.swift \
       Tests/HelmCoreTests/Workflow/CompletionProbeTests.swift
```

- [ ] **Step 4: Verify build + full suite**

Run: `swift test`
Expected: PASS, clean build. If the compiler flags any remaining reference to `WorkflowSentinel`, `CompletionProbe`, `TranscriptCompletionProbe`, or `sessionStopped`, fix that reference (there should be none left after Tasks 2–3).

- [ ] **Step 5: Commit**

```bash
git add -A
git commit -m "refactor(workflow): remove sentinel/probe path; prompt asks for the helm_complete tool"
```

---

## Task 4: Host wiring — `/internal/complete` route + AppState

**Files:**
- Modify: `Sources/Helm/RemoteServer.swift`
- Modify: `Sources/Helm/AppState.swift`

- [ ] **Step 1: Add the `/internal/complete` route**

In `RemoteServer.routes()`, immediately after the `/internal/attention` route block (ends at line 304), add:

```swift
        // Called by the helm_complete MCP tool when a node's task is done.
        server["/internal/complete"] = { [weak self] request in
            guard let self, self.authorized(request) else {
                return RemoteServer.http(Data("forbidden".utf8), "text/plain", status: 403, reason: "Forbidden")
            }
            let d = ((try? JSONSerialization.jsonObject(with: Data(request.body))) as? [String: Any]) ?? [:]
            let token = d["token"] as? String ?? ""
            DispatchQueue.main.async { self.app?.handleWorkflowComplete(token: token) }
            return RemoteServer.http(Data("{\"ok\":true}".utf8), "application/json")
        }
```

- [ ] **Step 2: Drop the completion call from the attention route**

In the `/internal/attention` route (lines 300-303), remove the `handleHookEvent` line so only the notification remains. Change:

```swift
            DispatchQueue.main.async {
                self.app?.deliverAttention(title: title, body: body)
                self.app?.handleHookEvent(event: event, sessionID: d["session_id"] as? String ?? "")
            }
```

to:

```swift
            DispatchQueue.main.async {
                self.app?.deliverAttention(title: title, body: body)
            }
```

- [ ] **Step 3: Replace `handleHookEvent` with `handleWorkflowComplete` in AppState**

In `AppState.swift`, replace the `handleHookEvent` method (lines ~603-608, the `/// Called by RemoteServer when a Claude hook fires…` block) with:

```swift
    /// Called by `RemoteServer` when the helm_complete MCP tool fires for a node.
    /// The token uniquely identifies the running node; advance its workflow run.
    func handleWorkflowComplete(token: String) {
        guard !token.isEmpty else { return }
        workflows.completeByToken(token)
    }
```

- [ ] **Step 4: Verify build**

Run: `swift build`
Expected: `Build complete!` (pre-existing Swifter `@preconcurrency` warnings are fine). Then `swift test` — Expected: PASS (unchanged).

- [ ] **Step 5: Commit**

```bash
git add Sources/Helm/RemoteServer.swift Sources/Helm/AppState.swift
git commit -m "feat(app): /internal/complete route routes token completion to the workflow manager"
```

---

## Task 5: MCP shim + per-session config + permission allowlist + launcher wiring

**Files:**
- Modify: `Sources/Helm/HookBridge.swift`
- Modify: `Sources/Helm/TerminalSessionLauncher.swift`
- Modify: `Sources/Helm/AppState.swift`

- [ ] **Step 1: Add the completion shim + per-session config to `HookBridge`**

In `HookBridge.swift`, add these members (place `scriptCompletionURL` and `mcpDir` next to the existing `scriptURL`/`hooksDir` computed vars):

```swift
    static var scriptCompletionURL: URL { supportDir.appendingPathComponent("helm-complete-mcp.py") }
    static var mcpDir: URL { supportDir.appendingPathComponent("mcp", isDirectory: true) }
```

Extend `install(token:port:)` to also write the completion shim (add the one line before the settings write):

```swift
        try? completionScriptContents().write(to: scriptCompletionURL, atomically: true, encoding: .utf8)
```

Add the per-session config writer:

```swift
    /// Writes a per-session `--mcp-config` that exposes the one-tool `helm` MCP server
    /// with this node's completion token baked in. Returns the file path, or nil on failure.
    @discardableResult
    static func writeCompletionMCPConfig(sessionID: String, completionToken: String,
                                         pairingToken: String, port: UInt16) -> URL? {
        let config: [String: Any] = [
            "mcpServers": [
                "helm": [
                    "type": "stdio",
                    "command": "python3",
                    "args": [scriptCompletionURL.path],
                    "env": [
                        "HELM_TOKEN": completionToken,
                        "HELM_PORT": String(port),
                        "HELM_PAIRING": pairingToken,
                    ],
                ],
            ],
        ]
        try? FileManager.default.createDirectory(at: mcpDir, withIntermediateDirectories: true)
        guard let data = try? JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted])
        else { return nil }
        let url = mcpDir.appendingPathComponent("\(sessionID).json")
        do { try data.write(to: url, options: .atomic); return url } catch { return nil }
    }

    /// The stdio MCP server (newline-delimited JSON-RPC) exposing a single no-arg tool,
    /// `helm_complete`, which POSTs the baked-in token to Helm's /internal/complete.
    private static func completionScriptContents() -> String {
        """
        #!/usr/bin/env python3
        # Helm workflow completion MCP server (stdio, newline-delimited JSON-RPC).
        import sys, json, os, urllib.request
        TOKEN = os.environ.get("HELM_TOKEN", "")
        PORT = os.environ.get("HELM_PORT", "8765")
        PAIRING = os.environ.get("HELM_PAIRING", "")
        TOOL = {
            "name": "helm_complete",
            "description": "Call this when the current workflow task is fully complete.",
            "inputSchema": {"type": "object", "properties": {}, "additionalProperties": False},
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
                    name = msg.get("params", {}).get("name")
                    if name == "helm_complete":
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

- [ ] **Step 2: Allowlist the tool in the generated settings**

In `HookBridge.settingsContents()`, add a `permissions` block so the tool never prompts. Change the returned JSON from:

```swift
        return """
        {
          "hooks": {
            "SessionStart": [{ "hooks": [{ "type": "command", "command": "\(command)" }] }],
            "UserPromptSubmit": [{ "hooks": [{ "type": "command", "command": "\(command)" }] }],
            "Notification": [{ "hooks": [{ "type": "command", "command": "\(command)" }] }],
            "Stop": [{ "hooks": [{ "type": "command", "command": "\(command)" }] }]
          }
        }
        """
```

to:

```swift
        return """
        {
          "permissions": { "allow": ["mcp__helm__helm_complete"] },
          "hooks": {
            "SessionStart": [{ "hooks": [{ "type": "command", "command": "\(command)" }] }],
            "UserPromptSubmit": [{ "hooks": [{ "type": "command", "command": "\(command)" }] }],
            "Notification": [{ "hooks": [{ "type": "command", "command": "\(command)" }] }],
            "Stop": [{ "hooks": [{ "type": "command", "command": "\(command)" }] }]
          }
        }
        """
```

- [ ] **Step 3: Add `mcpConfigProvider` to the launcher and pass `mcpConfigPath`**

In `TerminalSessionLauncher.swift`, add a stored property next to `onLaunched`:

```swift
    /// Writes the per-session MCP config enabling the `helm_complete` tool and returns its
    /// path; nil launches without the tool (e.g. the local server isn't up yet).
    var mcpConfigProvider: ((_ sessionID: String, _ completionToken: String) -> String?)?
```

In `launch(_:)`, compute the path and pass it to `makeNewSessionLaunch`. Change:

```swift
        guard let launch = sessions.makeNewSessionLaunch(
            project: project,
            prompt: nodeLaunch.prompt,
            model: nodeLaunch.params.model,
            permissionMode: nodeLaunch.params.permissionMode?.sessionMode ?? .default,
            sessionID: nodeLaunch.sessionID
        ) else {
```

to:

```swift
        let mcpConfigPath = mcpConfigProvider?(nodeLaunch.sessionID, nodeLaunch.completionToken)
        guard let launch = sessions.makeNewSessionLaunch(
            project: project,
            prompt: nodeLaunch.prompt,
            model: nodeLaunch.params.model,
            permissionMode: nodeLaunch.params.permissionMode?.sessionMode ?? .default,
            mcpConfigPath: mcpConfigPath,
            sessionID: nodeLaunch.sessionID
        ) else {
```

- [ ] **Step 4: Wire the provider in AppState**

In `AppState.init()`, right after the existing `launcher.onLaunched = { … }` assignment (line 120-122), add:

```swift
        launcher.mcpConfigProvider = { [weak self] sessionID, completionToken in
            guard let self, let server = self.remoteServer else { return nil }
            return HookBridge.writeCompletionMCPConfig(
                sessionID: sessionID, completionToken: completionToken,
                pairingToken: server.token, port: server.port)?.path
        }
```

- [ ] **Step 5: Verify build + suite**

Run: `swift build && swift test`
Expected: `Build complete!` and all tests PASS.

- [ ] **Step 6: Commit**

```bash
git add Sources/Helm/HookBridge.swift Sources/Helm/TerminalSessionLauncher.swift Sources/Helm/AppState.swift
git commit -m "feat(app): per-session helm_complete MCP tool wiring (shim, config, allowlist)"
```

---

## Task 6: Real-run verification

No unit test can cover the shim ↔ Claude ↔ server round-trip; verify against a real workflow run.

- [ ] **Step 1: Build & launch the app**

Run: `swift run Helm` (or build in Xcode and run). Confirm it launches.

- [ ] **Step 2: Confirm the shim + settings were written**

Run:
```bash
ls "$HOME/Library/Application Support/Helm/helm-complete-mcp.py"
python3 -c "import json;print(json.load(open('$HOME/Library/Application Support/Helm/helm-hooks-settings.json'))['permissions'])"
```
Expected: the script exists; the permissions print shows `{'allow': ['mcp__helm__helm_complete']}`.

- [ ] **Step 3: Run the bundled `new-feature` workflow on a scratch project**

Start a run from the Workflows surface. Watch the first node (`spec`) session: when it finishes its task it should call `helm_complete` (visible as an MCP tool call in the session, no permission prompt). Confirm the node flips to `succeeded` and the next node (`plan`) launches automatically.

- [ ] **Step 4: Confirm a per-session MCP config was written with the token**

Run (replace `<sessionID>` with the spec node's session id from `.helm/runs/<run>/run.json`):
```bash
python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['mcpServers']['helm']['env'].keys())" \
  "$HOME/Library/Application Support/Helm/mcp/<sessionID>.json"
```
Expected: `dict_keys(['HELM_TOKEN', 'HELM_PORT', 'HELM_PAIRING'])`.

- [ ] **Step 5: Confirm completion survives a mid-run relaunch (rehydration + endpoint)**

Start a run; before the first node finishes, quit and relaunch Helm. When the node then calls `helm_complete`, the always-on server + rehydrated `sessionInfo` (token map) should still advance the run. Confirm the node completes post-relaunch.

- [ ] **Step 6: Update the design spec status**

Set the spec's front-matter `status: approved` → `status: implemented`, then commit:
```bash
git add docs/superpowers/specs/2026-07-02-workflow-completion-mcp-signal-design.md
git commit -m "docs: mark MCP completion spec implemented"
```

---

## Notes for the implementer

- **Do not** re-introduce a per-node timeout — it's explicitly deferred (see spec Non-goals). A crashed/forgetful session that never calls the tool still waits indefinitely; the escape hatches remain manual-gate approval and `cancelRun`.
- The always-on local server (`RemoteServer.start()` in `bootstrap()`) and run rehydration are already on this branch's base — the endpoint call depends on both. Don't remove them.
- `python3` is assumed present (same assumption as the existing `helm-hook.py`). If a session's resolved environment lacks it, the tool call fails benignly (node stays running) rather than crashing.
