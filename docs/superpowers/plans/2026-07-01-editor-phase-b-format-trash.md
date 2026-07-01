# Editor Phase B — Plan 3: Format + Trash-Delete Engine

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add two engine ops to the shared file engine — `format` (run the language's formatter on a buffer via stdin→stdout from an extension allowlist) and a `delete` that moves to the OS Trash/Recycle Bin instead of hard-deleting — mirrored across the Swift (`FileService`) and Rust (`file_service`) engines, TDD on the testable paths.

**Architecture:** `format(root, rel, content, runtime?) -> { ok, formatted, stderr }` validates the path through the existing sandbox, looks up a formatter argv from a built-in extension allowlist, and runs it feeding the buffer on stdin (deadlock-safe: stdin written on a background thread/queue while stdout is read), returning the formatted text — never touching disk. `delete` moves native-resident targets to the OS Trash (Swift `FileManager.trashItem`; Rust `trash` crate → Recycle Bin) and reports a new `trashed` flag; WSL-resident targets keep the existing hard `rm -rf` (no recycle bin in WSL). Path sandbox, runtime routing, and root-guard are unchanged.

**Tech Stack:** Swift (`FileService` + `FileModels`, `HelmCore`), Rust (`file_service` + `file_models` in `helm-core`/`src-tauri`), the `trash` crate. Verified by `swift test --filter FileServiceTests` and `cargo test` + `cargo build`.

**Scope note:** Phase B **Plan 3 of 6** (spec: `docs/superpowers/specs/2026-06-30-editor-phase-b-navigation-fileops-design.md`, features #3 Format and #6 Trash delete). Engine only — no backend routes/handlers/protocol (that is Plan 4) and no editor UI (Plans 5–6). The `delete` signature is **unchanged** (`trashed` is an additive result field), so existing backend callers and tests are unaffected. The spec's "confirmed hard-delete fallback on trash failure" is deferred to the backend/UI plans (a route-level `force` flag) — for now a native trash failure surfaces a clear `ok:false` error rather than silently hard-deleting.

---

## Task 1: Shared models — `trashed` flag + `FileFormatResult`

**Files:**
- Modify: `helm-windows/crates/helm-core/src/file_models.rs`
- Modify: `Helm/Sources/HelmCore/Models/FileModels.swift`
- Modify: `helm-windows/src-tauri/src/file_service.rs` (add `trashed: false,` to existing `FileOpResult` literals so it still compiles)

Adding a field to the Rust `FileOpResult` struct breaks every exhaustive literal, so this task adds the field **and** fixes the existing literals (all set `trashed: false`); the trash logic lands in Task 3. Swift uses a defaulted init parameter, so existing Swift call sites compile unchanged.

- [ ] **Step 1: Rust — add `trashed` to `FileOpResult` and the `FileFormatResult` struct**

In `helm-windows/crates/helm-core/src/file_models.rs`, change `FileOpResult` to add `trashed` after `mtime`:

```rust
/// Result of a mutating file op. `mtime` is the file's new mtime after a write (else 0).
/// `trashed` is true when a delete moved the target to the OS Trash/Recycle Bin (vs a hard delete).
#[derive(Debug, Clone, PartialEq, Serialize, Default)]
pub struct FileOpResult {
    pub ok: bool,
    pub mtime: i64,
    pub trashed: bool,
    pub stderr: String,
}
```

And append a new result struct after `FileOpResult`:

```rust
/// Result of formatting a buffer through a stdin→stdout formatter.
/// On `ok`, `formatted` holds the formatted text; on failure `stderr` explains why and the caller keeps the original.
#[derive(Debug, Clone, PartialEq, Serialize, Default)]
pub struct FileFormatResult {
    pub ok: bool,
    pub formatted: String,
    pub stderr: String,
}
```

- [ ] **Step 2: Rust — add `trashed: false,` to every existing `FileOpResult` literal in `file_service.rs`**

Every place that constructs a `FileOpResult { ... }` literal must now set `trashed`. There are 9, all set to `false` here (Task 3 changes `delete`'s native branch to `true`):

- `op_err` (the helper): `FileOpResult { ok: false, mtime: 0, trashed: false, stderr: msg.to_string() }`
- `write_file` WSL success: `FileOpResult { ok: true, mtime: mt, trashed: false, stderr: String::new() }`
- `write_file` native success: `FileOpResult { ok: true, mtime: native_mtime(&joined), trashed: false, stderr: String::new() }`
- `create` WSL success: `FileOpResult { ok: true, mtime: 0, trashed: false, stderr: String::new() }`
- `create` native success: `FileOpResult { ok: true, mtime: 0, trashed: false, stderr: String::new() }`
- `rename` WSL success: `FileOpResult { ok: true, mtime: 0, trashed: false, stderr: String::new() }`
- `rename` native success: `FileOpResult { ok: true, mtime: 0, trashed: false, stderr: String::new() }`
- `delete` WSL success: `FileOpResult { ok: true, mtime: 0, trashed: false, stderr: String::new() }`
- `delete` native success: `FileOpResult { ok: true, mtime: 0, trashed: false, stderr: String::new() }`

- [ ] **Step 3: Rust — export `FileFormatResult` in the `file_service.rs` use list**

In `helm-windows/src-tauri/src/file_service.rs`, add `FileFormatResult` to the top `use helm_core::file_models::{...}` import (alphabetical with the others):

```rust
use helm_core::file_models::{FileBytesResult, FileEntry, FileFormatResult, FileListResult, FileOpResult, FileReadResult, SearchMatch, SearchResult};
```

- [ ] **Step 4: Rust — build**

Run: `cd ~/Workspace/personal/helm-windows && cargo build`
Expected: Build succeeds (all literals updated; `FileFormatResult` unused-warning is fine — Task 2 uses it).

- [ ] **Step 5: Swift — add `trashed` to `FileOpResult` and the `FileFormatResult` struct**

In `Helm/Sources/HelmCore/Models/FileModels.swift`, change `FileOpResult` (the defaulted init keeps existing call sites compiling):

```swift
public struct FileOpResult: Sendable, Equatable, Codable {
    public var ok: Bool
    public var mtime: Int
    public var trashed: Bool
    public var stderr: String
    public init(ok: Bool = false, mtime: Int = 0, trashed: Bool = false, stderr: String = "") {
        self.ok = ok; self.mtime = mtime; self.trashed = trashed; self.stderr = stderr
    }
}
```

And add a new struct after it:

```swift
public struct FileFormatResult: Sendable, Equatable, Codable {
    public var ok: Bool
    public var formatted: String
    public var stderr: String
    public init(ok: Bool = false, formatted: String = "", stderr: String = "") {
        self.ok = ok; self.formatted = formatted; self.stderr = stderr
    }
}
```

- [ ] **Step 6: Swift — build**

Run: `cd ~/Workspace/personal/Helm && swift build`
Expected: Build succeeds (existing `FileOpResult(...)` calls compile via the defaulted `trashed`).

- [ ] **Step 7: Commit**

```bash
cd ~/Workspace/personal/helm-windows && git add crates/helm-core/src/file_models.rs src-tauri/src/file_service.rs && git commit -m "feat(editor): add trashed flag + FileFormatResult model (Rust)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
cd ~/Workspace/personal/Helm && git add Sources/HelmCore/Models/FileModels.swift && git commit -m "feat(editor): add trashed flag + FileFormatResult model (Swift)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 2: Rust — `format` op (allowlist + stdin→stdout, runtime-routed)

**Files:**
- Modify: `helm-windows/src-tauri/Cargo.toml` (add the `trash` crate — used in Task 3, added here so both tasks share one `cargo build`)
- Modify: `helm-windows/src-tauri/src/file_service.rs`

- [ ] **Step 1: Add the `trash` dependency**

In `helm-windows/src-tauri/Cargo.toml`, under `[dependencies]`, add:

```toml
trash = "5"
```

(If the resolver rejects `5`, use the latest published `5.x`/`4.x` — the build step below surfaces it.)

- [ ] **Step 2: Write the failing allowlist test**

Append to the `mod tests` block in `file_service.rs` (before its closing `}` at the end of the file):

```rust
    #[test]
    fn formatter_argv_allowlist() {
        assert_eq!(formatter_argv("js", "/p/a.js"), Some(vec!["prettier".to_string(), "--stdin-filepath".to_string(), "/p/a.js".to_string()]));
        assert_eq!(formatter_argv("ts", "/p/a.ts"), Some(vec!["prettier".to_string(), "--stdin-filepath".to_string(), "/p/a.ts".to_string()]));
        assert_eq!(formatter_argv("py", "/p/a.py"), Some(vec!["black".to_string(), "-q".to_string(), "-".to_string()]));
        assert_eq!(formatter_argv("rs", "/p/a.rs"), Some(vec!["rustfmt".to_string(), "--emit".to_string(), "stdout".to_string()]));
        assert_eq!(formatter_argv("go", "/p/a.go"), Some(vec!["gofmt".to_string()]));
        assert_eq!(formatter_argv("cpp", "/p/a.cpp"), Some(vec!["clang-format".to_string(), "--assume-filename=/p/a.cpp".to_string()]));
        // unknown / no extension → no formatter
        assert_eq!(formatter_argv("txt", "/p/a.txt"), None);
        assert_eq!(formatter_argv("", "/p/a"), None);
    }

    #[test]
    fn format_unknown_extension_is_not_ok() {
        let root = tmp_root();
        let r = format(&root, "notes.txt", "hello", &ClaudeRuntime::Native);
        assert!(!r.ok);
        assert!(r.formatted.is_empty());
        assert!(!r.stderr.is_empty());
        // escape is refused
        assert!(!format(&root, "../escape.rs", "fn x(){}", &ClaudeRuntime::Native).ok);
        fs::remove_dir_all(&root).ok();
    }

    #[test]
    fn format_runs_rustfmt_when_available() {
        // rustfmt ships with the Rust toolchain used to run these tests.
        if Command::new("rustfmt").arg("--version").output().map(|o| !o.status.success()).unwrap_or(true) { return; }
        let root = tmp_root();
        let r = format(&root, "a.rs", "fn  main( ){let x=1;}", &ClaudeRuntime::Native);
        assert!(r.ok, "stderr: {}", r.stderr);
        assert!(r.formatted.contains("fn main()"));
        assert_ne!(r.formatted, "fn  main( ){let x=1;}");
        fs::remove_dir_all(&root).ok();
    }
```

- [ ] **Step 3: Run the tests to verify they fail**

Run: `cd ~/Workspace/personal/helm-windows && cargo test --manifest-path src-tauri/Cargo.toml file_service 2>&1 | tail -20`
Expected: compile error / failure — `formatter_argv` and `format` not yet defined.

- [ ] **Step 4: Implement the extension allowlist, the filter runners, and `format`**

Add these to `file_service.rs` (place the helpers near the other private fns; `format` near `write_file`). The native runner prepends the project's `node_modules/.bin` to `PATH` (so a project-local `prettier` resolves) and runs deadlock-safe (stdin on a background thread while `wait_with_output` drains stdout+stderr):

```rust
/// Lower-cased extension of a relative path, or "" if none.
fn ext_of(rel: &str) -> String {
    std::path::Path::new(rel).extension().map(|e| e.to_string_lossy().to_lowercase()).unwrap_or_default()
}

/// Built-in extension → formatter argv allowlist (program first). `abs` is the sandbox-validated
/// absolute path, used only as a filename hint where the formatter needs it for config/parser inference.
/// Returns None for unknown extensions (the caller keeps the original text).
fn formatter_argv(ext: &str, abs: &str) -> Option<Vec<String>> {
    let owned = |parts: &[&str]| -> Option<Vec<String>> { Some(parts.iter().map(|s| s.to_string()).collect()) };
    match ext {
        "js" | "jsx" | "ts" | "tsx" | "mjs" | "cjs" | "json" | "css" | "scss" | "less"
        | "html" | "vue" | "md" | "markdown" | "yaml" | "yml" =>
            Some(vec!["prettier".to_string(), "--stdin-filepath".to_string(), abs.to_string()]),
        "py" => owned(&["black", "-q", "-"]),
        "rs" => owned(&["rustfmt", "--emit", "stdout"]),
        "go" => owned(&["gofmt"]),
        "c" | "cc" | "cpp" | "cxx" | "h" | "hpp" | "hh" =>
            Some(vec!["clang-format".to_string(), format!("--assume-filename={abs}")]),
        _ => None,
    }
}

fn fmt_err(msg: &str) -> FileFormatResult {
    FileFormatResult { ok: false, formatted: String::new(), stderr: msg.to_string() }
}

/// Run a native filter command feeding `stdin` and capturing stdout/stderr.
/// Returns None if the program could not be spawned (formatter not installed).
/// stdin is written on a background thread so a large buffer can't deadlock against stdout.
fn run_filter(argv: &[String], stdin: &[u8], cwd: &str, extra_bin: &str) -> Option<std::process::Output> {
    use std::io::Write;
    use std::process::Stdio;
    let mut cmd = Command::new(&argv[0]);
    cmd.args(&argv[1..]).current_dir(cwd)
        .stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped());
    if let Ok(path) = std::env::var("PATH") {
        let sep = if cfg!(windows) { ";" } else { ":" };
        cmd.env("PATH", format!("{extra_bin}{sep}{path}"));
    }
    let mut child = cmd.spawn().ok()?;
    let mut si = child.stdin.take()?;
    let buf = stdin.to_vec();
    let writer = std::thread::spawn(move || { let _ = si.write_all(&buf); });
    let out = child.wait_with_output().ok()?;
    let _ = writer.join();
    Some(out)
}

/// Run a filter inside a WSL distro, feeding `stdin` and capturing stdout (unlike `wsl_run`,
/// which nulls stdout). stdin is written on a background thread to avoid a pipe deadlock.
fn wsl_filter(distro: &str, args: &[&str], stdin: &[u8]) -> Option<std::process::Output> {
    use std::io::Write;
    use std::process::Stdio;
    let mut cmd = Command::new("wsl");
    cmd.args(["-d", distro, "--"]).args(args)
        .stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped());
    let mut child = cmd.spawn().ok()?;
    let mut si = child.stdin.take()?;
    let buf = stdin.to_vec();
    let writer = std::thread::spawn(move || { let _ = si.write_all(&buf); });
    let out = child.wait_with_output().ok()?;
    let _ = writer.join();
    Some(out)
}

