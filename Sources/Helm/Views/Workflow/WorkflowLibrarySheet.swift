import SwiftUI
import HelmCore

/// Manage workflow *definitions*: list by scope, create / edit / duplicate / delete.
/// Built-ins are Duplicate-only. Separate from the runs list.
struct WorkflowLibrarySheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss

    /// Project context (drives the builder's default scope). nil = mission control.
    let project: Project?
    @State private var rows: [WorkflowLocation]
    @State private var builder: BuilderRequest?
    @State private var pendingDelete: WorkflowLocation?

    init(locations: [WorkflowLocation], project: Project?) {
        self.project = project
        _rows = State(initialValue: locations)
    }

    /// Re-query the resolver after a create/edit/duplicate/delete (definitions live on
    /// disk, not in an @Observable property, so nothing else triggers a refresh).
    private func reload() {
        rows = project.map { app.availableWorkflows(forProject: $0) }
            ?? app.availableWorkflowsForMissionControl()
    }

    /// Identifies which builder configuration to present.
    struct BuilderRequest: Identifiable {
        let id = UUID()
        let editing: URL?
        let draft: WorkflowDraftModel
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Workflows").font(.headline)
                Spacer()
                Button { newWorkflow() } label: { Label("New workflow", systemImage: "plus") }
                    .buttonStyle(.helmPrimary)
            }
            .padding(14).background(Theme.surface)
            Divider().overlay(Theme.stroke)

            if rows.isEmpty {
                WorkflowEmptyState("No workflows yet",
                                   message: "Create one to orchestrate multi-session work.",
                                   actionTitle: "New workflow", action: { newWorkflow() })
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(rows, id: \.url) { row($0) }
                    }.padding(14)
                }
            }
            Divider().overlay(Theme.stroke)
            HStack { Spacer(); Button("Done") { dismiss() }.buttonStyle(.helmSoft) }
                .padding(14).background(Theme.surface)
        }
        .frame(width: 560, height: 520)
        .background(Theme.bg)
        .sheet(item: $builder, onDismiss: reload) { req in
            WorkflowBuilderSheet(editing: req.editing, defaultProject: project, initialDraft: req.draft)
        }
        .alert("Delete workflow?",
               isPresented: Binding(get: { pendingDelete != nil },
                                    set: { if !$0 { pendingDelete = nil } }),
               presenting: pendingDelete) { loc in
            Button("Delete", role: .destructive) { performDelete(loc) }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: { loc in Text("Remove '\(loc.name)' (\(loc.scope.rawValue)). This cannot be undone.") }
    }

    private func row(_ loc: WorkflowLocation) -> some View {
        let builtIn = app.isBuiltIn(loc)
        return HStack(spacing: 10) {
            Image(systemName: "sparkles").foregroundStyle(Theme.accent)
            Text(loc.name).font(.callout.weight(.medium)).foregroundStyle(Theme.textPrimary)
            Text(loc.scope.rawValue).font(.caption2).pill(scopeColor(loc.scope))
            if builtIn { Text("built-in").font(.caption2).pill(Theme.textTertiary) }
            Spacer()
            Button("Duplicate") { duplicate(loc) }.buttonStyle(.helmSoft)
            if !builtIn {
                Button("Edit") { edit(loc) }.buttonStyle(.helmSoft)
                Button("Delete") { pendingDelete = loc }.buttonStyle(.helmSoft)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous).stroke(Theme.stroke, lineWidth: 1))
    }

    private func newWorkflow() {
        builder = BuilderRequest(editing: nil,
                                 draft: .blank(scope: project != nil ? .project : .global))
    }

    private func edit(_ loc: WorkflowLocation) {
        guard let doc = app.loadWorkflowDocument(loc) else { return }
        builder = BuilderRequest(editing: loc.url,
                                 draft: .from(doc, name: loc.name, scope: loc.scope))
    }

    private func duplicate(_ loc: WorkflowLocation) {
        guard let doc = app.loadWorkflowDocument(loc) else { return }
        // A copy is a brand-new file (editing: nil), pre-named to avoid colliding
        // with the source, scoped to the current project when we have one.
        let d = WorkflowDraftModel.from(doc, name: loc.name + "-copy",
                                        scope: project != nil ? .project : loc.scope)
        builder = BuilderRequest(editing: nil, draft: d)
    }

    private func performDelete(_ loc: WorkflowLocation) {
        try? app.deleteWorkflow(loc)
        reload()
        pendingDelete = nil
    }

    private func scopeColor(_ s: WorkflowScope) -> Color {
        switch s { case .global: Theme.accent; case .space: Theme.warn; case .project: Theme.running }
    }
}
