import SwiftUI
import HelmCore

struct SuperpowersView: View {
    let project: Project

    @State private var listing = SuperpowersListing.empty
    @State private var selected: SuperDoc?
    @State private var content = ""
    @State private var loadError: String?

    var body: some View {
        Group {
            if !listing.available {
                ContentUnavailableView("No specs or plans", systemImage: "sparkles",
                    description: Text("Add documents under docs/superpowers/specs or docs/superpowers/plans to see them here."))
            } else {
                HSplitView {
                    docList.frame(minWidth: 240, idealWidth: 300, maxWidth: 420)
                    detail.frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .background(Theme.bg)
        .toolbar {
            ToolbarItem { Button { Task { await load() } } label: { Label("Refresh", systemImage: "arrow.clockwise") } }
        }
        .task(id: project.id) { await load() }
    }

    private var docList: some View {
        List(selection: selectionBinding) {
            group("Specs", listing.specs)
            group("Plans", listing.plans)
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)   // let Theme.sidebar show instead of the system material
        .background(Theme.sidebar)
    }

    private var selectionBinding: Binding<SuperDoc?> {
        Binding(get: { selected }, set: { if let doc = $0 { Task { await select(doc) } } })
    }

    @ViewBuilder
    private func group(_ title: String, _ docs: [SuperDoc]) -> some View {
        if !docs.isEmpty {
            Section("\(title) (\(docs.count))") {
                ForEach(docs) { doc in SuperDocRow(doc: doc).tag(doc) }
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let loadError {
            ContentUnavailableView("Couldn't open document", systemImage: "exclamationmark.triangle",
                                   description: Text(loadError))
        } else if selected == nil {
            ContentUnavailableView("Select a document", systemImage: "doc.text",
                                   description: Text("Choose a spec or plan from the list."))
        } else {
            MarkdownWebView(markdown: content).background(Theme.bg)
        }
    }

    private func load() async {
        listing = await SuperpowersService.list(projectPath: project.path)
        let all = listing.specs + listing.plans
        if let sel = selected, all.contains(where: { $0.id == sel.id }) { return }
        if let first = listing.specs.first ?? listing.plans.first { await select(first) }
        else { selected = nil; content = "" }
    }

    private func select(_ doc: SuperDoc) async {
        selected = doc; loadError = nil
        switch await SuperpowersService.read(projectPath: project.path, relPath: doc.relPath) {
        case .success(let text): content = text
        case .failure(let err): content = ""; loadError = Self.message(for: err)
        }
    }

    static func message(for err: SuperpowersError) -> String {
        switch err {
        case .invalidPath: return "That file is outside the project's superpowers folder."
        case .tooLarge:    return "This document is too large to render."
        case .unreadable:  return "The file could not be read."
        }
    }
}

private struct SuperDocRow: View {
    let doc: SuperDoc
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(doc.title).font(.callout.weight(.medium)).foregroundStyle(Theme.textPrimary).lineLimit(1)
            HStack(spacing: 8) {
                if let date = doc.date { Text(date).font(.caption2).foregroundStyle(Theme.textTertiary) }
                Text(Self.sizeText(doc.sizeBytes)).font(.caption2).foregroundStyle(Theme.textTertiary)
            }
        }
        .padding(.vertical, 2)
    }
    static func sizeText(_ bytes: Int) -> String {
        if bytes >= 1_048_576 { return String(format: "%.1f MB", Double(bytes) / 1_048_576) }
        if bytes >= 1024 { return "\(bytes / 1024) KB" }
        return "\(bytes) B"
    }
}
