import SwiftUI
import HelmCore

/// Pick a workflow (scope-badged), choose a target project for space/global
/// workflows, fill params, and start a run.
struct WorkflowLaunchSheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss

    let locations: [WorkflowLocation]
    /// Pre-selected target (the current project when opened from a project tab).
    let defaultProject: Project?

    @State private var selectedLocation: WorkflowLocation?
    @State private var targetProject: Project?
    @State private var params: [RunInput] = []
    @State private var values: [String: String] = [:]

    private var needsProjectPick: Bool { (selectedLocation?.scope ?? .project) != .project }
    private var eligible: [Project] { selectedLocation.map { app.eligibleProjects(for: $0) } ?? [] }

    private var resolvedProject: Project? {
        if needsProjectPick { return targetProject }
        return eligible.first ?? defaultProject
    }
    private var canStart: Bool {
        guard selectedLocation != nil, resolvedProject != nil else { return false }
        return params.filter(\.required).allSatisfy { !(values[$0.name] ?? "").isEmpty }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack { Text("Start a workflow").font(.headline); Spacer() }
                .padding(14).background(Theme.surface)
            Divider().overlay(Theme.stroke)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    section("Choose a workflow")
                    ForEach(locations, id: \.url) { loc in workflowRow(loc) }

                    if needsProjectPick {
                        section("Run in project")
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack { ForEach(eligible) { proj in projectChip(proj) } }
                        }
                    }

                    if !params.isEmpty {
                        section("Parameters")
                        ForEach(params, id: \.name) { p in
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 6) {
                                    Text(p.name).font(.caption).foregroundStyle(Theme.textSecondary)
                                    if p.required { Text("• required").font(.caption2).foregroundStyle(Theme.warn) }
                                }
                                TextField(p.prompt, text: binding(p.name)).textFieldStyle(.roundedBorder)
                            }
                        }
                    }
                }
                .padding(15)
            }
            Divider().overlay(Theme.stroke)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.helmSoft)
                Button("Start run") { start() }.buttonStyle(.helmPrimary).disabled(!canStart)
            }.padding(14).background(Theme.surface)
        }
        .frame(width: 540, height: 520)
        .background(Theme.bg)
        .onAppear { if selectedLocation == nil, let first = locations.first { select(first) } }
    }

    private func binding(_ key: String) -> Binding<String> {
        Binding(get: { values[key] ?? "" }, set: { values[key] = $0 })
    }

    private func select(_ loc: WorkflowLocation) {
        selectedLocation = loc
        values = [:]   // don't let a prior workflow's param values satisfy this one's required check
        targetProject = defaultProject.flatMap { d in app.eligibleProjects(for: loc).first { $0.id == d.id } }
            ?? app.eligibleProjects(for: loc).first
        if let yaml = try? String(contentsOf: loc.url, encoding: .utf8),
           let doc = try? WorkflowParser.parse(yaml: yaml) {
            params = doc.params
        } else { params = [] }
    }

    private func start() {
        guard let loc = selectedLocation, let proj = resolvedProject else { return }
        app.startWorkflow(loc, in: proj, inputs: values)
        dismiss()
    }

    private func section(_ t: String) -> some View {
        Text(t.uppercased()).font(.caption2).tracking(0.6).foregroundStyle(Theme.textTertiary)
    }

    private func workflowRow(_ loc: WorkflowLocation) -> some View {
        let isSel = selectedLocation?.url == loc.url
        return HStack(spacing: 10) {
            Image(systemName: "sparkles").foregroundStyle(Theme.accent)
            Text(loc.name).font(.callout.weight(.medium)).foregroundStyle(Theme.textPrimary)
            Text(loc.scope.rawValue).font(.caption2).pill(scopeColor(loc.scope))
            Spacer()
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
            .stroke(isSel ? Theme.accent : Theme.stroke, lineWidth: isSel ? 2 : 1))
        .contentShape(Rectangle())
        .onTapGesture { select(loc) }
    }

    private func projectChip(_ proj: Project) -> some View {
        let isSel = targetProject?.id == proj.id
        return Text(proj.name).font(.caption)
            .padding(.horizontal, 11).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
                .stroke(isSel ? Theme.accent : Theme.stroke, lineWidth: isSel ? 2 : 1))
            .onTapGesture { targetProject = proj }
    }

    private func scopeColor(_ s: WorkflowScope) -> Color {
        switch s { case .global: return Theme.accent; case .space: return Theme.warn; case .project: return Theme.running }
    }
}
