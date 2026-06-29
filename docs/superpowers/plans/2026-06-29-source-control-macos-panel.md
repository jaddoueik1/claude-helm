# macOS Source Control Panel Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build the native macOS Source Control panel on top of the Plan 1 git engine — a SwiftUI panel (replacing the `.diffs` tab) with a branch bar, staged/unstaged changes with per-file diff/stage/discard, a commit box, and history/stash sections, including destructive-action confirmations and a live-session warning.

**Architecture:** A thin `AppState` git-mutation layer (run op → refresh status → return result for error surfacing) drives focused SwiftUI views. Reads (branches/log/stashes/diffs) load on demand inside the views — mirroring how the existing `DiffView` calls `GitService.diff` directly. The diff renderer is extracted from `DiffView` into a reusable `GitDiffPane` that shows either a file diff or a commit diff; `DiffView` is then retired.

**Tech Stack:** Swift, SwiftUI, `@Observable` `AppState`, XCTest (for the HelmCore-layer additions only — SwiftUI views are verified by `swift build` + a manual smoke checklist, as the app target has no UI test harness).

**Plan scope note:** This is **Plan 2 of 6** for the Full Source Control spec (`docs/superpowers/specs/2026-06-29-full-source-control-design.md`). It consumes the engine from Plan 1 (`docs/superpowers/plans/2026-06-29-source-control-engine.md`). The **AI-draft commit button is NOT in this plan** — it is Plan 6. The macOS PWA is Plan 3; Windows is Plans 4–5.

**Engine addition (Swift-only here):** Plan 2 adds `GitService.commitDiff(at:sha:)` to HelmCore for "tap a commit → its diff." The Rust mirror is deferred to **Plan 4** (Windows). Recorded so the engines stay tracked.

---

## File Structure

- **Modify** `Sources/HelmCore/Models/GitModels.swift` — add `GitStatus.stagedChanges` / `unstagedChanges` / `hasStagedChanges`.
- **Modify** `Sources/HelmCore/Services/GitService.swift` — add `commitDiff(at:sha:)`.
- **Modify** `Tests/HelmCoreTests/GitServiceTests.swift` — tests for the two HelmCore additions.
- **Create** `Sources/Helm/AppState+Git.swift` — `refreshGitStatus`, `gitMutate`, `hasRunningSession`.
- **Create** `Sources/Helm/Views/GitDiffPane.swift` — reusable diff renderer (file or commit), extracted from `DiffView`.
- **Create** `Sources/Helm/Views/SourceControlView.swift` — the panel (branch bar + changes + commit box).
- **Create** `Sources/Helm/Views/GitHistoryView.swift` — recent-commits + stashes sections used by the panel.
- **Modify** `Sources/Helm/AppState.swift` — rename the `.diffs` `DetailTab` label/symbol to "Source Control".
- **Modify** `Sources/Helm/Views/ProjectDetailView.swift` — render `SourceControlView` for the `.diffs` tab.
- **Delete** `Sources/Helm/Views/DiffView.swift` — superseded by `GitDiffPane` + `SourceControlView`.

---

## Task 1: GitStatus staged/unstaged split (HelmCore, TDD)

**Files:**
- Modify: `Sources/HelmCore/Models/GitModels.swift`
- Test: `Tests/HelmCoreTests/GitServiceTests.swift`

- [ ] **Step 1: Write the failing test**

Add to `GitServiceTests.swift`:

```swift
func testStatusSplitsStagedAndUnstaged() {
    let output = """
    ## main
    M  staged.txt
     M unstaged.txt
    ?? untracked.txt
    """
    let status = GitService.parseStatus(output)
    XCTAssertEqual(status.stagedChanges.map(\.path), ["staged.txt"])
    XCTAssertEqual(Set(status.unstagedChanges.map(\.path)), ["unstaged.txt", "untracked.txt"])
    XCTAssertTrue(status.hasStagedChanges)

    let cleanStaged = GitService.parseStatus("## main\n M only.txt\n")
    XCTAssertFalse(cleanStaged.hasStagedChanges)
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd ~/Workspace/personal/Helm && swift test --filter GitServiceTests/testStatusSplitsStagedAndUnstaged`
Expected: FAIL — `stagedChanges` not a member of `GitStatus`.

