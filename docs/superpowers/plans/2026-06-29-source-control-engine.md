# Source Control Engine (Swift + Rust) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Extend Helm's read-only git layer into a full source-control engine — stage, commit, sync, branch, stash, history, discard, init — implemented identically in the Swift (`HelmCore`) and Rust (`helm-core`/`helm-windows`) backends, with unit tests, before any UI is built.

**Architecture:** Both backends already shell out to `git` and share parser-driven models (`GitStatus`/`GitFileChange`). This plan adds (1) new shared models (`GitOpResult`, `GitCommit`, `GitBranch`, `GitStash`), (2) pure parsers for `git branch`/`log`/`stash list` output (deterministic → unit-tested), and (3) thin async mutation wrappers returning `GitOpResult`. No UI, no routes, no Tauri commands — those are later plans that consume this engine.

**Tech Stack:** Swift (XCTest, `ProcessRunner`), Rust (`std::process::Command`, `#[cfg(test)]`). No new dependencies.

**Plan scope note:** This is **Plan 1 of 6** for the Full Source Control spec (`docs/superpowers/specs/2026-06-29-full-source-control-design.md`). Plans 2–6 (macOS native panel, macOS PWA, Windows native, Windows PWA, AI commit message) consume the API defined here.

**Deviations from spec (intentional, YAGNI — recorded for the later UI plans):**
- `GitBranch` carries only `name` + `isCurrent`. Per-branch `upstream`/`ahead`/`behind` are dropped — the branch list exists for switching, and the *current* branch's ahead/behind already comes from `GitStatus`.
- Stash **`apply` is not implemented**; only `pop` (= apply + drop). UI plans must not offer an "apply" button expecting an engine function.
- `GitStash` is `index` + `message` only (the spec's optional `branch?` is dropped).
- `GitOpResult.stdout`/`stderr` are non-optional, defaulting to `""` (spec marked them optional).

**Wire contract (decided here, binds Plans 3–5): git JSON is `snake_case` on every layer** — the Tauri/`api.ts` boundary, the macOS PWA routes, and the Windows PWA routes. This matches the existing `api.ts` git types (`status_code`, `is_repository`) and the existing Rust `GitStatus` serialization, so the Rust structs serialize correctly **as-is with no `#[serde(rename_all)]`**, the macOS PWA routes (Plan 3) must emit snake_case git keys by hand, and the shared PWA JS reads snake_case (`c.short_sha`, `b.is_current`). The engine structs are internal types; this contract governs only how the route/command layers in later plans expose them.

---

## File Structure

**Swift (`~/Workspace/personal/Helm`):**
- Modify `Sources/HelmCore/Models/GitModels.swift` — add `GitOpResult`, `GitCommit`, `GitBranch`, `GitStash`.
- Modify `Sources/HelmCore/Services/GitService.swift` — add `run`, parsers, mutation/read wrappers.
- Modify `Tests/HelmCoreTests/GitServiceTests.swift` — add parser + real-repo tests.

**Rust (`~/Workspace/personal/helm-windows`):**
- Modify `crates/helm-core/src/git_diff.rs` — add structs + parsers + `#[cfg(test)]` tests.
- Modify `src-tauri/src/git_service.rs` — add `run_op` + mutation/read wrappers + a native round-trip test.

Files that change together stay together; the parsers live beside the existing `parseStatus`/`parse_status` they mirror.

---

## Part A — Swift engine

### Task A1: Shared models

**Files:**
- Modify: `Sources/HelmCore/Models/GitModels.swift` (append at end of file)

- [ ] **Step 1: Add the models** (no test — these are plain data carriers; behavior is tested via the parsers in A2–A4)

Append to `GitModels.swift`:

```swift
/// Result of a git mutation (stage, commit, push, …). The uniform return type.
public struct GitOpResult: Sendable, Equatable {
    public var ok: Bool
    public var stdout: String
    public var stderr: String
    public init(ok: Bool, stdout: String = "", stderr: String = "") {
        self.ok = ok; self.stdout = stdout; self.stderr = stderr
    }
}

/// One commit from `git log`.
public struct GitCommit: Identifiable, Sendable, Hashable {
    public var sha: String
    public var shortSha: String
    public var author: String
    public var date: String
    public var subject: String
    public var id: String { sha }
    public init(sha: String, shortSha: String, author: String, date: String, subject: String) {
        self.sha = sha; self.shortSha = shortSha; self.author = author; self.date = date; self.subject = subject
    }
}

/// One branch from `git branch`.
public struct GitBranch: Identifiable, Sendable, Hashable {
    public var name: String
    public var isCurrent: Bool
    public var id: String { name }
    public init(name: String, isCurrent: Bool) { self.name = name; self.isCurrent = isCurrent }
}

/// One stash entry from `git stash list`.
public struct GitStash: Identifiable, Sendable, Hashable {
    public var index: Int
    public var message: String
    public var id: Int { index }
    public init(index: Int, message: String) { self.index = index; self.message = message }
}
```

- [ ] **Step 2: Build to verify it compiles**

Run: `cd ~/Workspace/personal/Helm && swift build`
Expected: Build succeeds (no test yet).

- [ ] **Step 3: Commit**

```bash
cd ~/Workspace/personal/Helm
git add Sources/HelmCore/Models/GitModels.swift
git commit -m "feat(git): add GitOpResult, GitCommit, GitBranch, GitStash models"
```

### Task A2: Parse `git branch`

**Files:**
- Modify: `Sources/HelmCore/Services/GitService.swift`
- Test: `Tests/HelmCoreTests/GitServiceTests.swift`

- [ ] **Step 1: Write the failing test**

Add to `GitServiceTests.swift`:

```swift
func testParseBranchesMarksCurrent() {
    // Format: "%(HEAD)\t%(refname:short)" — "*" marks the checked-out branch.
    let output = "*\tmain\n \tfeature/x\n \trelease\n"
    let branches = GitService.parseBranches(output)
    XCTAssertEqual(branches.count, 3)
    XCTAssertEqual(branches[0].name, "main")
    XCTAssertTrue(branches[0].isCurrent)
    XCTAssertEqual(branches[1].name, "feature/x")
    XCTAssertFalse(branches[1].isCurrent)
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd ~/Workspace/personal/Helm && swift test --filter GitServiceTests/testParseBranchesMarksCurrent`
Expected: FAIL — `parseBranches` is not defined.

- [ ] **Step 3: Write minimal implementation**

Add to `GitService.swift` (inside the `enum GitService`):

```swift
/// Parses `git branch --format=%(HEAD)%09%(refname:short)`.
/// `%(HEAD)` is "*" for the current branch, a space otherwise; `%09` is a tab.
static func parseBranches(_ output: String) -> [GitBranch] {
    var result: [GitBranch] = []
    for raw in output.split(separator: "\n", omittingEmptySubsequences: true) {
        let parts = raw.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { continue }
        let name = parts[1].trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { continue }
        result.append(GitBranch(name: name, isCurrent: parts[0] == "*"))
    }
    return result
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `cd ~/Workspace/personal/Helm && swift test --filter GitServiceTests/testParseBranchesMarksCurrent`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
cd ~/Workspace/personal/Helm
git add Sources/HelmCore/Services/GitService.swift Tests/HelmCoreTests/GitServiceTests.swift
git commit -m "feat(git): parse git branch output into [GitBranch]"
```

### Task A3: Parse `git log`

**Files:**
- Modify: `Sources/HelmCore/Services/GitService.swift`
- Test: `Tests/HelmCoreTests/GitServiceTests.swift`

- [ ] **Step 1: Write the failing test**

```swift
func testParseLogSplitsFields() {
    // Fields separated by US (0x1f) so subjects may contain spaces/tabs safely.
    let us = "\u{1f}"
    let output = "abc123def\(us)abc123\(us)Ada\(us)2026-06-29\(us)Add login screen\n"
    let commits = GitService.parseLog(output)
    XCTAssertEqual(commits.count, 1)
    XCTAssertEqual(commits[0].sha, "abc123def")
    XCTAssertEqual(commits[0].shortSha, "abc123")
    XCTAssertEqual(commits[0].author, "Ada")
    XCTAssertEqual(commits[0].date, "2026-06-29")
    XCTAssertEqual(commits[0].subject, "Add login screen")
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd ~/Workspace/personal/Helm && swift test --filter GitServiceTests/testParseLogSplitsFields`
Expected: FAIL — `parseLog` is not defined.

- [ ] **Step 3: Write minimal implementation**

```swift
/// Parses `git log --format=%H%x1f%h%x1f%an%x1f%ad%x1f%s` (US-separated fields).
static func parseLog(_ output: String) -> [GitCommit] {
    let us = "\u{1f}"
    var result: [GitCommit] = []
    for raw in output.split(separator: "\n", omittingEmptySubsequences: true) {
        let f = String(raw).components(separatedBy: us)
        guard f.count == 5 else { continue }
        result.append(GitCommit(sha: f[0], shortSha: f[1], author: f[2], date: f[3], subject: f[4]))
    }
    return result
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `cd ~/Workspace/personal/Helm && swift test --filter GitServiceTests/testParseLogSplitsFields`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
cd ~/Workspace/personal/Helm
git add Sources/HelmCore/Services/GitService.swift Tests/HelmCoreTests/GitServiceTests.swift
git commit -m "feat(git): parse git log output into [GitCommit]"
```

### Task A4: Parse `git stash list`

**Files:**
- Modify: `Sources/HelmCore/Services/GitService.swift`
- Test: `Tests/HelmCoreTests/GitServiceTests.swift`

- [ ] **Step 1: Write the failing test**

```swift
func testParseStashesExtractsIndex() {
    let us = "\u{1f}"
    let output = "stash@{0}\(us)WIP on main: abc Add login\nstash@{2}\(us)On feature/x: spike\n"
    let stashes = GitService.parseStashes(output)
    XCTAssertEqual(stashes.count, 2)
    XCTAssertEqual(stashes[0].index, 0)
    XCTAssertEqual(stashes[0].message, "WIP on main: abc Add login")
    XCTAssertEqual(stashes[1].index, 2)
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd ~/Workspace/personal/Helm && swift test --filter GitServiceTests/testParseStashesExtractsIndex`
Expected: FAIL — `parseStashes` is not defined.

- [ ] **Step 3: Write minimal implementation**

```swift
/// Parses `git stash list --format=%gd%x1f%s` → "stash@{N}\u{1f}message".
static func parseStashes(_ output: String) -> [GitStash] {
    let us = "\u{1f}"
    var result: [GitStash] = []
    for raw in output.split(separator: "\n", omittingEmptySubsequences: true) {
        let f = String(raw).components(separatedBy: us)
        guard f.count == 2 else { continue }
        let digits = f[0].drop { !$0.isNumber }.prefix { $0.isNumber }
        guard let idx = Int(digits) else { continue }
        result.append(GitStash(index: idx, message: f[1]))
    }
    return result
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `cd ~/Workspace/personal/Helm && swift test --filter GitServiceTests/testParseStashesExtractsIndex`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
cd ~/Workspace/personal/Helm
git add Sources/HelmCore/Services/GitService.swift Tests/HelmCoreTests/GitServiceTests.swift
git commit -m "feat(git): parse git stash list output into [GitStash]"
```

### Task A5: `run` helper + mutation wrappers

**Files:**
- Modify: `Sources/HelmCore/Services/GitService.swift`
- Test: `Tests/HelmCoreTests/GitServiceTests.swift`

- [ ] **Step 1: Write the failing test** (real repo: init → write → stageAll → commit → tree clean)

```swift
func testStageAndCommitRoundTrip() async throws {
    let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("helm-git-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }
    let git = GitService.gitExecutable()
    _ = ProcessRunner.run(executable: git, arguments: ["init"], currentDirectory: tmp.path)
    _ = ProcessRunner.run(executable: git, arguments: ["config", "user.email", "t@t.dev"], currentDirectory: tmp.path)
    _ = ProcessRunner.run(executable: git, arguments: ["config", "user.name", "Test"], currentDirectory: tmp.path)
    try "hello".write(to: tmp.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)

    let staged = await GitService.stageAll(at: tmp.path)
    XCTAssertTrue(staged.ok, staged.stderr)
    let committed = await GitService.commit(at: tmp.path, message: "init")
    XCTAssertTrue(committed.ok, committed.stderr)
    let status = GitService.statusSync(at: tmp.path)
    XCTAssertTrue(status.changes.isEmpty)
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd ~/Workspace/personal/Helm && swift test --filter GitServiceTests/testStageAndCommitRoundTrip`
Expected: FAIL — `stageAll`/`commit` not defined.

- [ ] **Step 3: Write minimal implementation**

Add to `GitService.swift`:

```swift
/// Runs an arbitrary git command off-main and returns a structured result.
@discardableResult
public static func run(_ args: [String], at path: String) async -> GitOpResult {
    await withCheckedContinuation { cont in
        DispatchQueue.global(qos: .userInitiated).async {
            let r = git(args, at: path)
            cont.resume(returning: GitOpResult(ok: r.succeeded, stdout: r.stdout, stderr: r.stderr))
        }
    }
}

public static func stage(at p: String, file: String) async -> GitOpResult { await run(["add", "--", file], at: p) }
public static func unstage(at p: String, file: String) async -> GitOpResult { await run(["restore", "--staged", "--", file], at: p) }
public static func stageAll(at p: String) async -> GitOpResult { await run(["add", "-A"], at: p) }
public static func unstageAll(at p: String) async -> GitOpResult { await run(["reset", "-q"], at: p) }
public static func commit(at p: String, message: String) async -> GitOpResult { await run(["commit", "-m", message], at: p) }
```

- [ ] **Step 4: Run test to verify it passes**

Run: `cd ~/Workspace/personal/Helm && swift test --filter GitServiceTests/testStageAndCommitRoundTrip`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
cd ~/Workspace/personal/Helm
git add Sources/HelmCore/Services/GitService.swift Tests/HelmCoreTests/GitServiceTests.swift
git commit -m "feat(git): add run helper + stage/unstage/commit wrappers"
```

### Task A6: Sync, branch, stash, discard, init wrappers + reads

**Files:**
- Modify: `Sources/HelmCore/Services/GitService.swift`
- Test: `Tests/HelmCoreTests/GitServiceTests.swift`

- [ ] **Step 1: Write the failing tests** (branch create/switch + stash round trip + discard restores a tracked file)

```swift
func testBranchCreateSwitchAndList() async throws {
    let tmp = try Self.seededRepo()
    defer { try? FileManager.default.removeItem(at: URL(fileURLWithPath: tmp)) }
    let created = await GitService.createBranch(at: tmp, name: "feature/x")
    XCTAssertTrue(created.ok, created.stderr)
    let branches = await GitService.branches(at: tmp)
    XCTAssertTrue(branches.contains { $0.name == "feature/x" && $0.isCurrent })
    XCTAssertTrue((await GitService.switchBranch(at: tmp, name: "main")).ok
                  || (await GitService.switchBranch(at: tmp, name: "master")).ok)
}

func testDiscardRestoresTrackedFile() async throws {
    let tmp = try Self.seededRepo()
    defer { try? FileManager.default.removeItem(at: URL(fileURLWithPath: tmp)) }
    let file = URL(fileURLWithPath: tmp).appendingPathComponent("a.txt")
    try "changed".write(to: file, atomically: true, encoding: .utf8)
    let discarded = await GitService.discard(at: tmp, file: "a.txt", untracked: false)
    XCTAssertTrue(discarded.ok, discarded.stderr)
    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "seed")
}
```

Add this helper to `GitServiceTests` (creates a repo with one committed file "a.txt" containing "seed"):

```swift
static func seededRepo() throws -> String {
    let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("helm-git-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    let git = GitService.gitExecutable()
    func g(_ a: [String]) { _ = ProcessRunner.run(executable: git, arguments: a, currentDirectory: tmp.path) }
    g(["init"]); g(["config", "user.email", "t@t.dev"]); g(["config", "user.name", "Test"])
    try "seed".write(to: tmp.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
    g(["add", "-A"]); g(["commit", "-m", "seed"])
    return tmp.path
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd ~/Workspace/personal/Helm && swift test --filter GitServiceTests/testBranchCreateSwitchAndList`
Expected: FAIL — `createBranch`/`branches`/`discard` not defined.

- [ ] **Step 3: Write minimal implementation**

Add to `GitService.swift`:

```swift
public static func fetch(at p: String) async -> GitOpResult { await run(["fetch"], at: p) }
public static func pull(at p: String) async -> GitOpResult { await run(["pull"], at: p) }
public static func push(at p: String) async -> GitOpResult { await run(["push"], at: p) }

public static func createBranch(at p: String, name: String) async -> GitOpResult { await run(["switch", "-c", name], at: p) }
public static func switchBranch(at p: String, name: String) async -> GitOpResult { await run(["switch", name], at: p) }
public static func deleteBranch(at p: String, name: String) async -> GitOpResult { await run(["branch", "-d", name], at: p) }

public static func stashSave(at p: String, message: String?) async -> GitOpResult {
    var args = ["stash", "push"]
    if let m = message, !m.isEmpty { args += ["-m", m] }
    return await run(args, at: p)
}
public static func stashPop(at p: String, index: Int) async -> GitOpResult { await run(["stash", "pop", "stash@{\(index)}"], at: p) }
public static func stashDrop(at p: String, index: Int) async -> GitOpResult { await run(["stash", "drop", "stash@{\(index)}"], at: p) }

/// Discard a single file. A tracked file is restored; an untracked file is removed
/// via `git clean` (NOT FileManager) so the op routes through git on every backend.
public static func discard(at p: String, file: String, untracked: Bool) async -> GitOpResult {
    if untracked { return await run(["clean", "-f", "--", file], at: p) }
    return await run(["restore", "--staged", "--worktree", "--", file], at: p)
}
/// Restore ALL tracked changes (staged + unstaged) to HEAD. Never removes untracked files.
public static func discardAll(at p: String) async -> GitOpResult { await run(["reset", "--hard", "HEAD"], at: p) }

public static func initRepo(at p: String) async -> GitOpResult { await run(["init"], at: p) }

public static func branches(at p: String) async -> [GitBranch] {
    parseBranches(await run(["branch", "--format=%(HEAD)%09%(refname:short)"], at: p).stdout)
}
public static func log(at p: String, limit: Int = 50) async -> [GitCommit] {
    parseLog(await run(["log", "-n", "\(limit)", "--date=short",
                        "--format=%H%x1f%h%x1f%an%x1f%ad%x1f%s"], at: p).stdout)
}
public static func stashes(at p: String) async -> [GitStash] {
    parseStashes(await run(["stash", "list", "--format=%gd%x1f%s"], at: p).stdout)
}
```

- [ ] **Step 4: Run the full test suite to verify all pass**

Run: `cd ~/Workspace/personal/Helm && swift test --filter GitServiceTests`
Expected: PASS (all parser + round-trip tests).

- [ ] **Step 5: Commit**

```bash
cd ~/Workspace/personal/Helm
git add Sources/HelmCore/Services/GitService.swift Tests/HelmCoreTests/GitServiceTests.swift
git commit -m "feat(git): add sync/branch/stash/discard/init wrappers and list reads"
```

---

## Part B — Rust engine

### Task B1: Shared models + parsers (pure, tested)

**Files:**
- Modify: `crates/helm-core/src/git_diff.rs`

- [ ] **Step 1: Write the failing tests**

Add inside the existing `#[cfg(test)] mod tests` in `git_diff.rs`:

```rust
#[test]
fn parses_branches_marks_current() {
    let out = "*\tmain\n \tfeature/x\n";
    let b = parse_branches(out);
    assert_eq!(b.len(), 2);
    assert_eq!(b[0].name, "main");
    assert!(b[0].is_current);
    assert!(!b[1].is_current);
}

#[test]
fn parses_log_fields() {
    let out = "abc123def\u{1f}abc123\u{1f}Ada\u{1f}2026-06-29\u{1f}Add login\n";
    let c = parse_log(out);
    assert_eq!(c.len(), 1);
    assert_eq!(c[0].sha, "abc123def");
    assert_eq!(c[0].short_sha, "abc123");
    assert_eq!(c[0].subject, "Add login");
}

#[test]
fn parses_stash_index() {
    let out = "stash@{0}\u{1f}WIP on main: x\nstash@{2}\u{1f}spike\n";
    let s = parse_stashes(out);
    assert_eq!(s.len(), 2);
    assert_eq!(s[0].index, 0);
    assert_eq!(s[1].index, 2);
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd ~/Workspace/personal/helm-windows && cargo test -p helm-core git_diff`
Expected: FAIL — `parse_branches`/`parse_log`/`parse_stashes` not defined.

- [ ] **Step 3: Write minimal implementation**

Add to `git_diff.rs` (above the `#[cfg(test)]` module):

```rust
#[derive(Debug, Clone, PartialEq, Serialize, Default)]
pub struct GitOpResult {
    pub ok: bool,
    pub stdout: String,
    pub stderr: String,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct GitCommit {
    pub sha: String,
    pub short_sha: String,
    pub author: String,
    pub date: String,
    pub subject: String,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct GitBranch {
    pub name: String,
    pub is_current: bool,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct GitStash {
    pub index: i32,
    pub message: String,
}

/// Parse `git branch --format=%(HEAD)%09%(refname:short)`.
pub fn parse_branches(output: &str) -> Vec<GitBranch> {
    output.lines().filter_map(|line| {
        let (head, name) = line.split_once('\t')?;
        let name = name.trim();
        if name.is_empty() { return None; }
        Some(GitBranch { name: name.to_string(), is_current: head == "*" })
    }).collect()
}

/// Parse `git log --format=%H%x1f%h%x1f%an%x1f%ad%x1f%s` (US-separated).
pub fn parse_log(output: &str) -> Vec<GitCommit> {
    output.lines().filter_map(|line| {
        let f: Vec<&str> = line.split('\u{1f}').collect();
        if f.len() != 5 { return None; }
        Some(GitCommit {
            sha: f[0].into(), short_sha: f[1].into(), author: f[2].into(),
            date: f[3].into(), subject: f[4].into(),
        })
    }).collect()
}

/// Parse `git stash list --format=%gd%x1f%s` → "stash@{N}\u{1f}message".
pub fn parse_stashes(output: &str) -> Vec<GitStash> {
    output.lines().filter_map(|line| {
        let (gd, msg) = line.split_once('\u{1f}')?;
        let digits: String = gd.chars().skip_while(|c| !c.is_ascii_digit())
            .take_while(|c| c.is_ascii_digit()).collect();
        Some(GitStash { index: digits.parse().ok()?, message: msg.to_string() })
    }).collect()
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `cd ~/Workspace/personal/helm-windows && cargo test -p helm-core git_diff`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
cd ~/Workspace/personal/helm-windows
git add crates/helm-core/src/git_diff.rs
git commit -m "feat(git): add Rust git models + branch/log/stash parsers"
```

### Task B2: Mutation/read wrappers + native round-trip test

**Files:**
- Modify: `src-tauri/src/git_service.rs`

- [ ] **Step 1: Write the failing test**

Add at the bottom of `git_service.rs`:

```rust
#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::process::Command;

    /// Create a throwaway repo with one committed file "a.txt" = "seed".
    fn seeded_repo() -> String {
        let dir = std::env::temp_dir().join(format!("helm-git-{}", uuid::Uuid::new_v4()));
        fs::create_dir_all(&dir).unwrap();
        let p = dir.to_string_lossy().to_string();
        let g = |args: &[&str]| { Command::new("git").arg("-C").arg(&p).args(args).output().unwrap(); };
        g(&["init"]); g(&["config", "user.email", "t@t.dev"]); g(&["config", "user.name", "Test"]);
        fs::write(dir.join("a.txt"), "seed").unwrap();
        g(&["add", "-A"]); g(&["commit", "-m", "seed"]);
        p
    }

    #[test]
    fn stage_commit_and_branches() {
        let p = seeded_repo();
        let rt = ClaudeRuntime::Native;
        fs::write(format!("{p}/b.txt"), "x").unwrap();
        assert!(stage_all(&p, &rt).ok);
        assert!(commit(&p, "add b", &rt).ok);
        assert!(create_branch(&p, "feature/x", &rt).ok);
        let names: Vec<String> = branches(&p, &rt).into_iter().map(|b| b.name).collect();
        assert!(names.iter().any(|n| n == "feature/x"));
        fs::remove_dir_all(&p).ok();
    }
}
```

> Note: `uuid` is already a dependency of `src-tauri` (used for project ids). If `cargo test` reports it unavailable in this crate, add `uuid = { version = "1", features = ["v4"] }` under `[dev-dependencies]` in `src-tauri/Cargo.toml`.

- [ ] **Step 2: Run test to verify it fails**

Run: `cd ~/Workspace/personal/helm-windows && cargo test -p helm_tauri stage_commit_and_branches` (use the actual `src-tauri` package name from `src-tauri/Cargo.toml` if different)
Expected: FAIL — `stage_all`/`commit`/`create_branch`/`branches` not defined.

- [ ] **Step 3: Write minimal implementation**

Add to `git_service.rs` (after the existing `diff` fn), importing the new types:

```rust
use helm_core::git_diff::{
    parse_branches, parse_log, parse_stashes, GitBranch, GitCommit, GitOpResult, GitStash,
};

fn run_op(args: &[&str], path: &str, runtime: &ClaudeRuntime) -> GitOpResult {
    match git(args, path, runtime) {
        Some(out) => GitOpResult {
            ok: out.status.success(),
            stdout: String::from_utf8_lossy(&out.stdout).to_string(),
            stderr: String::from_utf8_lossy(&out.stderr).to_string(),
        },
        None => GitOpResult { ok: false, stdout: String::new(), stderr: "failed to run git".into() },
    }
}

pub fn stage(path: &str, file: &str, rt: &ClaudeRuntime) -> GitOpResult { run_op(&["add", "--", file], path, rt) }
pub fn unstage(path: &str, file: &str, rt: &ClaudeRuntime) -> GitOpResult { run_op(&["restore", "--staged", "--", file], path, rt) }
pub fn stage_all(path: &str, rt: &ClaudeRuntime) -> GitOpResult { run_op(&["add", "-A"], path, rt) }
pub fn unstage_all(path: &str, rt: &ClaudeRuntime) -> GitOpResult { run_op(&["reset", "-q"], path, rt) }
pub fn commit(path: &str, message: &str, rt: &ClaudeRuntime) -> GitOpResult { run_op(&["commit", "-m", message], path, rt) }
pub fn fetch(path: &str, rt: &ClaudeRuntime) -> GitOpResult { run_op(&["fetch"], path, rt) }
pub fn pull(path: &str, rt: &ClaudeRuntime) -> GitOpResult { run_op(&["pull"], path, rt) }
pub fn push(path: &str, rt: &ClaudeRuntime) -> GitOpResult { run_op(&["push"], path, rt) }
pub fn create_branch(path: &str, name: &str, rt: &ClaudeRuntime) -> GitOpResult { run_op(&["switch", "-c", name], path, rt) }
pub fn switch_branch(path: &str, name: &str, rt: &ClaudeRuntime) -> GitOpResult { run_op(&["switch", name], path, rt) }
pub fn delete_branch(path: &str, name: &str, rt: &ClaudeRuntime) -> GitOpResult { run_op(&["branch", "-d", name], path, rt) }
pub fn stash_save(path: &str, message: Option<&str>, rt: &ClaudeRuntime) -> GitOpResult {
    let mut args = vec!["stash", "push"];
    if let Some(m) = message { if !m.is_empty() { args.push("-m"); args.push(m); } }
    run_op(&args, path, rt)
}
pub fn stash_pop(path: &str, index: i32, rt: &ClaudeRuntime) -> GitOpResult { run_op(&["stash", "pop", &format!("stash@{{{index}}}")], path, rt) }
pub fn stash_drop(path: &str, index: i32, rt: &ClaudeRuntime) -> GitOpResult { run_op(&["stash", "drop", &format!("stash@{{{index}}}")], path, rt) }
pub fn discard(path: &str, file: &str, untracked: bool, rt: &ClaudeRuntime) -> GitOpResult {
    // Untracked files are removed via `git clean` (NOT std::fs) so the op routes
    // through the runtime-aware git() helper and works for WSL-resident repos.
    if untracked { return run_op(&["clean", "-f", "--", file], path, rt); }
    run_op(&["restore", "--staged", "--worktree", "--", file], path, rt)
}
pub fn discard_all(path: &str, rt: &ClaudeRuntime) -> GitOpResult { run_op(&["reset", "--hard", "HEAD"], path, rt) }
pub fn init_repo(path: &str, rt: &ClaudeRuntime) -> GitOpResult { run_op(&["init"], path, rt) }
pub fn branches(path: &str, rt: &ClaudeRuntime) -> Vec<GitBranch> {
    parse_branches(&run_op(&["branch", "--format=%(HEAD)%09%(refname:short)"], path, rt).stdout)
}
pub fn log(path: &str, limit: i32, rt: &ClaudeRuntime) -> Vec<GitCommit> {
    parse_log(&run_op(&["log", "-n", &limit.to_string(), "--date=short",
                        "--format=%H%x1f%h%x1f%an%x1f%ad%x1f%s"], path, rt).stdout)
}
pub fn stashes(path: &str, rt: &ClaudeRuntime) -> Vec<GitStash> {
    parse_stashes(&run_op(&["stash", "list", "--format=%gd%x1f%s"], path, rt).stdout)
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `cd ~/Workspace/personal/helm-windows && cargo test -p <src-tauri-package> stage_commit_and_branches`
Expected: PASS.

- [ ] **Step 5: Verify the whole workspace still builds**

Run: `cd ~/Workspace/personal/helm-windows && cargo build`
Expected: Build succeeds.

- [ ] **Step 6: Commit**

```bash
cd ~/Workspace/personal/helm-windows
git add src-tauri/src/git_service.rs src-tauri/Cargo.toml
git commit -m "feat(git): add Rust git mutation/read wrappers + round-trip test"
```

---

## Self-Review

**Spec coverage:** Every operation in the spec's operation set has an engine function in both languages — stage/unstage (+all), commit, fetch/pull/push, branch create/switch/delete + list, stash save/pop/drop + list, log, discard (tracked restore / untracked delete) + discard-all (`reset --hard`, leaves untracked), init. `status`/`diff` already exist and are unchanged. AI commit message and all UI/routes are explicitly out of this plan (Plans 3 & 6, and 2–5).

**Type consistency:** Swift `GitOpResult/GitCommit/GitBranch/GitStash` ↔ Rust `GitOpResult/GitCommit/GitBranch/GitStash` use the same fields (`ok/stdout/stderr`, `sha/short_sha/author/date/subject`, `name/is_current`, `index/message`), with snake_case on the Rust side that serializes to the JSON the PWA will consume in Plans 3/5. Function names are consistent within each language.

**No placeholders:** Every step shows complete code or an exact command. The only deferred specifics are the `src-tauri` package name (read from `src-tauri/Cargo.toml`) and the conditional `uuid` dev-dependency — both flagged inline with how to resolve them.

---

## Next plans (written just-in-time)

- **Plan 2 — macOS native panel:** `AppState` async methods wrapping this engine + a SwiftUI Source Control panel replacing the `.diffs` tab content; destructive-action confirmations; active-session warning.
- **Plan 3 — macOS PWA:** a JSON-returning `/api/git/*` route family on `RemoteServer` (token-gated) + the vanilla-JS panel in `RemoteWebApp.swift`.
- **Plan 4 — Windows native:** Tauri commands in `commands.rs` + `api.ts` typings + the React panel in `ProjectDetail.tsx`/`DiffView.tsx`.
- **Plan 5 — Windows PWA:** `/api/git/*` routes in `remote_server.rs` + the panel in `remote-assets/index.html`, kept in sync with Plan 3's copy.
- **Plan 6 — AI commit message:** `git/ai-commit-message` op (staged-diff → `claude -p`) wired into all surfaces.
