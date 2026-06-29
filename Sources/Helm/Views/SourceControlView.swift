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
    @State private var reloadToken = 0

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
                        GitDiffPane(project: project, target: target, reloadToken: reloadToken)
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
                    if !staged {
                        Button("Discard all") { confirm = .discardAll }
                            .buttonStyle(.helmSoft(Theme.danger)).font(.caption)
                    }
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
        reloadToken &+= 1
    }

    /// Run a mutation, surface stderr on failure, then reload all panel state.
    private func mutate(_ op: @Sendable (String) async -> GitOpResult) async {
        guard !busy else { return }
        errorText = nil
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