- [ ] **Step 3: Write minimal implementation**

Add to the `GitStatus` struct in `GitModels.swift` (after `changeCount`):

```swift
    /// Changes that are staged (in the index).
    public var stagedChanges: [GitFileChange] { changes.filter(\.staged) }
    /// Changes that are not staged (working-tree modifications + untracked).
    public var unstagedChanges: [GitFileChange] { changes.filter { !$0.staged } }
    /// Whether anything is staged — gates whether a commit is possible.
    public var hasStagedChanges: Bool { changes.contains(where: \.staged) }
```

- [ ] **Step 4: Run test to verify it passes**

Run: `cd ~/Workspace/personal/Helm && swift test --filter GitServiceTests/testStatusSplitsStagedAndUnstaged`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
cd ~/Workspace/personal/Helm
git add Sources/HelmCore/Models/GitModels.swift Tests/HelmCoreTests/GitServiceTests.swift
git commit -m "feat(git): add staged/unstaged split helpers to GitStatus

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 2: GitService.commitDiff (HelmCore, TDD)

**Files:**
- Modify: `Sources/HelmCore/Services/GitService.swift`
- Test: `Tests/HelmCoreTests/GitServiceTests.swift`

- [ ] **Step 1: Write the failing test**

Add to `GitServiceTests.swift` (uses the existing `seededRepo()` helper from the Plan 1 tests):

```swift
func testCommitDiffShowsCommitContents() async throws {
    let tmp = try Self.seededRepo()
    defer { try? FileManager.default.removeItem(at: URL(fileURLWithPath: tmp)) }
    let head = await GitService.log(at: tmp, limit: 1)
    let sha = try XCTUnwrap(head.first?.sha)
    let diff = await GitService.commitDiff(at: tmp, sha: sha)
    XCTAssertTrue(diff.contains("a.txt"))
    XCTAssertTrue(diff.contains("seed"))
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd ~/Workspace/personal/Helm && swift test --filter GitServiceTests/testCommitDiffShowsCommitContents`
Expected: FAIL — `commitDiff` not defined.

- [ ] **Step 3: Write minimal implementation**

Add to `GitService.swift`:

```swift
/// Unified diff (with the commit header) for a single commit. Used by the
/// history view's "tap a commit → its diff". `git show` handles the root commit.
public static func commitDiff(at path: String, sha: String) async -> String {
    await run(["show", "--no-color", sha], at: path).stdout
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `cd ~/Workspace/personal/Helm && swift test --filter GitServiceTests/testCommitDiffShowsCommitContents`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
cd ~/Workspace/personal/Helm
git add Sources/HelmCore/Services/GitService.swift Tests/HelmCoreTests/GitServiceTests.swift
git commit -m "feat(git): add commitDiff(at:sha:) for per-commit diffs

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 3: AppState git-mutation layer + DetailTab rename

**Files:**
- Create: `Sources/Helm/AppState+Git.swift`
- Modify: `Sources/Helm/AppState.swift` (the `DetailTab` enum only)

- [ ] **Step 1: Create the mutation layer**

Create `Sources/Helm/AppState+Git.swift`:

```swift
import Foundation
import HelmCore

extension AppState {
    /// Awaitable refresh of cached git status for a project (the awaitable form
    /// of the existing fire-and-forget `refreshGit`).
    func refreshGitStatus(project: Project) async {
        let status = await GitService.status(at: project.path)
        gitStatuses[project.id] = status
    }

    /// Run a git mutation, refresh status afterward, and return the result so the
    /// caller can surface `stderr` on failure.
    @discardableResult
    func gitMutate(project: Project, _ op: @Sendable (String) async -> GitOpResult) async -> GitOpResult {
        let result = await op(project.path)
        await refreshGitStatus(project: project)
        return result
    }

