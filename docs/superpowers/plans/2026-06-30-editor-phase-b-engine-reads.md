# Editor Phase B — Plan 1: Engine Read-Side Ops

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add the read-side file-engine ops Phase B needs — `list_all` (for quick-open), `read_bytes` (for image preview), and a `read_only` boundary on `read` (for large-file viewing) — in both the Rust and Swift engines.

**Architecture:** Extend the existing shared file engine (`helm-windows/src-tauri/src/file_service.rs` + `Helm/Sources/HelmCore/Services/FileService.swift`) and its models (`file_models.rs` / `FileModels.swift`), following the established sandbox + runtime-routing patterns. `list_all` uses `git ls-files` when the root is a git repo (`.gitignore`-aware) and a bounded recursive walk otherwise; `read_bytes` returns base64 for binary/image preview; `read` returns content up to a 10 MB view cap, flagging files over the 2 MiB edit cap as read-only.

**Tech Stack:** Rust (`std::fs`, `std::process::Command`, `base64`, serde) + Swift (`FileManager`, `ProcessRunner`, `Codable`); `cargo test` + `swift test` (TDD on the native/built-in paths; `git ls-files` + WSL routing build-verified by analogy).

**Plan scope note:** Phase B **Plan 1 of 6** (spec: `docs/superpowers/specs/2026-06-30-editor-phase-b-navigation-fileops-design.md`). Engine-only — no routes/handlers/protocol/UI (those are later plans). `search`, `format`, `delete`→trash are later engine plans. Caps: list 20 000, view 10 MB.

---

## Shared constants & contract

- `MAX_FILE_BYTES` (edit cap) = 2 MiB (existing). `MAX_VIEW_BYTES` (view cap) = 10 MiB (new).
- `MAX_LIST` = 20 000 paths. Excluded walk dirs: `.git`, `node_modules`, `target`, `build`, `dist`, `.build`.
- New models: `FileListResult { paths: string[], truncated }`, `FileBytesResult { ok, base64, mime, too_large, stderr }`. `FileReadResult` gains `read_only: bool` (default false). All snake_case on the wire.

---

## Task 1: Rust models + `base64` dep

**Files:**
- Modify: `helm-windows/crates/helm-core/src/file_models.rs`
- Modify: `helm-windows/src-tauri/Cargo.toml` (ensure `base64`)

- [ ] **Step 1: Add the new models + `read_only` field**

In `crates/helm-core/src/file_models.rs`, add `read_only` to `FileReadResult` and append the two new structs:

```rust
// in FileReadResult, add this field (keep the others):
//     pub read_only: bool,
```

So `FileReadResult` becomes:

```rust
#[derive(Debug, Clone, PartialEq, Serialize, Default)]
pub struct FileReadResult {
    pub ok: bool,
    pub content: String,
    pub mtime: i64,
    pub binary: bool,
    pub too_large: bool,
    pub read_only: bool,
    pub stderr: String,
}
```

Append:

```rust
#[derive(Debug, Clone, PartialEq, Serialize, Default)]
pub struct FileListResult {
    pub paths: Vec<String>,
    pub truncated: bool,
}

#[derive(Debug, Clone, PartialEq, Serialize, Default)]
pub struct FileBytesResult {
    pub ok: bool,
    pub base64: String,
    pub mime: String,
    pub too_large: bool,
    pub stderr: String,
}
```

- [ ] **Step 2: Ensure the `base64` dependency**

In `src-tauri/Cargo.toml`, confirm `base64` is a dependency; if absent, add under `[dependencies]`:

```toml
base64 = "0.22"
```

- [ ] **Step 3: Build**

Run: `cd ~/Workspace/personal/helm-windows && cargo build -p helm-core && cargo build`
Expected: Build succeeds. (Existing `read_file` still compiles — it builds `FileReadResult` with `..Default::default()`, so the new field defaults to false.)

- [ ] **Step 4: Commit**

