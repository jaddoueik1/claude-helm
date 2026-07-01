# Editor Phase B — Plan 2: Project-Wide Search Engine

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add the `search` file-engine op — project-wide content search returning `{path, line, text}` matches — in both engines, using the best available tool with a built-in fallback.

**Architecture:** Extend the shared file engine (`file_service.rs` / `FileService.swift`). `search` tries `ripgrep` → `git grep` → a built-in walk+grep (the first that runs), parsing the common `path:line:text` output. Default fixed-strings (literal) with optional regex/case-insensitive; the query is passed as a pattern argument (`-e`) so it can never be read as a flag. Result-capped at 1000. Runtime-routed for WSL.

**Tech Stack:** Rust (`std::process::Command`) + Swift (`Process`); `cargo test` / `swift test` (TDD on the built-in fallback + the end-to-end path; `ripgrep`/`git grep` build-verified + exercised end-to-end where present).

**Plan scope note:** Phase B **Plan 2 of 6**. Engine-only (routes/handlers/protocol/UI later). The built-in fallback is **literal-only** (regex needs `ripgrep`/`git grep` — documented). Cap: 1000 matches.

---

## Task 1: Rust search models

**Files:**
- Modify: `helm-windows/crates/helm-core/src/file_models.rs`

- [ ] **Step 1: Add the structs**

Append to `crates/helm-core/src/file_models.rs`:

```rust
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct SearchMatch {
    pub path: String,
    pub line: u32,
    pub text: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Default)]
pub struct SearchResult {
    pub matches: Vec<SearchMatch>,
    pub truncated: bool,
}
```

- [ ] **Step 2: Build**

Run: `cd ~/Workspace/personal/helm-windows && cargo build -p helm-core`
Expected: Build succeeds.

- [ ] **Step 3: Commit**

```bash
cd ~/Workspace/personal/helm-windows
git add crates/helm-core/src/file_models.rs
git commit -m "feat(editor): add SearchResult/SearchMatch models

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 2: Rust `search` (TDD)

**Files:**
- Modify: `helm-windows/src-tauri/src/file_service.rs`

- [ ] **Step 1: Write the failing tests**

Add to the `mod tests` in `file_service.rs` (and add `SearchResult`/`SearchMatch` to the top `use` if needed — `use helm_core::file_models::{…, SearchMatch, SearchResult};`):

```rust
    #[test]
    fn builtin_search_finds_literal_matches() {
        let root = tmp_root();
        fs::write(format!("{}/a.txt", root), "hello world\nsecond HELLO line\n").unwrap();
        fs::write(format!("{}/bin", root), [0u8, b'h', b'e']).unwrap(); // binary, skipped
        // case-sensitive: only the first line
        let r = builtin_search(root.as_str(), "hello", false);
        assert_eq!(r.matches.len(), 1);
        assert_eq!(r.matches[0].path, "a.txt");
        assert_eq!(r.matches[0].line, 1);
        assert!(r.matches[0].text.contains("hello world"));
        // case-insensitive: both lines
        let ci = builtin_search(root.as_str(), "hello", true);
        assert_eq!(ci.matches.len(), 2);
        fs::remove_dir_all(&root).ok();
    }

    #[test]
    fn search_finds_matches_end_to_end() {
        let root = tmp_root();
        let rt = ClaudeRuntime::Native;
        fs::write(format!("{}/x.txt", root), "needle here\n").unwrap();
        // exercises whichever tool is available (ripgrep / git grep / built-in)
        let r = search(&root, "needle", false, false, &rt);
        assert!(r.matches.iter().any(|m| m.path == "x.txt" && m.line == 1 && m.text.contains("needle")));
        // empty query → no matches
        assert!(search(&root, "", false, false, &rt).matches.is_empty());
        fs::remove_dir_all(&root).ok();
    }
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd ~/Workspace/personal/helm-windows && cargo test -p helm builtin_search_finds_literal_matches search_finds_matches_end_to_end`
Expected: FAIL — `builtin_search`/`search` not defined.

- [ ] **Step 3: Implement `search` + helpers**

Add the cap constant near the others:

```rust
pub const MAX_MATCHES: usize = 1000;
```

Add the op + helpers (e.g. after `list_all`):

```rust
/// Parse `path:line:text` grep-style output into capped matches; strip `strip_prefix` from paths.
fn parse_grep(out: &str, strip_prefix: &str) -> SearchResult {
    let mut matches: Vec<SearchMatch> = Vec::new();
    let mut truncated = false;
    for line in out.lines() {
        if matches.len() >= MAX_MATCHES { truncated = true; break; }
        let mut it = line.splitn(3, ':');
        let (Some(p), Some(l), Some(t)) = (it.next(), it.next(), it.next()) else { continue; };
        let Ok(ln) = l.parse::<u32>() else { continue; };
        let rel = p.strip_prefix(strip_prefix).unwrap_or(p).to_string();
        matches.push(SearchMatch { path: rel, line: ln, text: t.to_string() });
    }
    SearchResult { matches, truncated }
}

