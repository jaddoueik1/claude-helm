# Editor File-API Engine Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build the shared, sandboxed file-access engine (list dir / read / write / create / rename / delete) in both codebases — Rust `file_service` + Swift `FileService` — that every editor surface will call.

**Architecture:** Mirror the existing git engine exactly. Rust: serde models in `crates/helm-core/src/file_models.rs`, ops in `src-tauri/src/file_service.rs`, runtime-routed (native `std::fs` vs `wsl -d <distro> -- …`) like `git_service::git()`. Swift: Codable models in `Sources/HelmCore/Models/FileModels.swift`, ops in `Sources/HelmCore/Services/FileService.swift` using `FileManager` (macOS has no WSL). Both enforce a **path sandbox** (every request path resolved relative to the project root and contained — reject absolute, `..`, drive-letter, and symlink escape), a **binary guard** (refuse non-UTF-8), and a **size cap** (refuse files over 2 MiB). The wire contract is **snake_case**.

**Tech Stack:** Rust (`std::fs`, `std::process::Command`, serde), Swift (`FileManager`, `Codable`); `cargo test` + `swift test` for the engine (TDD on the `Native` runtime; WSL routing is build-verified by analogy to `git()`).

**Plan scope note:** This is **Plan 1 of 5** for the in-app editor (spec: `docs/superpowers/specs/2026-06-29-in-app-editor-design.md`). It is engine-only — no servers, routes, or UI (those are Plans 2–5). `language` is NOT returned by `read` (the editor derives it from the filename in one place — DRY); over-cap and binary files are **refused** (never partial content — partial content would corrupt the file on save).

---

## Shared constants & contract (both languages)

- **Max editable size:** `2 * 1024 * 1024` bytes (2 MiB). Over → refuse with `too_large: true`, no content.
- **Binary:** bytes contain a NUL (`0x00`) or are not valid UTF-8 → refuse with `binary: true`, no content.
- **`mtime`:** integer seconds since the Unix epoch.
- **Paths:** the API speaks **project-relative** paths only (never absolute). `path == ""` means the project root. The engine joins onto the trusted project root and contains the result.

Models (identical fields, snake_case on the wire):
- `FileEntry { name: string, path: string (relative), is_dir: bool }`
- `FileReadResult { ok, content, mtime, binary, too_large, stderr }`
- `FileOpResult { ok, mtime, stderr }`

---

## File Structure

- **Create** `crates/helm-core/src/file_models.rs` — Rust serde models.
- **Modify** `crates/helm-core/src/lib.rs` — `pub mod file_models;`.
- **Create** `src-tauri/src/file_service.rs` — Rust ops + sandbox + WSL routing.
- **Modify** `src-tauri/src/lib.rs` — `mod file_service;`.
- **Create** `Sources/HelmCore/Models/FileModels.swift` — Swift Codable models + `FileJSON`.
- **Create** `Sources/HelmCore/Services/FileService.swift` — Swift ops + sandbox.
- **Create** `Tests/HelmCoreTests/FileServiceTests.swift` — Swift tests.

---

## Task 1: Rust file models

**Files:**
- Create: `crates/helm-core/src/file_models.rs`
- Modify: `crates/helm-core/src/lib.rs`

- [ ] **Step 1: Create the models**

`crates/helm-core/src/file_models.rs`:

```rust
use serde::Serialize;

/// One directory entry (file or folder). `path` is relative to the project root.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct FileEntry {
    pub name: String,
    pub path: String,
    pub is_dir: bool,
}

/// Result of reading a file. On refusal (`binary`/`too_large`), `content` is empty.
#[derive(Debug, Clone, PartialEq, Serialize, Default)]
pub struct FileReadResult {
    pub ok: bool,
    pub content: String,
    pub mtime: i64,
    pub binary: bool,
    pub too_large: bool,
    pub stderr: String,
}

/// Result of a mutating file op. `mtime` is the file's new mtime after a write (else 0).
#[derive(Debug, Clone, PartialEq, Serialize, Default)]
pub struct FileOpResult {
    pub ok: bool,
    pub mtime: i64,
    pub stderr: String,
}
```

- [ ] **Step 2: Register the module**

In `crates/helm-core/src/lib.rs`, add alongside the other `pub mod` lines (e.g. near `pub mod git_diff;`):

```rust
pub mod file_models;
```

- [ ] **Step 3: Build to verify it compiles**

Run: `cd ~/Workspace/personal/helm-windows && cargo build -p helm-core`
Expected: Build succeeds.

- [ ] **Step 4: Commit**