    /// True if a Claude session is currently running in this project — used to
    /// warn before commits/discards that could capture or clobber in-progress edits.
    func hasRunningSession(project: Project) -> Bool {
        sessions.runningSessions(forProject: project.id).contains { $0.state == .running }
    }
}
```

- [ ] **Step 2: Rename the DetailTab label + symbol**

In `Sources/Helm/AppState.swift`, change the `.diffs` case rawValue and symbol (keep the case name `diffs` to minimize churn):

Change:
```swift
        case diffs = "Diffs"
```
to:
```swift
        case diffs = "Source Control"
```

And in the `symbol` switch, change:
```swift
            case .diffs: return "plusminus"
```
to:
```swift
            case .diffs: return "arrow.triangle.branch"
```

- [ ] **Step 3: Build to verify it compiles**

Run: `cd ~/Workspace/personal/Helm && swift build`
Expected: Build succeeds.

- [ ] **Step 4: Commit**

```bash
cd ~/Workspace/personal/Helm
git add Sources/Helm/AppState+Git.swift Sources/Helm/AppState.swift
git commit -m "feat(git): add AppState git-mutation layer; rename Diffs tab to Source Control

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 4: GitDiffPane (extract diff renderer from DiffView)

**Files:**
- Create: `Sources/Helm/Views/GitDiffPane.swift`

- [ ] **Step 1: Create the reusable diff pane**

Create `Sources/Helm/Views/GitDiffPane.swift`. It shows either a working-tree file diff or a single commit's diff, selected by `DiffTarget`. The line-coloring logic is lifted verbatim from the existing `DiffView`.

```swift
import SwiftUI
import HelmCore

/// What the diff pane is currently showing.
enum DiffTarget: Equatable {
    case file(path: String, staged: Bool)
    case commit(sha: String)
}

/// Renders a unified diff (working-tree file or a single commit) with +/- coloring.
struct GitDiffPane: View {
    let project: Project
    let target: DiffTarget?

    @State private var diffText: String = ""
    @State private var loading = false

    var body: some View {
        Group {
            if loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if target == nil {
                ContentUnavailableView("Select a file or commit", systemImage: "doc.text.magnifyingglass")
            } else if diffText.isEmpty {
                ContentUnavailableView("No changes to show", systemImage: "checkmark.seal")
            } else {
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(diffLines.enumerated()), id: \.offset) { _, line in
                            Text(line.isEmpty ? " " : line)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(lineColor(line))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 4)
                                .background(lineBackground(line))
                        }
                    }
                    .padding(8)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: target) { await load() }
    }

    private var diffLines: [String] { diffText.components(separatedBy: "\n") }

    private func load() async {
        guard let target else { diffText = ""; return }
        loading = true
        switch target {
        case .file(let path, let staged):
            diffText = await GitService.diff(at: project.path, file: path, staged: staged)
        case .commit(let sha):
            diffText = await GitService.commitDiff(at: project.path, sha: sha)
        }
        loading = false
    }

    private func lineColor(_ line: String) -> Color {
        if line.hasPrefix("+") && !line.hasPrefix("+++") { return Theme.running }
        if line.hasPrefix("-") && !line.hasPrefix("---") { return Theme.danger }
        if line.hasPrefix("@@") { return Theme.accent }
        if line.hasPrefix("diff ") || line.hasPrefix("index ") || line.hasPrefix("commit ") { return Theme.textTertiary }
        return Theme.textSecondary
    }

    private func lineBackground(_ line: String) -> Color {
        if line.hasPrefix("+") && !line.hasPrefix("+++") { return Theme.running.opacity(0.08) }
        if line.hasPrefix("-") && !line.hasPrefix("---") { return Theme.danger.opacity(0.08) }
        return .clear
    }
}
```

- [ ] **Step 2: Build to verify it compiles** (DiffView still exists at this point; both can coexist)

Run: `cd ~/Workspace/personal/Helm && swift build`
Expected: Build succeeds.

- [ ] **Step 3: Commit**

