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