```bash
cd ~/Workspace/personal/helm-windows
git add crates/helm-core/src/file_models.rs src-tauri/Cargo.toml Cargo.lock
git commit -m "feat(editor): add FileListResult/FileBytesResult + read_only field

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 2: Rust `read` read-only boundary + `read_bytes` (TDD)

**Files:**
- Modify: `helm-windows/src-tauri/src/file_service.rs`

- [ ] **Step 1: Write the failing tests**

Add to the `mod tests` in `file_service.rs`:

```rust
    #[test]
    fn read_marks_large_files_read_only() {
        let root = tmp_root();
        let rt = ClaudeRuntime::Native;
        // 3 MiB: over the 2 MiB edit cap, under the 10 MiB view cap → read-only, content returned
        fs::write(format!("{}/big.txt", root), vec![b'a'; 3 * 1024 * 1024]).unwrap();
        let r = read_file(&root, "big.txt", &rt);
        assert!(r.ok && r.read_only && !r.too_large);
        assert_eq!(r.content.len(), 3 * 1024 * 1024);
        // over the view cap → too_large, no content
        fs::write(format!("{}/huge.txt", root), vec![b'a'; (MAX_VIEW_BYTES + 1) as usize]).unwrap();
        let h = read_file(&root, "huge.txt", &rt);
        assert!(h.too_large && !h.ok && h.content.is_empty());
        fs::remove_dir_all(&root).ok();
    }

    #[test]
    fn read_bytes_returns_base64_and_caps() {
        let root = tmp_root();
        let rt = ClaudeRuntime::Native;
        fs::write(format!("{}/p.png", root), [0u8, 1, 2, 3]).unwrap();
        let r = read_bytes(&root, "p.png", &rt);
        assert!(r.ok && !r.too_large);
        assert_eq!(r.mime, "image/png");
        use base64::Engine;
        assert_eq!(base64::engine::general_purpose::STANDARD.decode(&r.base64).unwrap(), vec![0u8, 1, 2, 3]);
        // escape blocked
        assert!(!read_bytes(&root, "../escape", &rt).ok);
        fs::remove_dir_all(&root).ok();
    }
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd ~/Workspace/personal/helm-windows && cargo test -p helm read_marks_large_files_read_only read_bytes_returns_base64_and_caps`
Expected: FAIL (`MAX_VIEW_BYTES`/`read_bytes` not defined; `read_only` not set).

- [ ] **Step 3: Add the cap constant + `mime_for` + `read_bytes`, and update `read_file`**

Add near `MAX_FILE_BYTES` at the top of `file_service.rs`:

```rust
pub const MAX_VIEW_BYTES: u64 = 10 * 1024 * 1024;
```

Add the helpers + new op (e.g. after `read_file`):

```rust
fn mime_for(path: &str) -> String {
    let ext = path.rsplit('.').next().unwrap_or("").to_lowercase();
    match ext.as_str() {
        "png" => "image/png",
        "jpg" | "jpeg" => "image/jpeg",
        "gif" => "image/gif",
        "webp" => "image/webp",
        "svg" => "image/svg+xml",
        "bmp" => "image/bmp",
        "ico" => "image/x-icon",
        _ => "application/octet-stream",
    }
    .to_string()
}