```bash
cd ~/Workspace/personal/Helm
git add Sources/Helm/Views/GitDiffPane.swift
git commit -m "feat(git): add reusable GitDiffPane (file or commit diff)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 5: GitHistoryView (commits + stashes)

**Files:**
- Create: `Sources/Helm/Views/GitHistoryView.swift`

- [ ] **Step 1: Create the history + stashes component**

Create `Sources/Helm/Views/GitHistoryView.swift`. It is a pair of `DisclosureGroup`s. Selecting a commit calls `onSelectCommit`; stash actions call back to the parent so it can refresh.

```swift
import SwiftUI
import HelmCore

/// Collapsible "Recent commits" and "Stashes" sections for the Source Control panel.
struct GitHistoryView: View {
    let commits: [GitCommit]
    let stashes: [GitStash]
    let onSelectCommit: (GitCommit) -> Void
    let onPopStash: (GitStash) -> Void
    let onDropStash: (GitStash) -> Void

    @State private var showCommits = true
    @State private var showStashes = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            DisclosureGroup(isExpanded: $showCommits) {
                if commits.isEmpty {
                    Text("No commits").font(.caption).foregroundStyle(Theme.textTertiary)
                        .padding(.vertical, 4)
                } else {
                    ForEach(commits) { commit in
                        Button { onSelectCommit(commit) } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(commit.subject).font(.caption).foregroundStyle(Theme.textPrimary)
                                    .lineLimit(1).truncationMode(.tail)
                                Text("\(commit.shortSha) · \(commit.author) · \(commit.date)")
                                    .font(.caption2).foregroundStyle(Theme.textTertiary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .padding(.vertical, 3)
                    }
                }
            } label: {
                Text("Recent commits").font(.caption.weight(.semibold)).foregroundStyle(Theme.textSecondary)
            }

            DisclosureGroup(isExpanded: $showStashes) {
                if stashes.isEmpty {
                    Text("No stashes").font(.caption).foregroundStyle(Theme.textTertiary)
                        .padding(.vertical, 4)
                } else {
                    ForEach(stashes) { stash in
                        HStack(spacing: 6) {
                            Text(stash.message).font(.caption).foregroundStyle(Theme.textPrimary)
                                .lineLimit(1).truncationMode(.tail)
                            Spacer()
                            Button("Pop") { onPopStash(stash) }.buttonStyle(.helmSoft)
                            Button("Drop") { onDropStash(stash) }.buttonStyle(.helmSoft(Theme.danger))
                        }
                        .padding(.vertical, 3)
                    }
                }
            } label: {
                Text("Stashes").font(.caption.weight(.semibold)).foregroundStyle(Theme.textSecondary)
            }
        }
        .tint(Theme.accent)
    }
}
```

- [ ] **Step 2: Build to verify it compiles**

Run: `cd ~/Workspace/personal/Helm && swift build`
Expected: Build succeeds.

- [ ] **Step 3: Commit**

```bash
cd ~/Workspace/personal/Helm
git add Sources/Helm/Views/GitHistoryView.swift
git commit -m "feat(git): add GitHistoryView (commits + stashes sections)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 6: SourceControlView (the panel)

**Files:**
- Create: `Sources/Helm/Views/SourceControlView.swift`

- [ ] **Step 1: Create the panel**

Create `Sources/Helm/Views/SourceControlView.swift`. This is the tab content: a branch bar, a left column (changes + commit box + history/stashes), and the `GitDiffPane` on the right. Destructive actions go through `.confirmationDialog`; a live-session warning shows in the commit box.

