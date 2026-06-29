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
    let reloadToken: Int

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
        .task(id: [String(describing: target), String(reloadToken)]) { await load() }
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