/// Format `content` with the language's formatter (chosen from the extension allowlist), feeding the
/// buffer on stdin and returning the formatted text. Never reads or writes the file on disk; the
/// sandbox-validated path is passed only as the formatter's filename hint where it needs one.
pub fn format(root: &str, rel: &str, content: &str, rt: &ClaudeRuntime) -> FileFormatResult {
    let Some(joined) = resolve_in_root(root, rel) else { return fmt_err("path escapes project root"); };
    let ext = ext_of(rel);
    let Some(argv) = formatter_argv(&ext, &joined) else {
        return fmt_err(&format!("no formatter for .{ext}"));
    };
    let take_output = |o: std::process::Output, content: &str| -> FileFormatResult {
        // Guard against a formatter that exits 0 but emits nothing on non-empty input (would blank the file).
        if o.status.success() && (!o.stdout.is_empty() || content.is_empty()) {
            FileFormatResult { ok: true, formatted: String::from_utf8_lossy(&o.stdout).to_string(), stderr: String::new() }
        } else {
            let err = String::from_utf8_lossy(&o.stderr).to_string();
            fmt_err(if err.is_empty() { "formatter failed" } else { &err })
        }
    };
    if let Some(distro) = wsl_distro(&joined, rt) {
        if !wsl_contained(distro, root, &joined) { return fmt_err("path escapes project root"); }
        let refs: Vec<&str> = argv.iter().map(|s| s.as_str()).collect();
        match wsl_filter(distro, &refs, content.as_bytes()) {
            Some(o) => take_output(o, content),
            None => fmt_err("formatter not available"),
        }
    } else {
        if !native_contained(root, &joined) { return fmt_err("path escapes project root"); }
        let extra_bin = format!("{root}/node_modules/.bin");
        match run_filter(&argv, content.as_bytes(), root, &extra_bin) {
            Some(o) => take_output(o, content),
            None => fmt_err("formatter not available"),
        }
    }
}
```

- [ ] **Step 5: Run the tests to verify they pass**

Run: `cd ~/Workspace/personal/helm-windows && cargo test --manifest-path src-tauri/Cargo.toml file_service 2>&1 | tail -20`
Expected: all `file_service` tests pass, including `formatter_argv_allowlist`, `format_unknown_extension_is_not_ok`, and `format_runs_rustfmt_when_available`.

- [ ] **Step 6: Commit**

```bash
cd ~/Workspace/personal/helm-windows && git add src-tauri/Cargo.toml src-tauri/Cargo.lock src-tauri/src/file_service.rs && git commit -m "feat(editor): Rust format op (allowlist, stdin->stdout, runtime-routed)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 3: Rust — `delete` → OS Trash (native) / hard delete (WSL)

