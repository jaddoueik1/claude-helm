import SwiftUI
import HelmCore

struct NewSessionSheet: View {
    @Environment(AppState.self) private var app
    @Environment(\.dismiss) private var dismiss
    let project: Project

    @State private var prompt = ""
    @State private var model = ""          // empty = default
    @State private var permission: PermissionMode = .default

    private let models: [(String, String)] = [
        ("Default", ""),
        ("Opus", "opus"),
        ("Sonnet", "sonnet"),
        ("Haiku", "haiku"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New Session").font(.title2.bold())
            Text(project.name).font(.callout).foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                Text("Initial prompt (optional)").font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $prompt)
                    .font(.body.monospaced())
                    .frame(height: 120)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
            }

            HStack(spacing: 16) {
                Picker("Model", selection: $model) {
                    ForEach(models, id: \.1) { Text($0.0).tag($0.1) }
                }
                Picker("Permissions", selection: $permission) {
                    ForEach(PermissionMode.allCases) { Text($0.label).tag($0) }
                }
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Start Session") {
                    app.startNewSession(
                        project: project,
                        prompt: prompt.isEmpty ? nil : prompt,
                        model: model.isEmpty ? nil : model,
                        permissionMode: permission
                    )
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(app.claudePath == nil)
            }
        }
        .padding(20)
        .frame(width: 460)
        .background(Theme.bg)
    }
}
