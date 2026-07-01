import SwiftUI
import HelmCore

/// Structured node-builder form. Authors a `WorkflowDocument` visually and saves it
/// through `AppState.saveWorkflow`. Live-validates via `WorkflowValidator`; Save is
/// disabled while any error remains.
struct WorkflowBuilderSheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss

    /// The file being edited (nil for New / Duplicate → a fresh file).
    let editing: URL?
    /// Project preselected when opened from a project tab (drives default scope).
    let defaultProject: Project?

    @State private var draft: WorkflowDraftModel
    @State private var targetProject: Project?
    @State private var targetSpace: Space?
    @State private var saveError: String?

    private static let skillSuggestions = [
        "brainstorming", "writing-plans", "executing-plans",
        "systematic-debugging", "test-driven-development", "requesting-code-review",
    ]

    init(editing: URL?, defaultProject: Project?, initialDraft: WorkflowDraftModel) {
        self.editing = editing
        self.defaultProject = defaultProject
        _draft = State(initialValue: initialDraft)
    }

    private var errors: [WorkflowError] { WorkflowValidator.validate(draft.toDocument()) }
    private var nameValid: Bool { WorkflowWriter.isSafeName(draft.name) }
    private var scopeTargetReady: Bool {
        switch draft.scope {
        case .global:  return true
        case .project: return targetProject != nil
        case .space:   return targetSpace != nil
        }
    }
    private var canSave: Bool { nameValid && errors.isEmpty && scopeTargetReady }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.stroke)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    metadataSection
                    runParamsSection
                    nodesSection
                    if !nameValid && !draft.name.isEmpty {
                        errorLine("Name must be lowercase letters, digits, or hyphens.")
                    }
                    ForEach(Array(errors.enumerated()), id: \.offset) { _, e in
                        errorLine(errorText(e))
                    }
                }
                .padding(16)
            }
            Divider().overlay(Theme.stroke)
            footer
        }
        .frame(width: 640, height: 640)
        .background(Theme.bg)
        .onAppear(perform: seedTargets)
    }

    private var header: some View {
        HStack {
            Text(editing == nil ? "Create workflow" : "Edit workflow")
                .font(.headline)
            Spacer()
        }
        .padding(14).background(Theme.surface)
    }

    private var metadataSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Workflow")
            TextField("name (lowercase-hyphen)", text: $draft.name)
                .textFieldStyle(.roundedBorder)
                .disabled(editing != nil)
            TextField("description (optional)", text: $draft.descriptionText)
                .textFieldStyle(.roundedBorder)
            Picker("Scope", selection: $draft.scope) {
                Text("Project").tag(WorkflowScope.project)
                Text("Space").tag(WorkflowScope.space)
                Text("Global").tag(WorkflowScope.global)
            }
            .pickerStyle(.segmented)
            .disabled(editing != nil)
            if draft.scope == .project {
                scopePicker(app.authoringProjects, selection: $targetProject,
                            label: { $0.name }, id: { $0.id })
            } else if draft.scope == .space {
                scopePicker(app.authoringSpaces, selection: $targetSpace,
                            label: { $0.name }, id: { $0.id })
            }
        }
    }

    private var runParamsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionTitle("Run parameters")
                Spacer()
                Button { draft.params.append(RunParamDraft()) } label: { Image(systemName: "plus") }
                    .buttonStyle(.helmSoft)
            }
            ForEach($draft.params) { $p in
                HStack(spacing: 6) {
                    TextField("name", text: $p.name).textFieldStyle(.roundedBorder).frame(width: 120)
                    TextField("prompt", text: $p.prompt).textFieldStyle(.roundedBorder)
                    Toggle("req", isOn: $p.required).toggleStyle(.checkbox)
                    Button { draft.params.removeAll { $0.id == p.id } } label: { Image(systemName: "trash") }
                        .buttonStyle(.helmSoft)
                }
            }
        }
    }

    private var nodesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionTitle("Nodes")
                Spacer()
                Button { draft.nodes.append(NodeDraft()) } label: { Image(systemName: "plus") }
                    .buttonStyle(.helmSoft)
            }
            ForEach($draft.nodes) { $node in
                nodeCard(node: $node)
            }
        }
    }

    private func nodeCard(node: Binding<NodeDraft>) -> some View {
        // Index is derived from the stable row id — binding-based ForEach gives no index.
        let index = draft.nodes.firstIndex { $0.id == node.wrappedValue.id } ?? 0
        let priorIDs = draft.nodes.prefix(index).map(\.nodeID).filter { !$0.isEmpty }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("node id", text: node.nodeID).textFieldStyle(.roundedBorder).frame(width: 150)
                Spacer()
                Button { move(node.wrappedValue.id, by: -1) } label: { Image(systemName: "arrow.up") }
                    .buttonStyle(.helmSoft).disabled(index == 0)
                Button { move(node.wrappedValue.id, by: 1) } label: { Image(systemName: "arrow.down") }
                    .buttonStyle(.helmSoft).disabled(index == draft.nodes.count - 1)
                Button { draft.nodes.removeAll { $0.id == node.wrappedValue.id } } label: { Image(systemName: "trash") }
                    .buttonStyle(.helmSoft)
            }
            HStack(spacing: 6) {
                skillField(node.skill)
                TextField("prompt", text: node.prompt, axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(1...4)
            }
            HStack(spacing: 12) {
                needsMenu(node: node, priorIDs: priorIDs)
                Picker("gate", selection: node.gate) {
                    Text("auto").tag(GateKind.auto)
                    Text("manual").tag(GateKind.manual)
                }.frame(width: 150)
            }
            outputsEditor(node: node)
            inputsEditor(node: node, index: index)
            advancedDisclosure(node: node)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous).stroke(Theme.stroke, lineWidth: 1))
    }

    private func skillField(_ skill: Binding<String>) -> some View {
        HStack(spacing: 4) {
            TextField("skill (optional)", text: skill).textFieldStyle(.roundedBorder).frame(width: 170)
            Menu {
                ForEach(Self.skillSuggestions, id: \.self) { s in
                    Button(s) { skill.wrappedValue = s }
                }
            } label: { Image(systemName: "chevron.down") }
            .menuStyle(.borderlessButton).frame(width: 18)
        }
    }

    private func needsMenu(node: Binding<NodeDraft>, priorIDs: [String]) -> some View {
        Menu {
            if priorIDs.isEmpty {
                Text("no earlier nodes").foregroundStyle(Theme.textTertiary)
            } else {
                ForEach(priorIDs, id: \.self) { pid in
                    Button {
                        if node.wrappedValue.needs.contains(pid) { node.wrappedValue.needs.remove(pid) }
                        else { node.wrappedValue.needs.insert(pid) }
                    } label: {
                        if node.wrappedValue.needs.contains(pid) {
                            Label(pid, systemImage: "checkmark")
                        } else {
                            Text(pid)
                        }
                    }
                }
            }
        } label: {
            Text(node.wrappedValue.needs.isEmpty ? "needs: none"
                 : "needs: " + node.wrappedValue.needs.sorted().joined(separator: ", "))
                .font(.caption)
        }
        .menuStyle(.borderlessButton)
    }

    private func outputsEditor(node: Binding<NodeDraft>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Outputs").font(.caption2).foregroundStyle(Theme.textTertiary)
                Button { node.wrappedValue.outputs.append(OutputDraft()) } label: { Image(systemName: "plus") }
                    .buttonStyle(.helmSoft)
            }
            ForEach(node.outputs) { $o in
                HStack(spacing: 6) {
                    TextField("name", text: $o.name).textFieldStyle(.roundedBorder).frame(width: 120)
                    Text("=").foregroundStyle(Theme.textTertiary)
                    TextField("glob e.g. docs/**/*.md", text: $o.glob).textFieldStyle(.roundedBorder)
                    Button { node.wrappedValue.outputs.removeAll { $0.id == o.id } } label: { Image(systemName: "trash") }
                        .buttonStyle(.helmSoft)
                }
            }
        }
    }

    private func inputsEditor(node: Binding<NodeDraft>, index: Int) -> some View {
        // Inputs may bind to any output declared by an earlier node.
        let priorOutputs: [(node: String, output: String)] = draft.nodes.prefix(index).flatMap { n in
            n.outputs.filter { !$0.name.isEmpty }.map { (n.nodeID, $0.name) }
        }
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Inputs").font(.caption2).foregroundStyle(Theme.textTertiary)
                Button { node.wrappedValue.inputs.append(InputDraft()) } label: { Image(systemName: "plus") }
                    .buttonStyle(.helmSoft).disabled(priorOutputs.isEmpty)
            }
            ForEach(node.inputs) { $inp in
                HStack(spacing: 6) {
                    TextField("name", text: $inp.name).textFieldStyle(.roundedBorder).frame(width: 100)
                    Text("←").foregroundStyle(Theme.textTertiary)
                    sourceMenu(inp: $inp, priorOutputs: priorOutputs)
                    Button { node.wrappedValue.inputs.removeAll { $0.id == inp.id } } label: { Image(systemName: "trash") }
                        .buttonStyle(.helmSoft)
                }
            }
        }
    }

    private func sourceMenu(inp: Binding<InputDraft>, priorOutputs: [(node: String, output: String)]) -> some View {
        Menu {
            ForEach(0..<priorOutputs.count, id: \.self) { i in
                let po = priorOutputs[i]
                Button("\(po.node).\(po.output)") {
                    inp.wrappedValue.fromNode = po.node
                    inp.wrappedValue.fromOutput = po.output
                }
            }
        } label: {
            Text(inp.wrappedValue.fromNode.isEmpty ? "pick source"
                 : "\(inp.wrappedValue.fromNode).\(inp.wrappedValue.fromOutput)").font(.caption)
        }
        .menuStyle(.borderlessButton)
    }

    private func advancedDisclosure(node: Binding<NodeDraft>) -> some View {
        DisclosureGroup(isExpanded: node.showAdvanced) {
            HStack(spacing: 8) {
                TextField("model (inherit)", text: node.model).textFieldStyle(.roundedBorder).frame(width: 140)
                Picker("effort", selection: node.effort) {
                    Text("inherit").tag(Effort?.none)
                    ForEach([Effort.low, .medium, .high, .xhigh, .max], id: \.self) { e in
                        Text(e.rawValue).tag(Effort?.some(e))
                    }
                }.frame(width: 150)
                Picker("perm", selection: node.permission) {
                    Text("inherit").tag(WorkflowPermissionMode?.none)
                    ForEach([WorkflowPermissionMode.default, .acceptEdits, .plan, .bypassPermissions], id: \.self) { p in
                        Text(p.rawValue).tag(WorkflowPermissionMode?.some(p))
                    }
                }.frame(width: 170)
            }
            .padding(.top, 4)
        } label: {
            Text("Advanced").font(.caption).foregroundStyle(Theme.textSecondary)
        }
    }

    private var footer: some View {
        HStack {
            if let saveError { Text(saveError).font(.caption).foregroundStyle(Theme.warn) }
            Spacer()
            Button("Cancel") { dismiss() }.buttonStyle(.helmSoft)
            Button("Save") { save() }.buttonStyle(.helmPrimary).disabled(!canSave)
        }
        .padding(14).background(Theme.surface)
    }

    private func seedTargets() {
        targetProject = defaultProject ?? app.authoringProjects.first
        targetSpace = app.authoringSpaces.first { $0.projects.contains { $0.id == defaultProject?.id } }
            ?? app.authoringSpaces.first
    }

    private func move(_ id: UUID, by delta: Int) {
        guard let i = draft.nodes.firstIndex(where: { $0.id == id }) else { return }
        let j = i + delta
        guard draft.nodes.indices.contains(j) else { return }
        draft.nodes.swapAt(i, j)
    }

    private func save() {
        saveError = nil
        do {
            _ = try app.saveWorkflow(draft.toDocument(),
                                     scope: draft.scope,
                                     project: draft.scope == .project ? targetProject : nil,
                                     spaceID: draft.scope == .space ? targetSpace?.id : nil,
                                     overwriting: editing)
            dismiss()
        } catch let e as WorkflowWriter.WriteError {
            saveError = message(for: e)
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func message(for e: WorkflowWriter.WriteError) -> String {
        switch e {
        case .invalidName(let n):        return "'\(n)' is not a valid name."
        case .nameExists(let n, let s):  return "A workflow named '\(n)' already exists in \(s.rawValue)."
        case .isBuiltIn(let n):          return "'\(n)' is a built-in; duplicate it into another scope."
        case .invalidDocument(let m):    return m
        case .roundTripMismatch(let m):  return "Internal error serializing the workflow: \(m)"
        case .notManaged(let url):       return "Refusing to modify a file outside Helm's workflow folders: \(url.lastPathComponent)."
        case .scopeUnavailable(let s):   return "No target for \(s.rawValue) scope."
        }
    }

    private func errorText(_ e: WorkflowError) -> String {
        switch e { case .parse(let m), .validation(let m): return m }
    }

    private func sectionTitle(_ t: String) -> some View {
        Text(t.uppercased()).font(.caption2).tracking(0.6).foregroundStyle(Theme.textTertiary)
    }
    private func errorLine(_ t: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warn)
            Text(t).font(.caption).foregroundStyle(Theme.warn)
        }
    }

    @ViewBuilder
    private func scopePicker<T: Identifiable, ID: Hashable>(
        _ items: [T], selection: Binding<T?>, label: @escaping (T) -> String, id: @escaping (T) -> ID
    ) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                ForEach(items) { item in
                    let isSel = selection.wrappedValue.map { id($0) == id(item) } ?? false
                    Text(label(item)).font(.caption)
                        .padding(.horizontal, 11).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous).fill(Theme.surface))
                        .overlay(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
                            .stroke(isSel ? Theme.accent : Theme.stroke, lineWidth: isSel ? 2 : 1))
                        .onTapGesture { selection.wrappedValue = item }
                }
            }
        }
    }
}
