import SwiftUI
import HelmCore

/// Shows `/usage` (from `claude -p "/usage"`) rendered as gauges + sections.
/// Falls back to raw monospaced text if the output can't be parsed.
struct UsageView: View {
    @Environment(AppState.self) private var app
    let project: Project

    @State private var report: UsageReport?
    @State private var loading = false
    @State private var loadedOnce = false
    @State private var lastUpdated: Date?

    var body: some View {
        Group {
            if app.claudePath == nil {
                ContentUnavailableView("`claude` not found", systemImage: "exclamationmark.triangle",
                                       description: Text("Set the claude path in Settings."))
            } else if !loadedOnce && loading {
                ProgressView("Loading /usage…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let report, report.hasStructure {
                prettyReport(report)
            } else if let report {
                rawText(report.raw)
            } else {
                ContentUnavailableView("No usage", systemImage: "gauge.with.dots.needle.bottom.50percent",
                                       description: Text("Couldn't read /usage. Try refreshing."))
            }
        }
        .overlay(alignment: .topTrailing) { toolbar }
        .task(id: project.id) { await autoRefreshLoop() }
    }

    // MARK: - Pretty rendering

    private func prettyReport(_ report: UsageReport) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let headline = report.headline {
                    Text(headline).font(.caption).foregroundStyle(.secondary)
                }

                ForEach(report.limits) { limit in
                    LimitGauge(limit: limit)
                }

                if !report.sections.isEmpty {
                    Text("What's contributing")
                        .font(.subheadline.bold())
                        .padding(.top, 4)
                    if let note = report.note {
                        Text(note).font(.caption2).foregroundStyle(.secondary)
                    }
                    ForEach(report.sections) { section in
                        SectionCard(section: section)
                    }
                }
            }
            .padding(14)
        }
    }

    private func rawText(_ text: String) -> some View {
        ScrollView {
            Text(text)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
        }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            if let lastUpdated {
                Text(lastUpdated, style: .relative).font(.caption2).foregroundStyle(.secondary)
            }
            Button {
                Task { await refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .disabled(loading || app.claudePath == nil)
            .help("Refresh /usage")
        }
        .padding(8)
    }

    // MARK: - Fetch

    private func autoRefreshLoop() async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(nanoseconds: 60_000_000_000)
        }
    }

    private func refresh() async {
        guard let claude = app.claudePath, !loading else { return }
        loading = true
        defer { loading = false }
        let env = app.sessions.environment.environment
        let cwd = FileManager.default.fileExists(atPath: project.path) ? project.path : NSHomeDirectory()
        let result = await UsageService.fetchUsage(claudePath: claude, environment: env, cwd: cwd)
        if Task.isCancelled { return }
        if !result.text.isEmpty {
            report = UsageReport.parse(result.text)
            lastUpdated = Date()
        }
        loadedOnce = true
    }
}

private struct LimitGauge: View {
    let limit: UsageLimit

    private var color: Color {
        switch limit.percent {
        case 90...: return .red
        case 70..<90: return .orange
        default: return .accentColor
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(limit.label).font(.subheadline.weight(.medium))
                Spacer()
                Text("\(limit.percent)%")
                    .font(.subheadline.monospacedDigit().bold())
                    .foregroundStyle(color)
            }
            ProgressView(value: Double(min(max(limit.percent, 0), 100)) / 100)
                .tint(color)
            if let resets = limit.resets {
                Text("resets \(resets)").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.stroke))
    }
}

private struct SectionCard: View {
    let section: UsageSection

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(section.title).font(.headline)
                if let subtitle = section.subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }
            ForEach(Array(section.items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .top, spacing: 6) {
                    Text("•").foregroundStyle(.secondary)
                    Text(item).font(.caption).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Theme.surfaceHover))
    }
}