**Files:**
- Modify: `helm-windows/src-tauri/src/file_service.rs`

- [ ] **Step 1: Write the failing trash test**

Append to the `mod tests` block in `file_service.rs`:

```rust
    #[test]
    fn delete_moves_native_file_to_trash() {
        let root = tmp_root();
        let rt = ClaudeRuntime::Native;
        let p = format!("{}/gone-{}.txt", root, uuid::Uuid::new_v4());
        let rel = std::path::Path::new(&p).file_name().unwrap().to_string_lossy().to_string();
        fs::write(&p, "bye").unwrap();
        let r = delete(&root, &rel, &rt);
        assert!(r.ok, "stderr: {}", r.stderr);
        assert!(r.trashed);
        assert!(!std::path::Path::new(&p).exists());
        // root + escape still refused
        assert!(!delete(&root, "/etc/passwd", &rt).ok);
        assert!(!delete(&root, "", &rt).ok);
        fs::remove_dir_all(&root).ok();
    }
```

- [ ] **Step 2: Run it to verify it fails**

Run: `cd ~/Workspace/personal/helm-windows && cargo test --manifest-path src-tauri/Cargo.toml delete_moves_native_file_to_trash 2>&1 | tail -15`
Expected: FAIL — `r.trashed` is false (current `delete` hard-deletes).