/// Run a grep-style tool natively; Some(result) if it ran (exit 0 = matches, 1 = none),
/// None if the tool is missing (spawn failed) or errored (so the caller tries the next tool).
fn run_native_grep(args: &[String], strip_prefix: &str) -> Option<SearchResult> {
    let o = Command::new(&args[0]).args(&args[1..]).output().ok()?;
    match o.status.code() {
        Some(0) | Some(1) => Some(parse_grep(&String::from_utf8_lossy(&o.stdout), strip_prefix)),
        _ => None,
    }
}

fn rg_args(query: &str, regex: bool, ci: bool, target: &str) -> Vec<String> {
    let mut a: Vec<String> = vec!["rg".into(), "--line-number".into(), "--no-heading".into(), "--color".into(), "never".into()];
    if !regex { a.push("-F".into()); }
    if ci { a.push("-i".into()); }
    a.push("-e".into()); a.push(query.into());
    a.push("--".into()); a.push(target.into());
    a
}

fn git_grep_args(query: &str, regex: bool, ci: bool, root: &str) -> Vec<String> {
    let mut a: Vec<String> = vec!["git".into(), "-C".into(), root.into(), "grep".into(), "-n".into(), "-I".into()];
    if !regex { a.push("-F".into()); }
    if ci { a.push("-i".into()); }
    a.push("-e".into()); a.push(query.into());
    a
}

/// Built-in literal search: walk (excludes + cap), skip binary, match lines (case-insensitive optional).
pub fn builtin_search(root: &str, query: &str, ci: bool) -> SearchResult {
    let (files, _) = walk_native(root, MAX_LIST);
    let needle = if ci { query.to_lowercase() } else { query.to_string() };
    let mut matches: Vec<SearchMatch> = Vec::new();
    let mut truncated = false;
    'outer: for rel in files {
        let Some(joined) = resolve_in_root(root, &rel) else { continue; };
        let Ok(bytes) = std::fs::read(&joined) else { continue; };
        if bytes.contains(&0) { continue; } // binary
        let Ok(content) = String::from_utf8(bytes) else { continue; };
        for (i, line) in content.lines().enumerate() {
            let hay = if ci { line.to_lowercase() } else { line.to_string() };
            if hay.contains(&needle) {
                if matches.len() >= MAX_MATCHES { truncated = true; break 'outer; }
                matches.push(SearchMatch { path: rel.clone(), line: (i + 1) as u32, text: line.to_string() });
            }
        }
    }
    SearchResult { matches, truncated }
}

pub fn search(root: &str, query: &str, regex: bool, ci: bool, rt: &ClaudeRuntime) -> SearchResult {
    if query.is_empty() { return SearchResult::default(); }
    let prefix = format!("{}/", root.trim_end_matches('/'));
    if let Some(distro) = wsl_distro(root, rt) {
        // ripgrep → git grep → grep -rn (first that runs), via the distro.
        let mut grep: Vec<String> = vec!["grep".into(), "-rnI".into()];
        if !regex { grep.push("-F".into()); }
        if ci { grep.push("-i".into()); }
        grep.push("-e".into()); grep.push(query.into());
        grep.push("--".into()); grep.push(root.into());
        let candidates = vec![rg_args(query, regex, ci, root), git_grep_args(query, regex, ci, root), grep];
        for args in &candidates {
            let argrefs: Vec<&str> = args.iter().map(|s| s.as_str()).collect();
            if let Some(o) = wsl_run(distro, &argrefs, None) {
                match o.status.code() {
                    Some(0) | Some(1) => {
                        // git grep paths are repo-relative (no prefix); rg/grep are absolute.
                        let strip = if args.get(0).map(|s| s.as_str()) == Some("git") { "" } else { prefix.as_str() };
                        return parse_grep(&String::from_utf8_lossy(&o.stdout), strip);
                    }
                    _ => {}
                }
            }
        }
        return SearchResult::default();
    }
    // native: ripgrep (abs paths), then git grep (repo-relative), then built-in literal.
    if let Some(r) = run_native_grep(&rg_args(query, regex, ci, root), &prefix) { return r; }
    if let Some(r) = run_native_grep(&git_grep_args(query, regex, ci, root), "") { return r; }
    builtin_search(root, query, ci)
}
```

> Note: the WSL `grep -rnI` fallback is literal/regex per the flags; the **native** built-in fallback (`builtin_search`) is literal-only — regex on native with no `rg`/`git` degrades to a literal search (documented limitation; `rg`/`git grep` are present on virtually all dev machines).

- [ ] **Step 4: Run tests to verify they pass**

Run: `cd ~/Workspace/personal/helm-windows && cargo test -p helm file_service && cargo build`
Expected: PASS (incl. the two new tests); build clean.

- [ ] **Step 5: Commit**

```bash
cd ~/Workspace/personal/helm-windows
git add src-tauri/src/file_service.rs
git commit -m "feat(editor): project-wide search (ripgrep / git grep / built-in)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 3: Swift `search` (TDD)