```swift
import SwiftUI
import HelmCore

struct SourceControlView: View {
    @Environment(AppState.self) private var app
    let project: Project

    @State private var target: DiffTarget?
    @State private var branches: [GitBranch] = []
    @State private var commits: [GitCommit] = []
    @State private var stashes: [GitStash] = []
    @State private var commitMessage: String = ""
    @State private var newBranchName: String = ""
    @State private var showNewBranch = false
    @State private var errorText: String?
    @State private var busy = false
    @State private var confirm: ConfirmAction?

    private var status: GitStatus? { app.gitStatuses[project.id] }

    enum ConfirmAction: Identifiable {
        case discardFile(GitFileChange)
        case discardAll
        case deleteBranch(String)
        case dropStash(GitStash)
        var id: String {
            switch self {
            case .discardFile(let c): return "discard:\(c.path)"
            case .discardAll: return "discardAll"
            case .deleteBranch(let n): return "deleteBranch:\(n)"
            case .dropStash(let s): return "dropStash:\(s.index)"
            }
        }
    }

    var body: some View {
        Group {
            if let status, !status.isRepository {
                notARepo
            } else {
                VStack(spacing: 0) {
                    branchBar
                    Divider().overlay(Theme.stroke)
                    HStack(spacing: 0) {
                        leftColumn.frame(width: 340)
                        Divider().overlay(Theme.stroke)
                        GitDiffPane(project: project, target: target)
                    }
                }
            }
        }
        .background(Theme.bg)
        .task(id: project.id) { await reload() }
        .alert("Git error", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("OK", role: .cancel) { errorText = nil }
        } message: { Text(errorText ?? "") }
        .confirmationDialog(confirmTitle, isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
                            titleVisibility: .visible) {
            Button(confirmButtonLabel, role: .destructive) { Task { await runConfirmed() } }
            Button("Cancel", role: .cancel) { confirm = nil }
        } message: { Text(confirmMessage) }
        .alert("New branch", isPresented: $showNewBranch) {
            TextField("branch-name", text: $newBranchName)
            Button("Create") { Task { await createBranch() } }
            Button("Cancel", role: .cancel) { newBranchName = "" }
        }
    }

    // MARK: Branch bar

    private var branchBar: some View {
        HStack(spacing: 10) {
            Menu {
                ForEach(branches) { b in
                    Button {
                        Task { await mutate { await GitService.switchBranch(at: $0, name: b.name) } }
                    } label: { Label(b.name, systemImage: b.isCurrent ? "checkmark" : "arrow.triangle.branch") }
                }
                Divider()
                Button("New Branch…") { showNewBranch = true }
                Menu("Delete Branch") {
                    ForEach(branches.filter { !$0.isCurrent }) { b in
                        Button(b.name, role: .destructive) { confirm = .deleteBranch(b.name) }
                    }
                }
                .disabled(branches.filter { !$0.isCurrent }.isEmpty)
            } label: {
                Label(status?.branch ?? "—", systemImage: "arrow.triangle.branch")
                    .font(.callout.weight(.medium))
            }
            .menuStyle(.borderlessButton).fixedSize()

            if let s = status, s.ahead > 0 || s.behind > 0 {
                Text("↑\(s.ahead) ↓\(s.behind)").font(.caption).foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            Button { Task { await mutate { await GitService.stashSave(at: $0, message: nil) } } } label: { Label("Stash", systemImage: "tray.and.arrow.down") }
                .buttonStyle(.helmSoft)
                .disabled((status?.changes.isEmpty ?? true))
            Button { Task { await mutate { await GitService.fetch(at: $0) } } } label: { Label("Fetch", systemImage: "arrow.down.circle") }
                .buttonStyle(.helmSoft)
            Button { Task { await mutate { await GitService.pull(at: $0) } } } label: { Label("Pull", systemImage: "arrow.down") }
                .buttonStyle(.helmSoft)
            Button { Task { await mutate { await GitService.push(at: $0) } } } label: { Label("Push", systemImage: "arrow.up") }
                .buttonStyle(.helmSoft)
            if busy { ProgressView().controlSize(.small) }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
    }

    // MARK: Left column

    private var leftColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                changeSection("Staged", changes: status?.stagedChanges ?? [], staged: true)
                changeSection("Changes", changes: status?.unstagedChanges ?? [], staged: false)
                commitBox
                Divider().overlay(Theme.stroke)
                GitHistoryView(
                    commits: commits, stashes: stashes,
                    onSelectCommit: { target = .commit(sha: $0.sha) },
                    onPopStash: { s in Task { await mutate { await GitService.stashPop(at: $0, index: s.index) } } },
                    onDropStash: { s in confirm = .dropStash(s) }
                )
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private func changeSection(_ title: String, changes: [GitFileChange], staged: Bool) -> some View {
        if !changes.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("\(title) (\(changes.count))").font(.caption.weight(.semibold)).foregroundStyle(Theme.textSecondary)
                    Spacer()
                    Button(staged ? "Unstage all" : "Stage all") {
                        Task { await mutate { staged ? await GitService.unstageAll(at: $0) : await GitService.stageAll(at: $0) } }
                    }.buttonStyle(.helmSoft).font(.caption)
                }
                ForEach(changes) { change in
                    fileRow(change, staged: staged)
                }
            }
        }
    }

    private func fileRow(_ change: GitFileChange, staged: Bool) -> some View {
        HStack(spacing: 8) {
            Text(change.statusCode.trimmingCharacters(in: .whitespaces).isEmpty ? "•"
                 : String(change.statusCode.prefix(2)))
                .font(.caption.monospaced().bold())
                .foregroundStyle(glyphColor(change)).frame(width: 20)
            Button {
                target = .file(path: change.path, staged: staged)
            } label: {
                Text(change.path).font(.callout).foregroundStyle(Theme.textPrimary)
                    .lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(.plain)
            if staged {
                iconButton("minus.circle", help: "Unstage") {
                    Task { await mutate { await GitService.unstage(at: $0, file: change.path) } }
                }
            } else {
                iconButton("plus.circle", help: "Stage") {
                    Task { await mutate { await GitService.stage(at: $0, file: change.path) } }
                }
                iconButton("arrow.uturn.backward.circle", help: "Discard", tint: Theme.danger) {
                    confirm = .discardFile(change)
                }
            }
        }
        .padding(.vertical, 2)
        .background(isSelected(change, staged: staged) ? Theme.accentSoft : .clear)
    }

    private var commitBox: some View {
        VStack(alignment: .leading, spacing: 6) {
            if app.hasRunningSession(project: project) {
                Label("A session is live in this project — changes may be mid-edit.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(Theme.warn)
            }
            TextEditor(text: $commitMessage)
                .font(.callout).frame(height: 70).scrollContentBackground(.hidden)
                .padding(6).background(RoundedRectangle(cornerRadius: Theme.radiusSmall).fill(Theme.surface))
                .overlay(RoundedRectangle(cornerRadius: Theme.radiusSmall).stroke(Theme.stroke))
                .overlay(alignment: .topLeading) {
                    if commitMessage.isEmpty {
                        Text("Commit message").font(.callout).foregroundStyle(Theme.textTertiary)
                            .padding(.horizontal, 11).padding(.vertical, 14).allowsHitTesting(false)
                    }
                }
            HStack {
                Spacer()
                Button("Commit") { Task { await commit() } }
                    .buttonStyle(.helmPrimary)
                    .disabled(!(status?.hasStagedChanges ?? false) || commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy)
            }
        }
    }

    private var notARepo: some View {
        ContentUnavailableView {
            Label("Not a git repository", systemImage: "xmark.bin")
        } description: {
            Text("This project directory isn't under git version control.")
        } actions: {
            Button("Initialize repository") {
                Task { await mutate { await GitService.initRepo(at: $0) } }
            }.buttonStyle(.helmPrimary)
        }
    }

    // MARK: Actions

    private func reload() async {
        await app.refreshGitStatus(project: project)
        branches = await GitService.branches(at: project.path)
        commits = await GitService.log(at: project.path, limit: 50)
        stashes = await GitService.stashes(at: project.path)
    }

    /// Run a mutation, surface stderr on failure, then reload all panel state.
    private func mutate(_ op: @Sendable (String) async -> GitOpResult) async {
        busy = true
        let result = await op(project.path)
        if !result.ok { errorText = result.stderr.isEmpty ? "Command failed." : result.stderr }
        await reload()
        busy = false
    }

    private func commit() async {
        let message = commitMessage
        await mutate { await GitService.commit(at: $0, message: message) }
        if errorText == nil { commitMessage = "" }
    }

    private func createBranch() async {
        let name = newBranchName.trimmingCharacters(in: .whitespaces)
        newBranchName = ""
        guard !name.isEmpty else { return }
        await mutate { await GitService.createBranch(at: $0, name: name) }
    }

    private func runConfirmed() async {
        guard let action = confirm else { return }
        confirm = nil
        switch action {
        case .discardFile(let c):
            await mutate { await GitService.discard(at: $0, file: c.path, untracked: c.statusCode.hasPrefix("??")) }
        case .discardAll:
            await mutate { await GitService.discardAll(at: $0) }
        case .deleteBranch(let n):
            await mutate { await GitService.deleteBranch(at: $0, name: n) }
        case .dropStash(let s):
            await mutate { await GitService.stashDrop(at: $0, index: s.index) }
        }
    }

    // MARK: Confirmation copy

    private var confirmTitle: String {
        switch confirm {
        case .discardFile, .discardAll: return "Discard changes?"
        case .deleteBranch: return "Delete branch?"
        case .dropStash: return "Drop stash?"
        case .none: return ""
        }
    }
    private var confirmButtonLabel: String {
        switch confirm {
        case .discardFile, .discardAll: return "Discard"
        case .deleteBranch: return "Delete"
        case .dropStash: return "Drop"
        case .none: return ""
        }
    }
    private var confirmMessage: String {
        switch confirm {
        case .discardFile(let c): return "Discard changes to \(c.path)? This cannot be undone."
        case .discardAll: return "Discard ALL tracked changes (git reset --hard HEAD)? Untracked files are kept. This cannot be undone."
        case .deleteBranch(let n): return "Delete branch \(n)?"
        case .dropStash(let s): return "Permanently drop \(s.message)?"
        case .none: return ""
        }
    }

    // MARK: Helpers

    private func isSelected(_ c: GitFileChange, staged: Bool) -> Bool {
        target == .file(path: c.path, staged: staged)
    }
    private func glyphColor(_ change: GitFileChange) -> Color {
        switch change.statusLabel {
        case "Added", "Untracked": return Theme.running
        case "Deleted": return Theme.danger
        case "Modified": return Theme.warn
        default: return Theme.textSecondary
        }
    }
    private func iconButton(_ symbol: String, help: String, tint: Color = Theme.textSecondary, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).foregroundStyle(tint) }
            .buttonStyle(.plain).help(help)
    }
}
```

