import SwiftUI
import HelmCore

struct HistoryView: View {
    @Environment(AppState.self) private var app
    let project: Project
    var onOpen: (String) -> Void

    private var sessions: [TranscriptSession] { app.transcripts[project.id] ?? [] }

    var body: some View {
        Group {
            if sessions.isEmpty {
                ContentUnavailableView("No sessions yet", systemImage: "clock",
                                       description: Text("Sessions you run in this project will appear here."))
            } else {
                List {
                    ForEach(sessions) { session in
                        SessionRow(
                            session: session,
                            isLive: app.sessions.isRunning(sessionID: session.id),
                            onOpen: { onOpen(session.id) },
                            onResume: {
                                app.resumeSession(project: project, sessionID: session.id, title: session.displayTitle)
                            }
                        )
                    }
                }
            }
        }
        .toolbar {
            ToolbarItem {
                Button { app.refreshTranscripts(projectID: project.id) } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
            }
        }
        .task { app.refreshTranscripts(projectID: project.id) }
    }
}

private struct SessionRow: View {
    let session: TranscriptSession
    let isLive: Bool
    var onOpen: () -> Void
    var onResume: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if isLive {
                        Circle().fill(.green).frame(width: 7, height: 7)
                    }
                    Text(session.displayTitle).font(.headline).lineLimit(1)
                }
                if let prompt = session.firstPrompt, !prompt.isEmpty, session.title != nil {
                    Text(prompt).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                HStack(spacing: 12) {
                    if let started = session.startedAt {
                        Label(started.formatted(date: .abbreviated, time: .shortened),
                              systemImage: "calendar").font(.caption2)
                    }
                    Label("\(session.messageCount) msgs", systemImage: "bubble.left").font(.caption2)
                    if let model = session.model {
                        Label(model, systemImage: "cpu").font(.caption2)
                    }
                }
                .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(spacing: 6) {
                Button("Open", action: onOpen).controlSize(.small)
                Button("Resume", action: onResume).controlSize(.small).buttonStyle(.borderedProminent)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
    }
}