**Files:**
- Modify: `Helm/Sources/HelmCore/Models/FileModels.swift`
- Modify: `Helm/Sources/HelmCore/Services/FileService.swift`
- Modify: `Helm/Tests/HelmCoreTests/FileServiceTests.swift`

- [ ] **Step 1: Add the Swift models**

Append to `FileModels.swift`:

```swift
public struct SearchMatch: Sendable, Equatable, Codable {
    public var path: String
    public var line: Int
    public var text: String
    public init(path: String, line: Int, text: String) { self.path = path; self.line = line; self.text = text }
}

public struct SearchResult: Sendable, Equatable, Codable {
    public var matches: [SearchMatch]
    public var truncated: Bool
    public init(matches: [SearchMatch] = [], truncated: Bool = false) { self.matches = matches; self.truncated = truncated }
}
```

- [ ] **Step 2: Write the failing tests**

Add to `FileServiceTests.swift`:

```swift
    func testBuiltinSearchFindsLiteral() async throws {
        let root = try tmpRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        try "hello world\nsecond HELLO line\n".write(toFile: "\(root)/a.txt", atomically: true, encoding: .utf8)
        try Data([0, 104, 101]).write(to: URL(fileURLWithPath: "\(root)/bin")) // binary, skipped
        let r = FileService.builtinSearch(root: root, query: "hello", caseInsensitive: false)
        XCTAssertEqual(r.matches.count, 1)
        XCTAssertEqual(r.matches[0].path, "a.txt")
        XCTAssertEqual(r.matches[0].line, 1)
        let ci = FileService.builtinSearch(root: root, query: "hello", caseInsensitive: true)
        XCTAssertEqual(ci.matches.count, 2)
    }

    func testSearchFindsMatchesEndToEnd() async throws {
        let root = try tmpRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        try "needle here\n".write(toFile: "\(root)/x.txt", atomically: true, encoding: .utf8)
        let r = await FileService.search(root: root, query: "needle", regex: false, caseInsensitive: false)
        XCTAssertTrue(r.matches.contains { $0.path == "x.txt" && $0.line == 1 && $0.text.contains("needle") })
        let empty = await FileService.search(root: root, query: "", regex: false, caseInsensitive: false)
        XCTAssertTrue(empty.matches.isEmpty)
    }
```

- [ ] **Step 3: Run tests to verify they fail**

Run: `cd ~/Workspace/personal/Helm && swift test --filter FileServiceTests`
Expected: FAIL — `builtinSearch`/`search` not defined.

- [ ] **Step 4: Implement the Swift search**