- [ ] **Step 2: Add a "Discard all" entry point** — extend the `Changes` section header so discard-all is reachable. In `changeSection`, the unstaged header already has "Stage all"; add a discard-all button when `!staged`:

Replace the `HStack` inside `changeSection` with:

```swift
                HStack {
                    Text("\(title) (\(changes.count))").font(.caption.weight(.semibold)).foregroundStyle(Theme.textSecondary)
                    Spacer()
                    Button(staged ? "Unstage all" : "Stage all") {
                        Task { await mutate { staged ? await GitService.unstageAll(at: $0) : await GitService.stageAll(at: $0) } }
                    }.buttonStyle(.helmSoft).font(.caption)
                    if !staged {
                        Button("Discard all") { confirm = .discardAll }
                            .buttonStyle(.helmSoft(Theme.danger)).font(.caption)
                    }
                }
```

- [ ] **Step 3: Build to verify it compiles**

Run: `cd ~/Workspace/personal/Helm && swift build`
Expected: Build succeeds. (If the type-checker times out on the large `body`, split `branchBar`/`leftColumn`/`commitBox` are already separate computed properties — keep them separate; do not inline.)

- [ ] **Step 4: Commit**

```bash
cd ~/Workspace/personal/Helm
git add Sources/Helm/Views/SourceControlView.swift
git commit -m "feat(git): add SourceControlView panel (branches, stage/commit, discard, history)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 7: Wire into ProjectDetailView, retire DiffView, verify

**Files:**
- Modify: `Sources/Helm/Views/ProjectDetailView.swift`
- Delete: `Sources/Helm/Views/DiffView.swift`

- [ ] **Step 1: Render the new panel for the `.diffs` tab**

In `Sources/Helm/Views/ProjectDetailView.swift`, change:
```swift
        case .diffs:
            DiffView(project: project)
