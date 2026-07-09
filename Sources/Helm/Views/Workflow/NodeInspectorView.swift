import SwiftUI
import HelmCore

/// Right-hand inspector for the selected node: status, resolved params with layer
/// badges, input/output bindings, gate controls, and "Open session".
struct NodeInspectorView: View {
    let run: WorkflowRun
    let document: WorkflowDocument?
    let nodeID: String
    var onApprove: () -> Void
    var onReject: () -> Void
    var onRevise: (String) -> Void
    var onOpenSession: (String) -> Void   // sessionID
    var teamProjection: TeamProjection? = nil

    @State private var feedback = ""
    private var isOrchestrator: Bool { nodeDef?.type == .orchestrator }

    private func projectionText(_ p: TeamProjection) -> String {
        let count = "\(p.hasNested ? "≥" : "")\(p.adds)"
        if let cap = p.cap { return "Team adds \(count) agents · subtree \(p.used)/\(cap)" }
        return "Team adds \(count) agents"
    }

    private var nodeDef: NodeDef? { document?.nodes.first { $0.id == nodeID } }
    private var nodeRun: NodeRun? { run.nodeRun(id: nodeID) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let nr = nodeRun {
                    HStack(spacing: 8) {
                        StatusDot(color: WorkflowStatus.color(nr.status), glow: nr.status == .running)
                        Text(nodeID).font(.headline).foregroundStyle(Theme.textPrimary)
                    }
                    Text("\(WorkflowStatus.label(nr.status)) · \(nodeDef?.recipe.skill ?? "prompt")")
                        .font(.caption).foregroundStyle(Theme.textSecondary)

                    params
                    bindings(nr)

                    if nr.status == .awaitingGate { gateBox }

                    if let sid = nr.sessionIDs.last {
                        Button { onOpenSession(sid) } label: {
                            Label("Open session", systemImage: "terminal")
                        }.buttonStyle(.helmSoft)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.sidebar)
    }

    @ViewBuilder private var params: some View {
        if let def = nodeDef, let defaults = document?.defaults {
            VStack(spacing: 0) {
                paramRow("model", def.params.model ?? defaults.model ?? "—",
                         ParamProvenance.layer(\.model, node: def.params, defaults: defaults))
                paramRow("effort", (def.params.effort ?? defaults.effort)?.rawValue ?? "—",
                         ParamProvenance.layer(\.effort, node: def.params, defaults: defaults))
                paramRow("permission", (def.params.permissionMode ?? defaults.permissionMode)?.rawValue ?? "default",
                         ParamProvenance.layer(\.permissionMode, node: def.params, defaults: defaults))
            }
        }
    }

    private func paramRow(_ key: String, _ value: String, _ layer: ParamLayer) -> some View {
        HStack {
            Text(key).font(.caption).foregroundStyle(Theme.textSecondary)
            Spacer()
            Text(value).font(.caption).foregroundStyle(Theme.textPrimary)
            Text(WorkflowStatus.badge(layer)).font(.caption2).pill()
        }
        .padding(.vertical, 5)
        .overlay(Rectangle().fill(Theme.stroke).frame(height: 1), alignment: .bottom)
    }

    @ViewBuilder private func bindings(_ nr: NodeRun) -> some View {
        if let def = nodeDef {
            if !def.inputs.isEmpty {
                Text("Inputs").font(.caption2).foregroundStyle(Theme.textTertiary)
                ForEach(def.inputs.sorted(by: { $0.key < $1.key }), id: \.key) { name, binding in
                    HStack {
                        Text(name).font(.caption).foregroundStyle(Theme.textSecondary)
                        Spacer()
                        Text(binding.from).font(.caption2).foregroundStyle(Theme.textTertiary)
                    }
                }
            }
            if !def.outputs.isEmpty {
                Text("Outputs").font(.caption2).foregroundStyle(Theme.textTertiary).padding(.top, 4)
                ForEach(def.outputs.sorted(by: { $0.key < $1.key }), id: \.key) { name, glob in
                    HStack {
                        Text(name).font(.caption).foregroundStyle(Theme.textSecondary)
                        Spacer()
                        Text(nr.artifacts[name].map { ($0 as NSString).lastPathComponent } ?? glob)
                            .font(.caption2).foregroundStyle(Theme.textTertiary)
                    }
                }
            }
        }
    }

    private var gateBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(isOrchestrator ? "Review the proposed team" : "Manual gate — review before proceeding",
                  systemImage: "hand.raised.fill")
                .font(.caption).foregroundStyle(Theme.warn)
            if let proj = teamProjection {
                Text(projectionText(proj))
                    .font(.caption2).monospacedDigit()
                    .foregroundStyle(proj.overBudget ? Theme.danger : Theme.textSecondary)
            }
            if isOrchestrator {
                TextField("Feedback for a revised team…", text: $feedback, axis: .vertical)
                    .textFieldStyle(.roundedBorder).font(.caption).lineLimit(2...5)
            }
            HStack {
                Button("Approve", action: onApprove).buttonStyle(.helmPrimary)
                if isOrchestrator {
                    Button("Revise") { onRevise(feedback.trimmingCharacters(in: .whitespacesAndNewlines)); feedback = "" }
                        .buttonStyle(.helmSoft(Theme.accent))
                        .disabled(feedback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Button("Reject", action: onReject).buttonStyle(.helmSoft(Theme.danger))
            }
        }
        .padding(11)
        .background(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
            .fill(Theme.warn.opacity(0.09)))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusSmall, style: .continuous)
            .stroke(Theme.warn.opacity(0.35), lineWidth: 1))
    }
}