```bash
cd ~/Workspace/personal/helm-windows
git add crates/helm-core/src/file_models.rs crates/helm-core/src/lib.rs
git commit -m "feat(editor): add Rust file models

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 2: Rust path sandbox (TDD)

The security core. `resolve_in_root` is a pure lexical join+containment that works for native AND WSL paths; `native_contained` adds symlink-escape protection for native paths.

**Files:**
- Create: `src-tauri/src/file_service.rs`
- Modify: `src-tauri/src/lib.rs`

- [ ] **Step 1: Register the module + write the failing test**

In `src-tauri/src/lib.rs`, add alongside `mod git_service;`:

```rust
mod file_service;
```

Create `src-tauri/src/file_service.rs` with the test module first:

```rust
use helm_core::file_models::{FileEntry, FileOpResult, FileReadResult};
use helm_core::model::ClaudeRuntime;
use std::process::Command;

pub const MAX_FILE_BYTES: u64 = 2 * 1024 * 1024;

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    fn tmp_root() -> String {
        let dir = std::env::temp_dir().join(format!("helm-fs-{}", uuid::Uuid::new_v4()));
        fs::create_dir_all(&dir).unwrap();
        dir.to_string_lossy().to_string()
    }

    #[test]
    fn resolve_in_root_contains_paths() {
        let root = "/Users/x/proj";
        assert_eq!(resolve_in_root(root, ""), Some("/Users/x/proj".to_string()));
        assert_eq!(resolve_in_root(root, "src/main.rs"), Some("/Users/x/proj/src/main.rs".to_string()));
        assert_eq!(resolve_in_root(root, "./a/./b"), Some("/Users/x/proj/a/b".to_string()));
        // escapes / absolutes / drive letters are rejected
        assert_eq!(resolve_in_root(root, "../etc/passwd"), None);
        assert_eq!(resolve_in_root(root, "a/../../b"), None);
        assert_eq!(resolve_in_root(root, "/etc/passwd"), None);
        assert_eq!(resolve_in_root(root, "C:\\Windows"), None);
    }

    #[test]
    fn native_contained_blocks_symlink_escape() {
        let root = tmp_root();
        let outside = tmp_root();
        fs::write(format!("{}/secret.txt", outside), "x").unwrap();
        // a symlink inside root pointing outside
        let link = format!("{}/link", root);
        #[cfg(unix)]
        std::os::unix::fs::symlink(&outside, &link).unwrap();
        // direct child is fine
        assert!(native_contained(&root, &format!("{}/ok.txt", root)));
        // following the symlink escapes root
        #[cfg(unix)]
        assert!(!native_contained(&root, &format!("{}/link/secret.txt", link)));
        fs::remove_dir_all(&root).ok();
        fs::remove_dir_all(&outside).ok();
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd ~/Workspace/personal/helm-windows && cargo test -p helm resolve_in_root_contains_paths`
Expected: FAIL — `resolve_in_root`/`native_contained` not defined.

- [ ] **Step 3: Implement the sandbox**

Add to `file_service.rs` (above the test module):

```rust
/// Join `rel` onto `root` and confirm the result stays inside `root` by a purely
/// lexical check that works for native and WSL paths alike. Rejects absolute paths,
/// drive letters, and any `..` traversal. Returns the joined path in the root's own
/// separator style, or None if `rel` would escape.
pub fn resolve_in_root(root: &str, rel: &str) -> Option<String> {
    if rel.contains(':') {
        return None; // Windows drive / ADS
    }
    if rel.starts_with('/') || rel.starts_with('\\') {
        return None; // absolute path — the API speaks project-relative paths only
    }
    let windows_root = matches!(root.as_bytes().get(1), Some(b':')) || (root.contains('\\') && !root.contains('/'));
    let base = root.trim_end_matches(['/', '\\']).to_string();
    let mut parts: Vec<&str> = Vec::new();
    for seg in rel.split(|c| c == '/' || c == '\\') {
        match seg {
            "" | "." => continue,
            ".." => return None,
            s => parts.push(s),
        }
    }
    if parts.is_empty() {
        return Some(base);
    }
    let sep = if windows_root { "\\" } else { "/" };
    Some(format!("{}{}{}", base, sep, parts.join(sep)))
}

/// Defense-in-depth for NATIVE paths: canonicalize the deepest existing ancestor of
/// `joined` and confirm it resolves inside the canonicalized `root` — catching symlinks
/// that escape the project. (WSL-resident paths skip this; they rely on the lexical guard.)
fn native_contained(root: &str, joined: &str) -> bool {
    use std::path::Path;
    let Ok(root_canon) = std::fs::canonicalize(root) else { return false; };
    let mut p = Path::new(joined);
    let existing = loop {
        if p.exists() {
            break Some(p.to_path_buf());
        }
        match p.parent() {
            Some(par) if !par.as_os_str().is_empty() => p = par,
            _ => break None,
        }
    };
    match existing.and_then(|a| std::fs::canonicalize(a).ok()) {
        Some(c) => c.starts_with(&root_canon),
        None => false,
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `cd ~/Workspace/personal/helm-windows && cargo test -p helm resolve_in_root_contains_paths native_contained_blocks_symlink_escape`
Expected: PASS (both).

- [ ] **Step 5: Commit**

```bash
cd ~/Workspace/personal/helm-windows
git add src-tauri/src/file_service.rs src-tauri/src/lib.rs
git commit -m "feat(editor): add Rust path sandbox (resolve_in_root + native_contained)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 3: Rust file ops (TDD on native; WSL routing by analogy)

**Files:**
- Modify: `src-tauri/src/file_service.rs`

- [ ] **Step 1: Write the failing tests**

Add to the `mod tests` in `file_service.rs`:

```rust
    #[test]
    fn write_read_roundtrip_and_listing() {
        let root = tmp_root();
        let rt = ClaudeRuntime::Native;
        // write then read
        let w = write_file(&root, "dir/a.txt", "hello", &rt);
        assert!(w.ok, "{}", w.stderr);
        let r = read_file(&root, "dir/a.txt", &rt);
        assert!(r.ok && !r.binary && !r.too_large);
        assert_eq!(r.content, "hello");
        assert!(r.mtime > 0);
        // listing the root shows the new dir
        let entries = list_dir(&root, "", &rt);
        assert!(entries.iter().any(|e| e.name == "dir" && e.is_dir && e.path == "dir"));
        // listing the subdir shows the file with a relative path
        let sub = list_dir(&root, "dir", &rt);
        assert!(sub.iter().any(|e| e.name == "a.txt" && !e.is_dir && e.path == "dir/a.txt"));
        fs::remove_dir_all(&root).ok();
    }

    #[test]
    fn read_refuses_binary_and_oversize() {
        let root = tmp_root();
        let rt = ClaudeRuntime::Native;
        fs::write(format!("{}/bin", root), [0u8, 1, 2, 3]).unwrap();
        let b = read_file(&root, "bin", &rt);
        assert!(b.binary && !b.ok && b.content.is_empty());
        fs::write(format!("{}/big", root), vec![b'a'; (MAX_FILE_BYTES + 1) as usize]).unwrap();
        let big = read_file(&root, "big", &rt);
        assert!(big.too_large && !big.ok && big.content.is_empty());
        fs::remove_dir_all(&root).ok();
    }

    #[test]
    fn create_rename_delete_and_escape_blocked() {
        let root = tmp_root();
        let rt = ClaudeRuntime::Native;
        assert!(create(&root, "newdir", "dir", &rt).ok);
        assert!(create(&root, "newdir/f.txt", "file", &rt).ok);
        assert!(rename(&root, "newdir/f.txt", "newdir/g.txt", &rt).ok);
        assert!(read_file(&root, "newdir/g.txt", &rt).ok);
        assert!(delete(&root, "newdir/g.txt", &rt).ok);
        assert!(!read_file(&root, "newdir/g.txt", &rt).ok);
        // escape is refused at every op
        assert!(!read_file(&root, "../escape", &rt).ok);
        assert!(!write_file(&root, "../escape", "x", &rt).ok);
        assert!(!delete(&root, "/etc/passwd", &rt).ok);
        fs::remove_dir_all(&root).ok();
    }
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd ~/Workspace/personal/helm-windows && cargo test -p helm write_read_roundtrip_and_listing`
Expected: FAIL — ops not defined.

- [ ] **Step 3: Implement the ops**

Add to `file_service.rs` (above the test module). The `wsl_distro` helper picks the WSL exec path exactly like `git()`:

```rust
/// Returns the WSL distro to exec into, if this path is Linux-resident under a WSL runtime.
fn wsl_distro<'a>(path: &str, runtime: &'a ClaudeRuntime) -> Option<&'a str> {
    if let ClaudeRuntime::Wsl { distro } = runtime {
        if path.starts_with('/') && !path.starts_with("/mnt/") {
            return Some(distro);
        }
    }
    None
}

/// Run a command inside the given WSL distro, optionally feeding `stdin`.
fn wsl_run(distro: &str, args: &[&str], stdin: Option<&[u8]>) -> Option<std::process::Output> {
    use std::io::Write;
    let mut cmd = Command::new("wsl");
    cmd.args(["-d", distro, "--"]);
    cmd.args(args);
    if stdin.is_some() {
        cmd.stdin(std::process::Stdio::piped());
        cmd.stdout(std::process::Stdio::null());
    }
    let mut child = cmd.spawn().ok()?;
    if let Some(bytes) = stdin {
        child.stdin.take()?.write_all(bytes).ok()?;
    }
    child.wait_with_output().ok()
}

fn op_err(msg: &str) -> FileOpResult {
    FileOpResult { ok: false, mtime: 0, stderr: msg.to_string() }
}

fn read_err(msg: &str) -> FileReadResult {
    FileReadResult { ok: false, stderr: msg.to_string(), ..Default::default() }
}

/// Mtime (epoch secs) of a native path, or 0.
fn native_mtime(path: &str) -> i64 {
    std::fs::metadata(path)
        .and_then(|m| m.modified())
        .ok()
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

pub fn list_dir(root: &str, rel: &str, rt: &ClaudeRuntime) -> Vec<FileEntry> {
    let Some(joined) = resolve_in_root(root, rel) else { return vec![]; };
    let rel_prefix = rel.trim_matches('/').trim_matches('\\');
    let mk_path = |name: &str| if rel_prefix.is_empty() { name.to_string() } else { format!("{}/{}", rel_prefix, name) };
    let mut out: Vec<FileEntry> = Vec::new();
    if let Some(distro) = wsl_distro(&joined, rt) {
        // `ls -1Ap` lists names (hidden too), dirs get a trailing '/'.
        let Some(o) = wsl_run(distro, &["ls", "-1Ap", "--", &joined], None) else { return vec![]; };
        for line in String::from_utf8_lossy(&o.stdout).lines() {
            if line.is_empty() { continue; }
            let is_dir = line.ends_with('/');
            let name = line.trim_end_matches('/').to_string();
            out.push(FileEntry { path: mk_path(&name), name, is_dir });
        }
    } else {
        if !native_contained(root, &joined) { return vec![]; }
        let Ok(rd) = std::fs::read_dir(&joined) else { return vec![]; };
        for entry in rd.flatten() {
            let name = entry.file_name().to_string_lossy().to_string();
            let is_dir = entry.file_type().map(|t| t.is_dir()).unwrap_or(false);
            out.push(FileEntry { path: mk_path(&name), name, is_dir });
        }
    }
    out.sort_by(|a, b| (b.is_dir, a.name.to_lowercase()).cmp(&(a.is_dir, b.name.to_lowercase())));
    out
}

pub fn read_file(root: &str, rel: &str, rt: &ClaudeRuntime) -> FileReadResult {
    let Some(joined) = resolve_in_root(root, rel) else { return read_err("path escapes project root"); };
    let (bytes, mtime) = if let Some(distro) = wsl_distro(&joined, rt) {
        let size = wsl_run(distro, &["stat", "-c", "%s", "--", &joined], None)
            .map(|o| String::from_utf8_lossy(&o.stdout).trim().parse::<u64>().unwrap_or(0))
            .unwrap_or(0);
        if size > MAX_FILE_BYTES {
            return FileReadResult { too_large: true, ..Default::default() };
        }
        let Some(o) = wsl_run(distro, &["cat", "--", &joined], None) else { return read_err("cannot read file"); };
        if !o.status.success() { return read_err(&String::from_utf8_lossy(&o.stderr)); }
        let mt = wsl_run(distro, &["stat", "-c", "%Y", "--", &joined], None)
            .map(|o| String::from_utf8_lossy(&o.stdout).trim().parse::<i64>().unwrap_or(0))
            .unwrap_or(0);
        (o.stdout, mt)
    } else {
        if !native_contained(root, &joined) { return read_err("path escapes project root"); }
        let Ok(meta) = std::fs::metadata(&joined) else { return read_err("cannot stat file"); };
        if meta.len() > MAX_FILE_BYTES {
            return FileReadResult { too_large: true, ..Default::default() };
        }
        let Ok(b) = std::fs::read(&joined) else { return read_err("cannot read file"); };
        (b, native_mtime(&joined))
    };
    if bytes.contains(&0) {
        return FileReadResult { binary: true, ..Default::default() };
    }
    match String::from_utf8(bytes) {
        Ok(content) => FileReadResult { ok: true, content, mtime, ..Default::default() },
        Err(_) => FileReadResult { binary: true, ..Default::default() },
    }
}

pub fn write_file(root: &str, rel: &str, content: &str, rt: &ClaudeRuntime) -> FileOpResult {
    let Some(joined) = resolve_in_root(root, rel) else { return op_err("path escapes project root"); };
    if let Some(distro) = wsl_distro(&joined, rt) {
        match wsl_run(distro, &["tee", "--", &joined], Some(content.as_bytes())) {
            Some(o) if o.status.success() => {
                let mt = wsl_run(distro, &["stat", "-c", "%Y", "--", &joined], None)
                    .map(|o| String::from_utf8_lossy(&o.stdout).trim().parse::<i64>().unwrap_or(0))
                    .unwrap_or(0);
                FileOpResult { ok: true, mtime: mt, stderr: String::new() }
            }
            Some(o) => op_err(&String::from_utf8_lossy(&o.stderr)),
            None => op_err("cannot write file"),
        }
    } else {
        if !native_contained(root, &joined) { return op_err("path escapes project root"); }
        match std::fs::write(&joined, content) {
            Ok(_) => FileOpResult { ok: true, mtime: native_mtime(&joined), stderr: String::new() },
            Err(e) => op_err(&e.to_string()),
        }
    }
}

pub fn create(root: &str, rel: &str, kind: &str, rt: &ClaudeRuntime) -> FileOpResult {
    let Some(joined) = resolve_in_root(root, rel) else { return op_err("path escapes project root"); };
    if let Some(distro) = wsl_distro(&joined, rt) {
        let args: Vec<&str> = if kind == "dir" { vec!["mkdir", "-p", "--", &joined] } else { vec!["touch", "--", &joined] };
        return match wsl_run(distro, &args, None) {
            Some(o) if o.status.success() => FileOpResult { ok: true, mtime: 0, stderr: String::new() },
            Some(o) => op_err(&String::from_utf8_lossy(&o.stderr)),
            None => op_err("cannot create"),
        };
    }
    if !native_contained(root, &joined) { return op_err("path escapes project root"); }
    let res = if kind == "dir" {
        std::fs::create_dir_all(&joined)
    } else {
        if let Some(parent) = std::path::Path::new(&joined).parent() { let _ = std::fs::create_dir_all(parent); }
        std::fs::OpenOptions::new().write(true).create(true).truncate(false).open(&joined).map(|_| ())
    };
    match res {
        Ok(_) => FileOpResult { ok: true, mtime: 0, stderr: String::new() },
        Err(e) => op_err(&e.to_string()),
    }
}

pub fn rename(root: &str, from_rel: &str, to_rel: &str, rt: &ClaudeRuntime) -> FileOpResult {
    let (Some(from), Some(to)) = (resolve_in_root(root, from_rel), resolve_in_root(root, to_rel)) else {
        return op_err("path escapes project root");
    };
    if let Some(distro) = wsl_distro(&from, rt) {
        return match wsl_run(distro, &["mv", "--", &from, &to], None) {
            Some(o) if o.status.success() => FileOpResult { ok: true, mtime: 0, stderr: String::new() },
            Some(o) => op_err(&String::from_utf8_lossy(&o.stderr)),
            None => op_err("cannot rename"),
        };
    }
    if !native_contained(root, &from) || !native_contained(root, &to) { return op_err("path escapes project root"); }
    match std::fs::rename(&from, &to) {
        Ok(_) => FileOpResult { ok: true, mtime: 0, stderr: String::new() },
        Err(e) => op_err(&e.to_string()),
    }
}

pub fn delete(root: &str, rel: &str, rt: &ClaudeRuntime) -> FileOpResult {
    let Some(joined) = resolve_in_root(root, rel) else { return op_err("path escapes project root"); };
    // Never allow deleting the project root itself.
    if resolve_in_root(root, rel) == resolve_in_root(root, "") { return op_err("refusing to delete project root"); }
    if let Some(distro) = wsl_distro(&joined, rt) {
        return match wsl_run(distro, &["rm", "-rf", "--", &joined], None) {
            Some(o) if o.status.success() => FileOpResult { ok: true, mtime: 0, stderr: String::new() },
            Some(o) => op_err(&String::from_utf8_lossy(&o.stderr)),
            None => op_err("cannot delete"),
        };
    }
    if !native_contained(root, &joined) { return op_err("path escapes project root"); }
    let path = std::path::Path::new(&joined);
    let res = if path.is_dir() { std::fs::remove_dir_all(path) } else { std::fs::remove_file(path) };
    match res {
        Ok(_) => FileOpResult { ok: true, mtime: 0, stderr: String::new() },
        Err(e) => op_err(&e.to_string()),
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `cd ~/Workspace/personal/helm-windows && cargo test -p helm file_service`
Expected: PASS (all `file_service::tests::*`).

- [ ] **Step 5: Build the whole crate**

Run: `cd ~/Workspace/personal/helm-windows && cargo build`
Expected: Build succeeds (WSL branches compile).

- [ ] **Step 6: Commit**

```bash
cd ~/Workspace/personal/helm-windows
git add src-tauri/src/file_service.rs
git commit -m "feat(editor): add Rust file ops (list/read/write/create/rename/delete) with guards + WSL routing

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 4: Swift file models

**Files:**
- Create: `Sources/HelmCore/Models/FileModels.swift`

- [ ] **Step 1: Create the models + JSON encoder**

`Sources/HelmCore/Models/FileModels.swift`:

```swift
import Foundation

public struct FileEntry: Identifiable, Sendable, Hashable, Codable {
    public var name: String
    public var path: String
    public var isDir: Bool
    public var id: String { path }
    public init(name: String, path: String, isDir: Bool) {
        self.name = name; self.path = path; self.isDir = isDir
    }
}

public struct FileReadResult: Sendable, Equatable, Codable {
    public var ok: Bool
    public var content: String
    public var mtime: Int
    public var binary: Bool
    public var tooLarge: Bool
    public var stderr: String
    public init(ok: Bool = false, content: String = "", mtime: Int = 0,
                binary: Bool = false, tooLarge: Bool = false, stderr: String = "") {
        self.ok = ok; self.content = content; self.mtime = mtime
        self.binary = binary; self.tooLarge = tooLarge; self.stderr = stderr
    }
}

public struct FileOpResult: Sendable, Equatable, Codable {
    public var ok: Bool
    public var mtime: Int
    public var stderr: String
    public init(ok: Bool = false, mtime: Int = 0, stderr: String = "") {
        self.ok = ok; self.mtime = mtime; self.stderr = stderr
    }
}

/// JSON encoder for the file API — snake_case wire format, matching the Rust serde output.
public enum FileJSON {
    public static func encode<T: Encodable>(_ value: T) -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return (try? encoder.encode(value)) ?? Data("null".utf8)
    }
}
```

- [ ] **Step 2: Build to verify it compiles**

Run: `cd ~/Workspace/personal/Helm && swift build`
Expected: Build succeeds.

- [ ] **Step 3: Commit**

```bash
cd ~/Workspace/personal/Helm
git add Sources/HelmCore/Models/FileModels.swift
git commit -m "feat(editor): add Swift file models

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 5: Swift FileService + sandbox (TDD)

macOS has no WSL, so `FileService` uses `FileManager` directly. The sandbox mirrors the Rust one: a lexical `resolveInRoot` plus a `canonicalContained` symlink check.

**Files:**
- Create: `Sources/HelmCore/Services/FileService.swift`
- Create: `Tests/HelmCoreTests/FileServiceTests.swift`

- [ ] **Step 1: Write the failing tests**

`Tests/HelmCoreTests/FileServiceTests.swift`:

```swift
import XCTest
@testable import HelmCore

final class FileServiceTests: XCTestCase {
    private func tmpRoot() throws -> String {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("helm-fs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.path
    }

    func testResolveInRootContainsPaths() {
        let root = "/Users/x/proj"
        XCTAssertEqual(FileService.resolveInRoot(root: root, rel: ""), "/Users/x/proj")
        XCTAssertEqual(FileService.resolveInRoot(root: root, rel: "src/main.swift"), "/Users/x/proj/src/main.swift")
        XCTAssertEqual(FileService.resolveInRoot(root: root, rel: "./a/./b"), "/Users/x/proj/a/b")
        XCTAssertNil(FileService.resolveInRoot(root: root, rel: "../etc/passwd"))
        XCTAssertNil(FileService.resolveInRoot(root: root, rel: "a/../../b"))
        XCTAssertNil(FileService.resolveInRoot(root: root, rel: "/etc/passwd"))
    }

    func testWriteReadRoundTripAndListing() async throws {
        let root = try tmpRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let w = await FileService.write(root: root, rel: "dir/a.txt", content: "hello")
        XCTAssertTrue(w.ok, w.stderr)
        let r = await FileService.read(root: root, rel: "dir/a.txt")
        XCTAssertTrue(r.ok); XCTAssertFalse(r.binary); XCTAssertFalse(r.tooLarge)
        XCTAssertEqual(r.content, "hello")
        XCTAssertGreaterThan(r.mtime, 0)
        let entries = await FileService.listDir(root: root, rel: "")
        XCTAssertTrue(entries.contains { $0.name == "dir" && $0.isDir && $0.path == "dir" })
        let sub = await FileService.listDir(root: root, rel: "dir")
        XCTAssertTrue(sub.contains { $0.name == "a.txt" && !$0.isDir && $0.path == "dir/a.txt" })
    }

    func testRefusesBinaryAndOversize() async throws {
        let root = try tmpRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        Data([0, 1, 2, 3]).write(toFile: "\(root)/bin", atomically: true)
        let b = await FileService.read(root: root, rel: "bin")
        XCTAssertTrue(b.binary); XCTAssertFalse(b.ok); XCTAssertEqual(b.content, "")
        let big = Data(repeating: 97, count: Int(FileService.maxFileBytes) + 1)
        big.write(toFile: "\(root)/big", atomically: true)
        let r = await FileService.read(root: root, rel: "big")
        XCTAssertTrue(r.tooLarge); XCTAssertFalse(r.ok); XCTAssertEqual(r.content, "")
    }

    func testCreateRenameDeleteAndEscapeBlocked() async throws {
        let root = try tmpRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        XCTAssertTrue(await FileService.create(root: root, rel: "newdir", kind: "dir").ok)
        XCTAssertTrue(await FileService.create(root: root, rel: "newdir/f.txt", kind: "file").ok)
        XCTAssertTrue(await FileService.rename(root: root, from: "newdir/f.txt", to: "newdir/g.txt").ok)
        XCTAssertTrue(await FileService.read(root: root, rel: "newdir/g.txt").ok)
        XCTAssertTrue(await FileService.delete(root: root, rel: "newdir/g.txt").ok)
        XCTAssertFalse(await FileService.read(root: root, rel: "newdir/g.txt").ok)
        XCTAssertFalse(await FileService.read(root: root, rel: "../escape").ok)
        XCTAssertFalse(await FileService.write(root: root, rel: "../escape", content: "x").ok)
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd ~/Workspace/personal/Helm && swift test --filter FileServiceTests`
Expected: FAIL — `FileService` not defined.

- [ ] **Step 3: Implement FileService**

`Sources/HelmCore/Services/FileService.swift`:

```swift
import Foundation

public enum FileService {
    public static let maxFileBytes: Int = 2 * 1024 * 1024

    /// Lexical join + containment (reject absolute, drive letter, `..`). Mirrors the Rust `resolve_in_root`.
    public static func resolveInRoot(root: String, rel: String) -> String? {
        if rel.contains(":") { return nil }
        if rel.hasPrefix("/") || rel.hasPrefix("\\") { return nil } // absolute — API is project-relative only
        let base = String(root.reversed().drop(while: { $0 == "/" }).reversed())
        var parts: [String] = []
        for seg in rel.split(whereSeparator: { $0 == "/" || $0 == "\\" }) {
            switch seg {
            case "", ".": continue
            case "..": return nil
            default: parts.append(String(seg))
            }
        }
        if parts.isEmpty { return base }
        return base + "/" + parts.joined(separator: "/")
    }

    /// Symlink-escape guard: the deepest existing ancestor of `joined`, with symlinks resolved,
    /// must remain inside the symlink-resolved `root`.
    private static func canonicalContained(root: String, joined: String) -> Bool {
        let fm = FileManager.default
        let rootResolved = URL(fileURLWithPath: root).resolvingSymlinksInPath().path
        var p = URL(fileURLWithPath: joined)
        while !fm.fileExists(atPath: p.path) {
            let parent = p.deletingLastPathComponent()
            if parent.path == p.path { return false }
            p = parent
        }
        let resolved = p.resolvingSymlinksInPath().path
        return resolved == rootResolved || resolved.hasPrefix(rootResolved + "/")
    }

    private static func opErr(_ m: String) -> FileOpResult { FileOpResult(ok: false, stderr: m) }
    private static func readErr(_ m: String) -> FileReadResult { FileReadResult(ok: false, stderr: m) }

    private static func mtime(_ path: String) -> Int {
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let date = (attrs?[.modificationDate] as? Date) ?? Date(timeIntervalSince1970: 0)
        return Int(date.timeIntervalSince1970)
    }

    private static func sync<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async { cont.resume(returning: work()) }
        }
    }

    public static func listDir(root: String, rel: String) async -> [FileEntry] {
        await sync {
            guard let joined = resolveInRoot(root: root, rel: rel), canonicalContained(root: root, joined: joined) else { return [] }
            let relPrefix = rel.trimmingCharacters(in: CharacterSet(charactersIn: "/\\"))
            let fm = FileManager.default
            guard let names = try? fm.contentsOfDirectory(atPath: joined) else { return [] }
            var out: [FileEntry] = []
            for name in names {
                var isDir: ObjCBool = false
                _ = fm.fileExists(atPath: "\(joined)/\(name)", isDirectory: &isDir)
                let path = relPrefix.isEmpty ? name : "\(relPrefix)/\(name)"
                out.append(FileEntry(name: name, path: path, isDir: isDir.boolValue))
            }
            out.sort { a, b in a.isDir == b.isDir ? a.name.lowercased() < b.name.lowercased() : a.isDir && !b.isDir }
            return out
        }
    }

    public static func read(root: String, rel: String) async -> FileReadResult {
        await sync {
            guard let joined = resolveInRoot(root: root, rel: rel), canonicalContained(root: root, joined: joined) else {
                return readErr("path escapes project root")
            }
            let attrs = try? FileManager.default.attributesOfItem(atPath: joined)
            let size = (attrs?[.size] as? Int) ?? 0
            if size > maxFileBytes { return FileReadResult(tooLarge: true) }
            guard let data = FileManager.default.contents(atPath: joined) else { return readErr("cannot read file") }
            if data.contains(0) { return FileReadResult(binary: true) }
            guard let content = String(data: data, encoding: .utf8) else { return FileReadResult(binary: true) }
            return FileReadResult(ok: true, content: content, mtime: mtime(joined))
        }
    }

    public static func write(root: String, rel: String, content: String) async -> FileOpResult {
        await sync {
            guard let joined = resolveInRoot(root: root, rel: rel), canonicalContained(root: root, joined: joined) else {
                return opErr("path escapes project root")
            }
            let parent = URL(fileURLWithPath: joined).deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            do {
                try content.write(toFile: joined, atomically: true, encoding: .utf8)
                return FileOpResult(ok: true, mtime: mtime(joined))
            } catch { return opErr(error.localizedDescription) }
        }
    }

    public static func create(root: String, rel: String, kind: String) async -> FileOpResult {
        await sync {
            guard let joined = resolveInRoot(root: root, rel: rel), canonicalContained(root: root, joined: joined) else {
                return opErr("path escapes project root")
            }
            let fm = FileManager.default
            do {
                if kind == "dir" {
                    try fm.createDirectory(atPath: joined, withIntermediateDirectories: true)
                } else {
                    let parent = URL(fileURLWithPath: joined).deletingLastPathComponent()
                    try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                    if !fm.fileExists(atPath: joined) { fm.createFile(atPath: joined, contents: Data()) }
                }
                return FileOpResult(ok: true)
            } catch { return opErr(error.localizedDescription) }
        }
    }

    public static func rename(root: String, from: String, to: String) async -> FileOpResult {
        await sync {
            guard let f = resolveInRoot(root: root, rel: from), let t = resolveInRoot(root: root, rel: to),
                  canonicalContained(root: root, joined: f), canonicalContained(root: root, joined: t) else {
                return opErr("path escapes project root")
            }
            do { try FileManager.default.moveItem(atPath: f, toPath: t); return FileOpResult(ok: true) }
            catch { return opErr(error.localizedDescription) }
        }
    }

    public static func delete(root: String, rel: String) async -> FileOpResult {
        await sync {
            guard let joined = resolveInRoot(root: root, rel: rel), canonicalContained(root: root, joined: joined) else {
                return opErr("path escapes project root")
            }
            if resolveInRoot(root: root, rel: rel) == resolveInRoot(root: root, rel: "") { return opErr("refusing to delete project root") }
            do { try FileManager.default.removeItem(atPath: joined); return FileOpResult(ok: true) }
            catch { return opErr(error.localizedDescription) }
        }
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `cd ~/Workspace/personal/Helm && swift test --filter FileServiceTests`
Expected: PASS (all `FileServiceTests`).

- [ ] **Step 5: Commit**

```bash
cd ~/Workspace/personal/Helm
git add Sources/HelmCore/Services/FileService.swift Tests/HelmCoreTests/FileServiceTests.swift
git commit -m "feat(editor): add Swift FileService (ops + path sandbox + guards)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Self-Review

**Spec coverage (engine slice):** the file API's six operations — `tree`/`list_dir`, `read`, `write`, `create`, `rename`, `delete` — exist in both Rust (`file_service`) and Swift (`FileService`). Path sandbox (Task 2/5: reject absolute, `..`, drive-letter, symlink escape), binary + size guards (Task 3/5), WSL routing (Task 3, by analogy to `git()`), snake_case wire models (Task 1/4) all present. Servers/routes/UI are explicitly out of scope (Plans 2–5).

**Security:** the sandbox is the first task with code in each language and is directly tested (`..`, absolute, drive-letter rejected; symlink escape blocked on native/macOS). Every op resolves through it and refuses on escape. WSL ops use argv-exec (`wsl -d <distro> -- …`) with `--` terminators — no shell. Over-cap/binary files are refused with no content (cannot corrupt on save).

**Placeholder scan:** none — complete code throughout. The two "add alongside existing `mod`/`pub mod`" steps point at confirmed lines.

**Type consistency:** `FileEntry`/`FileReadResult`/`FileOpResult` field names match across Rust (snake_case structs) and Swift (camelCase + `.convertToSnakeCase`) so both serialize identically (`is_dir`, `too_large`). The Swift `maxFileBytes` and Rust `MAX_FILE_BYTES` are the same 2 MiB. `read` returns no `language` (DRY — the editor derives it in Plan 3). Op signatures used in tests match the implementations.

**Deliberate scope limits:** `language` computed client-side (Plan 3); WSL symlink-escape isn't canonicalize-checked (native/macOS is) — lexical `..`/absolute containment still applies to WSL, noted as a v1 limitation; no trash/recoverable delete (hard delete, contained to root).