- [ ] **Step 3: Rewrite `delete` to use the OS Trash on native paths**

Replace the whole `pub fn delete(...)` body with:

```rust
pub fn delete(root: &str, rel: &str, rt: &ClaudeRuntime) -> FileOpResult {
    let Some(joined) = resolve_in_root(root, rel) else { return op_err("path escapes project root"); };
    // Never allow deleting the project root itself.
    if resolve_in_root(root, rel) == resolve_in_root(root, "") { return op_err("refusing to delete project root"); }
    if let Some(distro) = wsl_distro(&joined, rt) {
        if !wsl_contained(distro, root, &joined) { return op_err("path escapes project root"); }
        // No Recycle Bin inside WSL — hard delete.
        return match wsl_run(distro, &["rm", "-rf", "--", &joined], None) {
            Some(o) if o.status.success() => FileOpResult { ok: true, mtime: 0, trashed: false, stderr: String::new() },
            Some(o) => op_err(&String::from_utf8_lossy(&o.stderr)),
            None => op_err("cannot delete"),
        };
    }
    if !native_contained(root, &joined) { return op_err("path escapes project root"); }
    // Native (Windows Recycle Bin / macOS Trash): recoverable delete.
    match trash::delete(&joined) {
        Ok(_) => FileOpResult { ok: true, mtime: 0, trashed: true, stderr: String::new() },
        Err(e) => op_err(&format!("could not move to Trash: {e}")),
    }
}
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `cd ~/Workspace/personal/helm-windows && cargo test --manifest-path src-tauri/Cargo.toml file_service 2>&1 | tail -20`
Expected: all pass, including `delete_moves_native_file_to_trash` and the existing `create_rename_delete_and_escape_blocked` (which asserts `.ok` and that the file is gone — still true via trash).

- [ ] **Step 5: Commit**

```bash
cd ~/Workspace/personal/helm-windows && git add src-tauri/src/file_service.rs && git commit -m "feat(editor): Rust delete moves native files to the OS Trash (trashed flag)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 4: Swift — `format` op (allowlist + stdin→stdout)

