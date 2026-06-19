import SwiftUI
import HelmCore

struct DiffView: View {
    @Environment(AppState.self) private var app
    let project: Project

    @State private var selectedFile: String?
    @State private var diffText: String = ""
    @State private var loading = false

    private var status: GitStatus? { app.gitStatuses[project.id] }

    var body: some View {
        Group {
            if let status, !status.isRepository {
                ContentUnavailableView("Not a git repository", systemImage: "xmark.bin",
                                       description: Text("This project directory isn't under git version control."))
            } else if let status, status.changes.isEmpty {
                ContentUnavailableView("No changes", systemImage: "checkmark.seal",
                                       description: Text("The working tree is clean."))
            } else {
                HStack(spacing: 0) {
                    fileList
                    Divider()
                    diffPane
                }
            }
        }
        .toolbar {
            ToolbarItem {
                Button { app.refreshGit(project: project) } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
            }
        }
        .task { app.refreshGit(project: project) }
        .onChange(of: selectedFile) { _, file in
            Task { await loadDiff(file: file) }
        }
    }

    private var fileList: some View {
        List(selection: $selectedFile) {
            Section("Changed files") {
                ForEach(status?.changes ?? []) { change in
                    HStack(spacing: 8) {
                        Text(statusGlyph(change))
                            .font(.caption.monospaced().bold())
                            .foregroundStyle(color(for: change))
                            .frame(width: 18)
                        Text(change.path)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    .tag(change.path)
                }
            }
        }
        .frame(width: 260)
    }

    private var diffPane: some View {
        Group {
            if loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if selectedFile == nil {
                ContentUnavailableView("Select a file", systemImage: "doc.text.magnifyingglass")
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
    }

    private var diffLines: [String] {
        diffText.components(separatedBy: "\n")
    }

    private func loadDiff(file: String?) async {
        guard let file else { diffText = ""; return }
        loading = true
        let staged = status?.changes.first(where: { $0.path == file })?.staged ?? false
        diffText = await GitService.diff(at: project.path, file: file, staged: staged)
        loading = false
    }

    private func statusGlyph(_ change: GitFileChange) -> String {
        let code = change.statusCode.trimmingCharacters(in: .whitespaces)
        return code.isEmpty ? "•" : String(code.prefix(2))
    }

    private func color(for change: GitFileChange) -> Color {
        switch change.statusLabel {
        case "Added", "Untracked": return .green
        case "Deleted": return .red
        case "Modified": return .orange
        default: return .secondary
        }
    }

    private func lineColor(_ line: String) -> Color {
        if line.hasPrefix("+") && !line.hasPrefix("+++") { return .green }
        if line.hasPrefix("-") && !line.hasPrefix("---") { return .red }
        if line.hasPrefix("@@") { return .blue }
        if line.hasPrefix("diff ") || line.hasPrefix("index ") { return .secondary }
        return .primary
    }

    private func lineBackground(_ line: String) -> Color {
        if line.hasPrefix("+") && !line.hasPrefix("+++") { return .green.opacity(0.08) }
        if line.hasPrefix("-") && !line.hasPrefix("---") { return .red.opacity(0.08) }
        return .clear
    }
}
