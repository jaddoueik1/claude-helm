import SwiftUI
import AppKit
import HelmCore

struct SettingsView: View {
    @Environment(AppState.self) private var app
    @State private var claudePathField = ""

    var body: some View {
        Form {
            Section("Claude CLI") {
                HStack {
                    Text("Status")
                    Spacer()
                    if let path = app.claudePath {
                        Label("Found", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(path).font(.caption.monospaced()).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    } else {
                        Label("Not found", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }

                HStack {
                    TextField("Path to claude binary", text: $claudePathField)
                        .textFieldStyle(.roundedBorder)
                    Button("Browse…") {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = true
                        panel.canChooseDirectories = false
                        panel.allowsMultipleSelection = false
                        if panel.runModal() == .OK { claudePathField = panel.url?.path ?? "" }
                    }
                    Button("Apply") {
                        app.setClaudePath(claudePathField.isEmpty ? nil : claudePathField)
                    }
                }
                Text("Leave empty to auto-detect from your login shell's PATH.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Storage") {
                LabeledContent("Workspace file", value: WorkspaceStore.defaultFileURL().path)
                LabeledContent("Transcripts", value: TranscriptPath.projectsRoot().path)
            }
        }
        .formStyle(.grouped)
        .frame(width: 540, height: 320)
        .background(Theme.bg)
        .onAppear { claudePathField = app.claudePath ?? "" }
    }
}