```
to:
```swift
        case .diffs:
            SourceControlView(project: project)
```

- [ ] **Step 2: Delete the superseded view**

```bash
cd ~/Workspace/personal/Helm
rm Sources/Helm/Views/DiffView.swift
```

- [ ] **Step 3: Build to verify the whole app compiles with DiffView gone**

Run: `cd ~/Workspace/personal/Helm && swift build`
Expected: Build succeeds with no reference to `DiffView`. (If anything else referenced `DiffView`, repoint it to `SourceControlView`/`GitDiffPane`.)

- [ ] **Step 4: Run the full test suite**

Run: `cd ~/Workspace/personal/Helm && swift test --filter GitServiceTests`
Expected: PASS (Plan 1 tests + the 2 new HelmCore tests from Tasks 1–2).

- [ ] **Step 5: Manual smoke checklist** (run the app: `cd ~/Workspace/personal/Helm && swift run`, open a project that is a git repo, select the **Source Control** tab)

Verify by hand (the SwiftUI layer has no unit harness):
- Branch name shows in the bar; the branch menu lists branches and switches between them.
- Editing a tracked file shows it under **Changes**; **Stage** moves it to **Staged**; **Unstage** moves it back.
- Selecting a file shows its diff on the right; selecting a staged file shows the staged diff.
- Typing a message and pressing **Commit** (enabled only with something staged) clears the changes.
- **Discard** on a file and **Discard all** each prompt a confirmation; confirming reverts.
- **Fetch/Pull/Push** run (errors, e.g. no upstream, surface in the error alert rather than crashing).
- **Recent commits** lists commits; tapping one shows that commit's diff. **Stashes** lists stashes with Pop/Drop.
- Open a project that is NOT a repo → the **Initialize repository** action appears and works.
- With a running session in the project, the amber "session is live" note shows above the commit box.

- [ ] **Step 6: Commit**

```bash
cd ~/Workspace/personal/Helm
git add Sources/Helm/Views/ProjectDetailView.swift
git rm Sources/Helm/Views/DiffView.swift
git commit -m "feat(git): use SourceControlView for the Source Control tab; retire DiffView

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Self-Review