pub fn read_bytes(root: &str, rel: &str, rt: &ClaudeRuntime) -> FileBytesResult {
    let err = |m: &str| FileBytesResult { stderr: m.to_string(), ..Default::default() };
    let Some(joined) = resolve_in_root(root, rel) else { return err("path escapes project root"); };
    let bytes: Vec<u8> = if let Some(distro) = wsl_distro(&joined, rt) {
        if !wsl_contained(distro, root, &joined) { return err("path escapes project root"); }
        let size = wsl_run(distro, &["stat", "-c", "%s", "--", &joined], None)
            .map(|o| String::from_utf8_lossy(&o.stdout).trim().parse::<u64>().unwrap_or(0)).unwrap_or(0);
        if size > MAX_VIEW_BYTES { return FileBytesResult { too_large: true, ..Default::default() }; }
        let Some(o) = wsl_run(distro, &["cat", "--", &joined], None) else { return err("cannot read file"); };
        if !o.status.success() { return err(&String::from_utf8_lossy(&o.stderr)); }
        o.stdout
    } else {
        if !native_contained(root, &joined) { return err("path escapes project root"); }
        let Ok(meta) = std::fs::metadata(&joined) else { return err("cannot stat file"); };
        if meta.len() > MAX_VIEW_BYTES { return FileBytesResult { too_large: true, ..Default::default() }; }
        let Ok(b) = std::fs::read(&joined) else { return err("cannot read file"); };
        b
    };
    use base64::Engine;
    FileBytesResult {
        ok: true,
        base64: base64::engine::general_purpose::STANDARD.encode(&bytes),
        mime: mime_for(rel),
        too_large: false,
        stderr: String::new(),
    }
}
```

Now update `read_file` so the cap is the **view** cap and files over the edit cap are flagged read-only. Replace its two size checks and the success result. In the WSL branch, replace:

```rust
        if size > MAX_FILE_BYTES {
            return FileReadResult { too_large: true, ..Default::default() };
        }
```
with:
```rust
        if size > MAX_VIEW_BYTES {
            return FileReadResult { too_large: true, ..Default::default() };
        }
        let read_only = size > MAX_FILE_BYTES;
```

In the native branch, replace:

```rust
        if meta.len() > MAX_FILE_BYTES {
            return FileReadResult { too_large: true, ..Default::default() };
        }
        let Ok(b) = std::fs::read(&joined) else { return read_err("cannot read file"); };
        (b, native_mtime(&joined))
```
with:
```rust
        if meta.len() > MAX_VIEW_BYTES {
            return FileReadResult { too_large: true, ..Default::default() };
        }
        let read_only = meta.len() > MAX_FILE_BYTES;
        let Ok(b) = std::fs::read(&joined) else { return read_err("cannot read file"); };
        (b, native_mtime(&joined), read_only)
```

Change the `let (bytes, mtime) = if … { … (o.stdout, mt) } else { … (b, native_mtime, read_only) };` binding to also carry `read_only`. The WSL branch's tuple becomes `(o.stdout, mt, read_only)`; the binding becomes `let (bytes, mtime, read_only) = …`. Then the final success result:

```rust
    match String::from_utf8(bytes) {
        Ok(content) => FileReadResult { ok: true, content, mtime, read_only, ..Default::default() },
        Err(_) => FileReadResult { binary: true, ..Default::default() },
    }
```

> Net effect of the `read_file` edit: both branches compute `read_only = size > MAX_FILE_BYTES`, refuse only over `MAX_VIEW_BYTES`, and the success `FileReadResult` carries `read_only`. The binary/NUL checks are unchanged.

- [ ] **Step 4: Run tests to verify they pass**

Run: `cd ~/Workspace/personal/helm-windows && cargo test -p helm file_service`
Expected: PASS (all `file_service::tests::*`, incl. the existing ones and the two new ones).

- [ ] **Step 5: Commit**

```bash
cd ~/Workspace/personal/helm-windows
git add src-tauri/src/file_service.rs
git commit -m "feat(editor): read-only large-file boundary + read_bytes (base64 preview)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 3: Rust `list_all` (TDD)

**Files:**
- Modify: `helm-windows/src-tauri/src/file_service.rs`

- [ ] **Step 1: Write the failing test**

Add to `mod tests`:

```rust
    #[test]
    fn list_all_walks_and_excludes() {
        let root = tmp_root();
        let rt = ClaudeRuntime::Native;
        fs::create_dir_all(format!("{}/src", root)).unwrap();
        fs::create_dir_all(format!("{}/node_modules/pkg", root)).unwrap();
        fs::write(format!("{}/src/main.rs", root), "x").unwrap();
        fs::write(format!("{}/README.md", root), "x").unwrap();
        fs::write(format!("{}/node_modules/pkg/index.js", root), "x").unwrap();
        // (tmp_root is not a git repo, so this exercises the built-in walk fallback)
        let r = list_all(&root, &rt);
        assert!(r.paths.contains(&"src/main.rs".to_string()));
        assert!(r.paths.contains(&"README.md".to_string()));
        assert!(!r.paths.iter().any(|p| p.contains("node_modules")));
        assert!(!r.truncated);
        fs::remove_dir_all(&root).ok();
    }
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd ~/Workspace/personal/helm-windows && cargo test -p helm list_all_walks_and_excludes`
Expected: FAIL — `list_all` not defined.

- [ ] **Step 3: Implement `list_all` + helpers**

Add the constants near the others at the top:

```rust
pub const MAX_LIST: usize = 20_000;
const EXCLUDE_DIRS: &[&str] = &[".git", "node_modules", "target", "build", "dist", ".build"];
```

Add the op + helpers:

```rust
fn cap_list(mut paths: Vec<String>) -> FileListResult {
    let truncated = paths.len() > MAX_LIST;
    paths.truncate(MAX_LIST);
    FileListResult { paths, truncated }
}

/// `git ls-files` (cached + untracked, honoring .gitignore) for a native root, or None if not a git repo.
fn git_ls_files_native(root: &str) -> Option<Vec<String>> {
    let o = Command::new("git")
        .args(["-C", root, "ls-files", "--cached", "--others", "--exclude-standard"])
        .output().ok()?;
    if o.status.success() {
        Some(String::from_utf8_lossy(&o.stdout).lines().map(String::from).collect())
    } else {
        None // not a git repo / git unavailable → caller falls back to the walk
    }
}

/// Bounded recursive walk of a native root, excluding heavy dirs; relative paths.
fn walk_native(root: &str, max: usize) -> (Vec<String>, bool) {
    let mut out: Vec<String> = Vec::new();
    let mut truncated = false;
    let mut stack: Vec<(std::path::PathBuf, String)> = vec![(std::path::PathBuf::from(root), String::new())];
    while let Some((dir, rel)) = stack.pop() {
        if out.len() >= max { truncated = true; break; }
        let Ok(rd) = std::fs::read_dir(&dir) else { continue; };
        for e in rd.flatten() {
            let name = e.file_name().to_string_lossy().to_string();
            let child_rel = if rel.is_empty() { name.clone() } else { format!("{}/{}", rel, name) };
            let is_dir = e.file_type().map(|t| t.is_dir()).unwrap_or(false);
            if is_dir {
                if !EXCLUDE_DIRS.contains(&name.as_str()) { stack.push((e.path(), child_rel)); }
            } else if out.len() < max {
                out.push(child_rel);
            } else {
                truncated = true;
            }
        }
    }
    (out, truncated)
}

pub fn list_all(root: &str, rt: &ClaudeRuntime) -> FileListResult {
    if let Some(distro) = wsl_distro(root, rt) {
        // git ls-files inside the distro (honors .gitignore)
        if let Some(o) = wsl_run(distro, &["git", "-C", root, "ls-files", "--cached", "--others", "--exclude-standard"], None) {
            if o.status.success() && !o.stdout.is_empty() {
                return cap_list(String::from_utf8_lossy(&o.stdout).lines().map(String::from).collect());
            }
        }
        // fallback: `find` for files, strip the root prefix, drop excluded dirs
        let Some(o) = wsl_run(distro, &["find", root, "-type", "f"], None) else { return FileListResult::default(); };
        let prefix = format!("{}/", root.trim_end_matches('/'));
        let paths: Vec<String> = String::from_utf8_lossy(&o.stdout).lines()
            .filter_map(|p| p.strip_prefix(&prefix).map(String::from))
            .filter(|rel| !rel.split('/').any(|seg| EXCLUDE_DIRS.contains(&seg)))
            .collect();
        cap_list(paths)
    } else {
        if let Some(paths) = git_ls_files_native(root) {
            if !paths.is_empty() { return cap_list(paths); }
        }
        let (paths, truncated) = walk_native(root, MAX_LIST);
        FileListResult { paths, truncated }
    }
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `cd ~/Workspace/personal/helm-windows && cargo test -p helm file_service && cargo build`
Expected: PASS (incl. `list_all_walks_and_excludes`); build clean.

- [ ] **Step 5: Commit**

```bash
cd ~/Workspace/personal/helm-windows
git add src-tauri/src/file_service.rs
git commit -m "feat(editor): list_all (git ls-files / bounded walk) for quick-open

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 4: Swift models + read-only boundary + `read_bytes` + `listAll` (TDD)