**Files:**
- Modify: `Helm/Sources/HelmCore/Services/FileService.swift`
- Modify: `Helm/Tests/HelmCoreTests/FileServiceTests.swift`

The macOS Swift engine is native-only (no WSL), so `format` runs the formatter directly via `/usr/bin/env <program>` with `PATH` augmented by the project's `node_modules/.bin` and common bin dirs (so a project-local `prettier` resolves). stdin is written on a background queue and stderr read on another, so a large buffer can't deadlock against stdout.

- [ ] **Step 1: Write the failing tests**

Append to `FileServiceTests.swift` (before the final closing `}`):

```swift
    func testFormatterArgvAllowlist() {
        XCTAssertEqual(FileService.formatterArgv(ext: "js", abs: "/p/a.js"), ["prettier", "--stdin-filepath", "/p/a.js"])
        XCTAssertEqual(FileService.formatterArgv(ext: "py", abs: "/p/a.py"), ["black", "-q", "-"])
        XCTAssertEqual(FileService.formatterArgv(ext: "rs", abs: "/p/a.rs"), ["rustfmt", "--emit", "stdout"])
        XCTAssertEqual(FileService.formatterArgv(ext: "cpp", abs: "/p/a.cpp"), ["clang-format", "--assume-filename=/p/a.cpp"])
        XCTAssertNil(FileService.formatterArgv(ext: "txt", abs: "/p/a.txt"))
        XCTAssertNil(FileService.formatterArgv(ext: "", abs: "/p/a"))
    }

    func testFormatUnknownExtensionIsNotOk() async throws {
        let root = try tmpRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let r = await FileService.format(root: root, rel: "notes.txt", content: "hello")
        XCTAssertFalse(r.ok)
        XCTAssertEqual(r.formatted, "")
        XCTAssertFalse(r.stderr.isEmpty)
        let esc = await FileService.format(root: root, rel: "../escape.rs", content: "fn x(){}")
        XCTAssertFalse(esc.ok)
    }

    func testFormatRunsRustfmtWhenAvailable() async throws {
        // rustfmt resolves via the inherited shell PATH (Rust toolchain). Skip if unavailable.
        let probe = ProcessRunner.run(executable: "/usr/bin/env", arguments: ["rustfmt", "--version"], currentDirectory: NSTemporaryDirectory())
        guard probe.exitCode == 0 else { return }
        let root = try tmpRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let r = await FileService.format(root: root, rel: "a.rs", content: "fn  main( ){let x=1;}")
        XCTAssertTrue(r.ok, r.stderr)
        XCTAssertTrue(r.formatted.contains("fn main()"))
        XCTAssertNotEqual(r.formatted, "fn  main( ){let x=1;}")
    }
```