**Spec coverage (the macOS-native slice of the spec's UI section):**
- Branch bar (branch + ahead/behind, fetch/pull/push, branch switch/create/delete) → Task 6 `branchBar`.
- Staged/Unstaged groups, per-file diff, stage/unstage, discard, stage-all/unstage-all → Tasks 1, 6.
- Commit box (multiline, Commit gated on staged) → Task 6 `commitBox`. AI-draft button correctly deferred to Plan 6.
- History (commits, tap → diff) + Stashes (save via the branch-bar **Stash** button; list; pop; drop) → Tasks 2, 4, 5, 6.
- Destructive confirmations + active-session warning → Task 6.
- `git init` on non-repo → Task 6 `notARepo`.

**Placeholder scan:** none — every step has complete code or an exact command. The only judgment hook is the type-checker note in Task 6 Step 3 (keep sub-views as separate computed properties), which is concrete guidance, not a placeholder.

**Type consistency:** `DiffTarget` (Task 4) is consumed by `SourceControlView` (Task 6) with matching `.file(path:staged:)`/`.commit(sha:)` shapes. `gitMutate`/`refreshGitStatus`/`hasRunningSession` (Task 3) are used in Task 6. `GitService.commitDiff` (Task 2) is called by `GitDiffPane` (Task 4). `stagedChanges`/`unstagedChanges`/`hasStagedChanges` (Task 1) are used in Task 6.

**Known minor follow-ups (non-blocking, not in this plan):** the Rust `commitDiff` mirror lands in Plan 4. Stash-save uses no custom message (passes `nil`); a named-stash prompt could be added later.