**Files:**
- Modify: `Helm/Sources/HelmCore/Models/FileModels.swift`
- Modify: `Helm/Sources/HelmCore/Services/FileService.swift`
- Modify: `Helm/Tests/HelmCoreTests/FileServiceTests.swift`

- [ ] **Step 1: Add the Swift models + `readOnly` field**

In `FileModels.swift`, add `readOnly` to `FileReadResult` and append the two structs. `FileReadResult` becomes:

```swift
public struct FileReadResult: Sendable, Equatable, Codable {
    public var ok: Bool
    public var content: String
    public var mtime: Int
    public var binary: Bool
    public var tooLarge: Bool
    public var readOnly: Bool
    public var stderr: String
    public init(ok: Bool = false, content: String = "", mtime: Int = 0,
                binary: Bool = false, tooLarge: Bool = false, readOnly: Bool = false, stderr: String = "") {
        self.ok = ok; self.content = content; self.mtime = mtime
        self.binary = binary; self.tooLarge = tooLarge; self.readOnly = readOnly; self.stderr = stderr
    }
}

public struct FileListResult: Sendable, Equatable, Codable {
    public var paths: [String]
    public var truncated: Bool
    public init(paths: [String] = [], truncated: Bool = false) { self.paths = paths; self.truncated = truncated }
}

public struct FileBytesResult: Sendable, Equatable, Codable {
    public var ok: Bool
    public var base64: String
    public var mime: String
    public var tooLarge: Bool
    public var stderr: String
    public init(ok: Bool = false, base64: String = "", mime: String = "", tooLarge: Bool = false, stderr: String = "") {
        self.ok = ok; self.base64 = base64; self.mime = mime; self.tooLarge = tooLarge; self.stderr = stderr
    }
}
```