> Note: if `ProcessRunner.run` does not expose `.exitCode`, mirror whatever the existing `git`-availability checks use (e.g. the value used in `testListAllGitPreservesUnicodeFilenames`); the guard only needs to detect rustfmt's presence.

- [ ] **Step 2: Run them to verify they fail**

Run: `cd ~/Workspace/personal/Helm && swift test --filter FileServiceTests 2>&1 | tail -20`
Expected: compile error / failure — `formatterArgv` and `format` not yet defined.

- [ ] **Step 3: Implement `formatterArgv`, `runFilter`, and `format`**

Add to `FileService.swift` (helpers near the other private fns; `format` near `write`/`delete`):

```swift
    /// Lower-cased extension of a relative path, or "" if none.
    private static func extOf(_ rel: String) -> String { (rel as NSString).pathExtension.lowercased() }

    /// Built-in extension → formatter argv allowlist (program first). `abs` is the sandbox-validated
    /// absolute path, used only as a filename hint where the formatter needs it. nil for unknown extensions.
    static func formatterArgv(ext: String, abs: String) -> [String]? {
        switch ext {
        case "js", "jsx", "ts", "tsx", "mjs", "cjs", "json", "css", "scss", "less",
             "html", "vue", "md", "markdown", "yaml", "yml":
            return ["prettier", "--stdin-filepath", abs]
        case "py": return ["black", "-q", "-"]
        case "rs": return ["rustfmt", "--emit", "stdout"]
        case "go": return ["gofmt"]
        case "c", "cc", "cpp", "cxx", "h", "hpp", "hh":
            return ["clang-format", "--assume-filename=\(abs)"]
        default: return nil
        }
    }

    /// Run a filter via `/usr/bin/env <argv>`, feeding `stdin` and capturing stdout/stderr.
    /// PATH is augmented with the project's node_modules/.bin and common bin dirs. nil if it can't launch.
    /// stdin is written and stderr read on background queues so a large buffer can't deadlock against stdout.
    private static func runFilter(argv: [String], stdin: Data, cwd: String, extraBin: String) -> (ok: Bool, out: Data, err: String)? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = argv
        p.currentDirectoryURL = URL(fileURLWithPath: cwd)
        var env = ProcessInfo.processInfo.environment
        let path = env["PATH"] ?? "/usr/bin:/bin"
        env["PATH"] = "\(extraBin):/opt/homebrew/bin:/usr/local/bin:\(path)"
        p.environment = env
        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        p.standardInput = inPipe; p.standardOutput = outPipe; p.standardError = errPipe
        do { try p.run() } catch { return nil }
        DispatchQueue.global().async {
            inPipe.fileHandleForWriting.write(stdin)
            try? inPipe.fileHandleForWriting.close()
        }
        var errData = Data()
        let sem = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            sem.signal()
        }
        let out = outPipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        sem.wait()
        return (p.terminationStatus == 0, out, String(decoding: errData, as: UTF8.self))
    }

    /// Format `content` with the language's formatter (chosen from the extension allowlist), feeding the
    /// buffer on stdin and returning the formatted text. Never reads or writes the file on disk.
    public static func format(root: String, rel: String, content: String) async -> FileFormatResult {
        await sync {
            guard let joined = resolveInRoot(root: root, rel: rel), canonicalContained(root: root, joined: joined) else {
                return FileFormatResult(ok: false, stderr: "path escapes project root")
            }
            let ext = extOf(rel)
            guard let argv = formatterArgv(ext: ext, abs: joined) else {
                return FileFormatResult(ok: false, stderr: "no formatter for .\(ext)")
            }
            guard let r = runFilter(argv: argv, stdin: Data(content.utf8), cwd: root, extraBin: "\(root)/node_modules/.bin") else {
                return FileFormatResult(ok: false, stderr: "formatter not available")
            }
            // Guard against a formatter that exits 0 but emits nothing on non-empty input.
            if r.ok && (!r.out.isEmpty || content.isEmpty) {
                return FileFormatResult(ok: true, formatted: String(decoding: r.out, as: UTF8.self))
            }
            return FileFormatResult(ok: false, stderr: r.err.isEmpty ? "formatter failed" : r.err)
        }
    }
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `cd ~/Workspace/personal/Helm && swift test --filter FileServiceTests 2>&1 | tail -20`
Expected: all pass, including the three new `testFormat*` tests.

- [ ] **Step 5: Commit**

```bash
cd ~/Workspace/personal/Helm && git add Sources/HelmCore/Services/FileService.swift Tests/HelmCoreTests/FileServiceTests.swift && git commit -m "feat(editor): Swift format op (allowlist, stdin->stdout)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 5: Swift — `delete` → macOS Trash

