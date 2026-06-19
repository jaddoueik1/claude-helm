import SwiftUI
import HelmCore

struct ConversationView: View {
    let project: Project
    let sessionID: String?

    @State private var events: [TranscriptEvent] = []
    @State private var lastSignature = ""

    /// The transcript file is named deterministically by session id, so the view
    /// reads it directly rather than depending on the watcher/cache pipeline.
    private var fileURL: URL? {
        guard let sessionID, !sessionID.isEmpty else { return nil }
        return project.transcriptDirectory.appendingPathComponent("\(sessionID).jsonl")
    }

    var body: some View {
        Group {
            if sessionID == nil {
                ContentUnavailableView("No conversation", systemImage: "bubble.left.and.bubble.right",
                                       description: Text("Start a session or pick one from History."))
            } else if events.isEmpty {
                ContentUnavailableView("Waiting for messages…", systemImage: "ellipsis.bubble",
                                       description: Text("This session has not written any messages yet."))
            } else {
                conversationList
            }
        }
        // Restart the polling loop whenever the focused session changes.
        .task(id: sessionID) { await pollLoop() }
    }

    private var conversationList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(events) { event in
                        EventRow(event: event).id(event.id)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(16)
            }
            .onChange(of: events.count) { _, _ in
                withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
    }

    /// Polls the transcript file directly and re-parses whenever it changes.
    /// Self-contained: works even before the directory watcher/cache catches up.
    private func pollLoop() async {
        events = []
        lastSignature = ""
        guard let fileURL else { return }
        while !Task.isCancelled {
            let signature = Self.signature(of: fileURL)
            if signature != lastSignature {
                lastSignature = signature
                let url = fileURL
                let parsed = await Task.detached(priority: .userInitiated) {
                    TranscriptParser.parseEvents(fileURL: url)
                }.value
                if Task.isCancelled { return }
                events = parsed
            }
            try? await Task.sleep(nanoseconds: 800_000_000) // 0.8s
        }
    }

    private static func signature(of url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return "\(values?.fileSize ?? -1):\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
    }
}

private struct EventRow: View {
    let event: TranscriptEvent

    private var isToolResultOnly: Bool {
        !event.blocks.isEmpty && event.blocks.allSatisfy {
            if case .toolResult = $0 { return true }; return false
        }
    }

    var body: some View {
        switch event.kind {
        case .summary:
            Label(event.plainText, systemImage: "text.append")
                .font(.caption).foregroundStyle(.secondary)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.4)))
        case .user where isToolResultOnly:
            blocksView(role: nil)
        case .user:
            messageBubble(role: "You", color: .blue)
        case .assistant:
            messageBubble(role: "Claude", color: .purple)
        case .system, .other:
            blocksView(role: "System")
        }
    }

    private func messageBubble(role: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(role).font(.caption.bold()).foregroundStyle(color)
                if let ts = event.timestamp {
                    Text(ts.formatted(date: .omitted, time: .standard))
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            blocksView(role: nil)
        }
    }

    @ViewBuilder
    private func blocksView(role: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let role { Text(role).font(.caption.bold()).foregroundStyle(.secondary) }
            ForEach(event.blocks) { block in
                BlockView(block: block)
            }
        }
    }
}

private struct BlockView: View {
    let block: ContentBlock
    @State private var expanded = false

    var body: some View {
        switch block {
        case .text(let text):
            Text(text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        case .thinking(let text):
            DisclosureGroup(isExpanded: $expanded) {
                Text(text).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            } label: {
                Label("Thinking", systemImage: "brain").font(.caption).foregroundStyle(.secondary)
            }
        case .toolUse(_, let name, let input):
            DisclosureGroup(isExpanded: $expanded) {
                Text(input).font(.caption.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.4)))
            } label: {
                Label("Tool · \(name)", systemImage: "wrench.and.screwdriver")
                    .font(.caption.bold()).foregroundStyle(.orange)
            }
        case .toolResult(_, let text, let isError):
            DisclosureGroup {
                Text(text).font(.caption.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.4)))
            } label: {
                Label(isError ? "Result (error)" : "Result", systemImage: isError ? "xmark.octagon" : "checkmark.circle")
                    .font(.caption).foregroundStyle(isError ? .red : .secondary)
            }
        }
    }
}