(`FileJSON.encode`'s `.convertToSnakeCase` makes `readOnly`→`read_only`, `tooLarge`→`too_large` on the wire.)

- [ ] **Step 2: Write the failing tests**

Add to `FileServiceTests.swift`:

```swift
    func testReadMarksLargeFilesReadOnly() async throws {
        let root = try tmpRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        Data(repeating: 97, count: 3 * 1024 * 1024).write(toFile: "\(root)/big.txt", atomically: true)
        let r = await FileService.read(root: root, rel: "big.txt")
        XCTAssertTrue(r.ok); XCTAssertTrue(r.readOnly); XCTAssertFalse(r.tooLarge)
        XCTAssertEqual(r.content.count, 3 * 1024 * 1024)
        Data(repeating: 97, count: FileService.maxViewBytes + 1).write(toFile: "\(root)/huge.txt", atomically: true)
        let h = await FileService.read(root: root, rel: "huge.txt")
        XCTAssertTrue(h.tooLarge); XCTAssertFalse(h.ok); XCTAssertEqual(h.content, "")
    }

    func testReadBytesBase64AndEscape() async throws {
        let root = try tmpRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        Data([0, 1, 2, 3]).write(toFile: "\(root)/p.png", atomically: true)
        let r = await FileService.readBytes(root: root, rel: "p.png")
        XCTAssertTrue(r.ok); XCTAssertEqual(r.mime, "image/png")
        XCTAssertEqual(Data(base64Encoded: r.base64), Data([0, 1, 2, 3]))
        let bad = await FileService.readBytes(root: root, rel: "../escape")
        XCTAssertFalse(bad.ok)
    }

    func testListAllWalksAndExcludes() async throws {
        let root = try tmpRoot()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let fm = FileManager.default
        try fm.createDirectory(atPath: "\(root)/src", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: "\(root)/node_modules/pkg", withIntermediateDirectories: true)
        try "x".write(toFile: "\(root)/src/main.swift", atomically: true, encoding: .utf8)
        try "x".write(toFile: "\(root)/README.md", atomically: true, encoding: .utf8)
        try "x".write(toFile: "\(root)/node_modules/pkg/index.js", atomically: true, encoding: .utf8)
        let r = await FileService.listAll(root: root)
        XCTAssertTrue(r.paths.contains("src/main.swift"))
        XCTAssertTrue(r.paths.contains("README.md"))
        XCTAssertFalse(r.paths.contains { $0.contains("node_modules") })
    }
```

- [ ] **Step 3: Run tests to verify they fail**

Run: `cd ~/Workspace/personal/Helm && swift test --filter FileServiceTests`
Expected: FAIL (`maxViewBytes`/`readBytes`/`listAll`/`readOnly` not defined).

- [ ] **Step 4: Implement the Swift ops**

In `FileService.swift`, add the view cap + constants below `maxFileBytes`:

```swift
    public static let maxViewBytes: Int = 10 * 1024 * 1024
    public static let maxList: Int = 20_000
    private static let excludeDirs: Set<String> = [".git", "node_modules", "target", "build", "dist", ".build"]
```

Update `read` to use the view cap + flag read-only (replace the size check + success return):

```swift
    public static func read(root: String, rel: String) async -> FileReadResult {
        await sync {
            guard let joined = resolveInRoot(root: root, rel: rel), canonicalContained(root: root, joined: joined) else {
                return readErr("path escapes project root")
            }
            let attrs = try? FileManager.default.attributesOfItem(atPath: joined)
            let size = (attrs?[.size] as? Int) ?? 0
            if size > maxViewBytes { return FileReadResult(tooLarge: true) }
            let readOnly = size > maxFileBytes
            guard let data = FileManager.default.contents(atPath: joined) else { return readErr("cannot read file") }
            if data.contains(0) { return FileReadResult(binary: true) }
            guard let content = String(data: data, encoding: .utf8) else { return FileReadResult(binary: true) }
            return FileReadResult(ok: true, content: content, mtime: mtime(joined), readOnly: readOnly)
        }
    }
```

Add `mimeFor`, `readBytes`, and `listAll`:

```swift
    private static func mimeFor(_ path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "svg": return "image/svg+xml"
        case "bmp": return "image/bmp"
        case "ico": return "image/x-icon"
        default: return "application/octet-stream"
        }
    }

    public static func readBytes(root: String, rel: String) async -> FileBytesResult {
        await sync {
            guard let joined = resolveInRoot(root: root, rel: rel), canonicalContained(root: root, joined: joined) else {
                return FileBytesResult(stderr: "path escapes project root")
            }
            let attrs = try? FileManager.default.attributesOfItem(atPath: joined)
            let size = (attrs?[.size] as? Int) ?? 0
            if size > maxViewBytes { return FileBytesResult(tooLarge: true) }
            guard let data = FileManager.default.contents(atPath: joined) else { return FileBytesResult(stderr: "cannot read file") }
            return FileBytesResult(ok: true, base64: data.base64EncodedString(), mime: mimeFor(rel))
        }
    }

    public static func listAll(root: String) async -> FileListResult {
        await sync {
            // git ls-files (honors .gitignore) when it's a git repo
            let git = ProcessRunner.run(executable: gitExecutable(),
                                        arguments: ["-C", root, "ls-files", "--cached", "--others", "--exclude-standard"],
                                        currentDirectory: root)
            if git.exitCode == 0 {
                let paths = git.stdout.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
                if !paths.isEmpty { return capList(paths) }
            }
            // fallback: bounded recursive walk excluding heavy dirs
            var out: [String] = []
            var truncated = false
            let fm = FileManager.default
            var stack: [(String, String)] = [(root, "")]
            while let (dir, rel) = stack.popLast() {
                if out.count >= maxList { truncated = true; break }
                guard let names = try? fm.contentsOfDirectory(atPath: dir) else { continue }
                for name in names {
                    let childAbs = "\(dir)/\(name)"
                    let childRel = rel.isEmpty ? name : "\(rel)/\(name)"
                    var isDir: ObjCBool = false
                    _ = fm.fileExists(atPath: childAbs, isDirectory: &isDir)
                    if isDir.boolValue {
                        if !excludeDirs.contains(name) { stack.append((childAbs, childRel)) }
                    } else if out.count < maxList {
                        out.append(childRel)
                    } else {
                        truncated = true
                    }
                }
            }
            return FileListResult(paths: out, truncated: truncated)
        }
    }

    private static func gitExecutable() -> String {
        ["/usr/bin/git", "/opt/homebrew/bin/git", "/usr/local/bin/git"]
            .first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/git"
    }

    private static func capList(_ paths: [String]) -> FileListResult {
        var p = paths
        let truncated = p.count > maxList
        if truncated { p = Array(p.prefix(maxList)) }
        return FileListResult(paths: p, truncated: truncated)
    }
```

> `ProcessRunner` is in the same `HelmCore` module (`Services/ProcessRunner.swift`); `ProcessResult` exposes `exitCode`/`stdout`. `gitExecutable()` mirrors `GitService.gitExecutable()`.

- [ ] **Step 5: Run tests to verify they pass**

Run: `cd ~/Workspace/personal/Helm && swift test --filter FileServiceTests`
Expected: PASS (all `FileServiceTests`, incl. the three new ones).

- [ ] **Step 6: Commit**

```bash
cd ~/Workspace/personal/Helm
git add Sources/HelmCore/Models/FileModels.swift Sources/HelmCore/Services/FileService.swift Tests/HelmCoreTests/FileServiceTests.swift
git commit -m "feat(editor): Swift read-only boundary + readBytes + listAll

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Self-Review

**Spec coverage (read-side engine slice):** `list_all` (git ls-files / bounded walk + excludes + 20k cap), `read_bytes` (base64 + MIME + 10 MB cap), and `read`'s read-only boundary (2 MiB→10 MB → `read_only`, over 10 MB → `too_large`) — all in Rust + Swift, with the new `FileListResult`/`FileBytesResult` models and the `read_only`/`readOnly` field. WSL paths handled by analogy (`git ls-files`/`find`/`cat`/`stat` via `wsl_run`); native paths TDD-tested. `search`, `format`, `delete`→trash are later plans.

**Placeholder scan:** none — complete code. The `read_file` edit is described as exact before/after replacements of its size checks + success result.

**Type consistency:** Rust `FileListResult`/`FileBytesResult`/`read_only` ↔ Swift `FileListResult`/`FileBytesResult`/`readOnly` serialize identically (snake_case) — `paths`, `truncated`, `base64`, `mime`, `too_large`, `read_only`. `MAX_VIEW_BYTES`/`maxViewBytes` = 10 MiB; `MAX_LIST`/`maxList` = 20 000; `EXCLUDE_DIRS`/`excludeDirs` identical. `mime_for`/`mimeFor` return the same MIME strings. The op signatures used in tests match the implementations.

**Deliberate limits:** engine-only (routes/handlers/protocol/UI later); search/format/trash later engine plans; WSL `git ls-files`/`find` build-verified not unit-tested (no WSL on the host, consistent with existing WSL routing); the walk fallback isn't `.gitignore`-aware (the git path is) — an accepted v1 trade-off.