**Files:**
- Modify: `Helm/Sources/HelmCore/Services/FileService.swift`
- Modify: `Helm/Tests/HelmCoreTests/FileServiceTests.swift`

- [ ] **Step 1: Write the failing trash test**

Append to `FileServiceTests.swift`:

```swift
    func testDeleteMovesFileToTrash() async throws {
        let root = try tmpRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let name = "gone-\(UUID().uuidString).txt"
        try "bye".write(toFile: "\(root)/\(name)", atomically: true, encoding: .utf8)
        let r = await FileService.delete(root: root, rel: name)
        XCTAssertTrue(r.ok, r.stderr)
        XCTAssertTrue(r.trashed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: "\(root)/\(name)"))
        // root + escape still refused
        let bad = await FileService.delete(root: root, rel: "/etc/passwd")
        XCTAssertFalse(bad.ok)
    }
```

- [ ] **Step 2: Run it to verify it fails**

Run: `cd ~/Workspace/personal/Helm && swift test --filter FileServiceTests/testDeleteMovesFileToTrash 2>&1 | tail -15`
Expected: FAIL — `r.trashed` is false (current `delete` uses `removeItem`).

- [ ] **Step 3: Switch `delete` to `trashItem`**

In `FileService.swift`, replace the body of the existing `public static func delete(...)`'s do/catch:

