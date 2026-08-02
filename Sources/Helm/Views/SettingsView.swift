import SwiftUI
import AppKit
import HelmCore

struct SettingsView: View {
    @Environment(AppState.self) private var app
    @State private var claudePathField = ""
    @State private var androidSDKPathField = ""
    @State private var remoteOn = false

    var body: some View {
        Form {
            Section("Remote access (phone)") {
                Toggle("Allow control from my phone", isOn: $remoteOn)
                    .onChange(of: remoteOn) { _, on in on ? app.enableRemote() : app.disableRemote() }

                if app.remoteRunning {
                    LabeledContent("Pairing code") {
                        Text(app.remoteToken)
                            .font(.title3.monospaced().bold()).foregroundStyle(Theme.accent)
                            .textSelection(.enabled)
                    }
                    if app.remoteURLs.isEmpty {
                        Text("Resolving address…").font(.caption).foregroundStyle(.secondary)
                    } else {
                        ForEach(app.remoteURLs, id: \.self) { url in
                            Text(url).font(.caption.monospaced()).foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }

                    if let payload = app.remotePairingURL, let qr = QRCode.image(payload) {
                        HStack {
                            Spacer()
                            VStack(spacing: 6) {
                                Image(nsImage: qr)
                                    .interpolation(.none).resizable()
                                    .frame(width: 190, height: 190)
                                    .padding(8)
                                    .background(RoundedRectangle(cornerRadius: 10).fill(.white))
                                Text("Scan to open & pair automatically")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 4)
                    }
                    Text("On your phone: open the public URL above in Safari, tap “Visit Site” on ngrok's warning page, enter the pairing code, then Share → Add to Home Screen. Works from anywhere (cellular too) over HTTPS.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Turn on to control your sessions from your phone — Helm exposes a public HTTPS URL via ngrok.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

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

            Section("Android SDK") {
                HStack {
                    Text("Status")
                    Spacer()
                    if let path = app.androidSDKPath {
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
                    TextField("Path to Android SDK", text: $androidSDKPathField)
                        .textFieldStyle(.roundedBorder)
                    Button("Browse…") {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = false
                        panel.canChooseDirectories = true
                        panel.allowsMultipleSelection = false
                        if panel.runModal() == .OK { androidSDKPathField = panel.url?.path ?? "" }
                    }
                    Button("Apply") {
                        app.setAndroidSDKPath(androidSDKPathField.isEmpty ? nil : androidSDKPathField)
                    }
                }
                Text("Leave empty to auto-detect from $ANDROID_HOME or ~/Library/Android/sdk.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Storage") {
                LabeledContent("Workspace file", value: WorkspaceStore.defaultFileURL().path)
                LabeledContent("Transcripts", value: TranscriptPath.projectsRoot().path)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 600)
        .background(Theme.bg)
        .onAppear {
            claudePathField = app.claudePath ?? ""
            androidSDKPathField = app.androidSDKPath ?? ""
            remoteOn = app.remoteRunning
        }
    }
}
