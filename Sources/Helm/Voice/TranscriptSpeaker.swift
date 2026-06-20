// Sources/Helm/Voice/TranscriptSpeaker.swift
import Foundation
import HelmCore

/// Watches a transcript .jsonl and speaks each new assistant message's text.
final class TranscriptSpeaker {
    private let synthesizer: Synthesizing
    private var timer: Timer?
    private var path: String?
    private var lastLineCount = 0
    private(set) var lastSpoken: String?

    init(synthesizer: Synthesizing) { self.synthesizer = synthesizer }

    /// Start speaking new assistant lines from `transcriptPath` (skips existing).
    @MainActor func start(transcriptPath: String) {
        stop()
        path = transcriptPath
        lastLineCount = currentLines().count   // don't replay history
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    @MainActor func stop() { timer?.invalidate(); timer = nil; path = nil }

    @MainActor func repeatLast() {
        if let lastSpoken { Task { await synthesizer.speak(lastSpoken) } }
    }

    private func currentLines() -> [String] {
        guard let path, let content = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return content.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    }

    private func tick() {
        let lines = currentLines()
        guard lines.count > lastLineCount else { return }
        let newLines = lines[lastLineCount...]
        lastLineCount = lines.count
        for line in newLines {
            if let text = SpeakableText.fromAssistantJSONLine(line) {
                lastSpoken = text
                Task { await synthesizer.speak(text) }
            }
        }
    }
}