```swift
            do {
                try FileManager.default.trashItem(at: URL(fileURLWithPath: joined), resultingItemURL: nil)
                return FileOpResult(ok: true, trashed: true)
            } catch { return opErr("could not move to Trash: \(error.localizedDescription)") }
```

(The path-sandbox and root guard lines above the do/catch are unchanged.)

- [ ] **Step 4: Run the tests to verify they pass**

Run: `cd ~/Workspace/personal/Helm && swift test --filter FileServiceTests 2>&1 | tail -20`
Expected: all pass, including `testDeleteMovesFileToTrash` and the existing `testCreateRenameDeleteAndEscapeBlocked` (asserts `.ok` and that the file is gone — still true via trash).

- [ ] **Step 5: Commit**

```bash
cd ~/Workspace/personal/Helm && git add Sources/HelmCore/Services/FileService.swift Tests/HelmCoreTests/FileServiceTests.swift && git commit -m "feat(editor): Swift delete moves files to the macOS Trash (trashed flag)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Manual smoke test (environment-dependent paths the unit tests can't cover)

- **Format (real formatters):** in a JS/TS project with `prettier` in `node_modules/.bin`, call `format` on a messy buffer → returns reformatted text; in a Python file with `black` installed → reformatted; a file with no installed formatter → `ok:false` with a clear `stderr` (caller keeps original).
- **WSL routing (Windows):** on a WSL-resident project, `format` runs the formatter inside the distro (stdin→stdout) and `delete` hard-deletes (`trashed:false`); on a native Windows project, `delete` moves to the Recycle Bin (`trashed:true`).
- **Trash recovery:** delete a file → it appears in macOS Trash / Windows Recycle Bin and can be restored.

## Self-Review

**Spec coverage:** Feature #3 Format — `format(root, rel, content, runtime) -> { ok, formatted, stderr }`, extension→formatter allowlist (`prettier`/`black`/`rustfmt`/`gofmt`/`clang-format`), stdin→stdout (never reads disk), sandbox-validated path used only as the filename hint, runtime-routed, `ok:false` keeps original. Feature #6 Trash delete — native → OS Trash/Recycle Bin (`FileManager.trashItem` / `trash` crate), WSL → hard `rm -rf`, `trashed` flag on the result. Both engines mirrored; TDD on the testable paths (allowlist, unknown-extension, native trash, escape/root guard) plus a guarded real-rustfmt end-to-end; the environment-dependent formatter/WSL/Recycle-Bin paths are manual-smoke per the spec.

**Placeholder scan:** none — complete code in every step. The one soft spot (`ProcessRunner.run` exit-code accessor name in the Swift rustfmt guard) has an explicit fallback to the existing git-availability pattern.

**Type consistency:** `FileFormatResult { ok, formatted, stderr }` and the added `FileOpResult.trashed` match snake_case across Swift/Rust (`trashed` is single-word, identical on the wire). `format` is `format(root:rel:content:)` (Swift, native-only) / `format(root, rel, content, rt)` (Rust); `delete` signatures are unchanged. `formatterArgv`/`formatter_argv` return the same argv vectors in both languages. The deadlock-safe filter runners mirror the stdin-on-background-thread pattern (Rust `wait_with_output` drains stdout+stderr; Swift reads stderr on a second queue).

**Deliberate limits:** native trash failure surfaces `ok:false` rather than silently hard-deleting (the confirmed hard-delete fallback is a Plan 4 route-level `force` flag); formatter binary/PATH resolution and WSL formatter execution are manual-smoke (consistent with existing WSL routing); the empty-stdout-on-non-empty-input guard prevents a misbehaving formatter from blanking a file.