Add to `FileService.swift` (`builtinSearch` is `public`, `search` is `public static`; reuse the `runData` helper from Plan 1's fixes and `gitExecutable()`):

```swift
    public static let maxMatches: Int = 1000

    private static func parseGrep(_ out: String, stripPrefix: String) -> SearchResult {
        var matches: [SearchMatch] = []
        var truncated = false
        for line in out.split(separator: "\n", omittingEmptySubsequences: true) {
            if matches.count >= maxMatches { truncated = true; break }
            let parts = line.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, let ln = Int(parts[1]) else { continue }
            var p = String(parts[0])
            if !stripPrefix.isEmpty, p.hasPrefix(stripPrefix) { p = String(p.dropFirst(stripPrefix.count)) }
            matches.append(SearchMatch(path: p, line: ln, text: String(parts[2])))
        }
        return SearchResult(matches: matches, truncated: truncated)
    }

    /// Run a grep-style tool; (result, true) if it ran, (_, false) if missing/errored.
    private static func runGrep(_ exe: String, _ args: [String], cwd: String, stripPrefix: String) -> (SearchResult, Bool) {
        let (data, code) = runData(exe, args, cwd: cwd)
        if code == 0 || code == 1 {
            return (parseGrep(String(decoding: data, as: UTF8.self), stripPrefix: stripPrefix), true)
        }
        return (SearchResult(), false)
    }

    public static func builtinSearch(root: String, query: String, caseInsensitive: Bool) -> SearchResult {
        // reuse the same walk as listAll's fallback (excludes + cap)
        var files: [String] = []
        let fm = FileManager.default
        var stack: [(String, String)] = [(root, "")]
        while let (dir, rel) = stack.popLast() {
            if files.count >= maxList { break }
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for name in names {
                let childAbs = "\(dir)/\(name)"
                let childRel = rel.isEmpty ? name : "\(rel)/\(name)"
                let vals = try? URL(fileURLWithPath: childAbs).resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                let isDir = (vals?.isDirectory ?? false) && !(vals?.isSymbolicLink ?? false)
                if isDir { if !excludeDirs.contains(name) { stack.append((childAbs, childRel)) } }
                else if files.count < maxList { files.append(childRel) }
            }
        }
        let needle = caseInsensitive ? query.lowercased() : query
        var matches: [SearchMatch] = []
        var truncated = false
        outer: for rel in files {
            guard let joined = resolveInRoot(root: root, rel: rel),
                  let data = fm.contents(atPath: joined), !data.contains(0),
                  let content = String(data: data, encoding: .utf8) else { continue }
            for (i, line) in content.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let hay = caseInsensitive ? line.lowercased() : String(line)
                if hay.contains(needle) {
                    if matches.count >= maxMatches { truncated = true; break outer }
                    matches.append(SearchMatch(path: rel, line: i + 1, text: String(line)))
                }
            }
        }
        return SearchResult(matches: matches, truncated: truncated)
    }

    public static func search(root: String, query: String, regex: Bool, caseInsensitive: Bool) async -> SearchResult {
        await sync {
            if query.isEmpty { return SearchResult() }
            let prefix = String(root.reversed().drop(while: { $0 == "/" }).reversed()) + "/"
            func rgArgs() -> [String] {
                var a = ["--line-number", "--no-heading", "--color", "never"]
                if !regex { a.append("-F") }; if caseInsensitive { a.append("-i") }
                a += ["-e", query, "--", root]; return a
            }
            func gitGrepArgs() -> [String] {
                var a = ["-C", root, "grep", "-n", "-I"]
                if !regex { a.append("-F") }; if caseInsensitive { a.append("-i") }
                a += ["-e", query]; return a
            }
            // ripgrep (absolute paths) → git grep (repo-relative) → built-in literal
            let (rg, rgRan) = runGrep("/usr/bin/env", ["rg"] + rgArgs(), cwd: root, stripPrefix: prefix)
            if rgRan { return rg }
            let (gg, ggRan) = runGrep(gitExecutable(), gitGrepArgs(), cwd: root, stripPrefix: "")
            if ggRan { return gg }
            return builtinSearch(root: root, query: query, caseInsensitive: caseInsensitive)
        }
    }
```

> `runGrep("/usr/bin/env", ["rg", …])` uses `env` to find `rg` on `PATH` (it isn't at a fixed path); if `rg` isn't installed, `env` exits non-zero (≠0,1) → falls through to `git grep`. `gitExecutable()` and `runData(_:_:cwd:)` are the helpers added in Plan 1.

- [ ] **Step 5: Run tests to verify they pass**

Run: `cd ~/Workspace/personal/Helm && swift test --filter FileServiceTests`
Expected: PASS (incl. the two new tests).

- [ ] **Step 6: Commit**

```bash
cd ~/Workspace/personal/Helm
git add Sources/HelmCore/Models/FileModels.swift Sources/HelmCore/Services/FileService.swift Tests/HelmCoreTests/FileServiceTests.swift
git commit -m "feat(editor): Swift project-wide search (ripgrep / git grep / built-in)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Self-Review

**Spec coverage:** `search(root, query, regex, caseInsensitive, runtime) -> { matches:[{path,line,text}], truncated }` in Rust + Swift, via `ripgrep`→`git grep`→built-in (native: built-in is literal; WSL: `grep -rnI`), query passed as `-e` (never a flag), fixed-strings by default, 1000-match cap, binary-skipping, runtime-routed. Models `SearchResult`/`SearchMatch`.

**Placeholder scan:** none — complete code. The built-in-regex limitation is stated explicitly.

**Type consistency:** Rust `SearchMatch{path,line:u32,text}`/`SearchResult{matches,truncated}` ↔ Swift `SearchMatch{path,line:Int,text}`/`SearchResult{matches,truncated}` serialize identically. `MAX_MATCHES`/`maxMatches`=1000. `parse_grep`/`parseGrep` both `splitn(3, ':')`, strip the right prefix per tool (empty for git grep, root-prefix for rg/grep). The `rg_args`/`git_grep_args` mirror the Swift `rgArgs`/`gitGrepArgs`. Reuses Plan 1's `walk_native`/`runData`/`gitExecutable`.

**Security:** the query is always a `-e` operand (a leading `-` can't become a flag); fixed-strings (`-F`) by default (no regex/ReDoS unless opted in); tools run via argv arrays with `--` before paths; the built-in path resolves each file through `resolve_in_root`/`resolveInRoot` (sandbox); binaries skipped.

**Deliberate limits:** engine-only; native built-in is literal-only (rg/git grep handle regex); WSL paths build-verified by analogy; one capped batch (no streaming).
