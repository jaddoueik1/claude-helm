// Sources/Helm/Voice/WakeWordDetector.swift
import Foundation

/// Rolling wake-word spotter using the tiny whisper model on short voiced windows.
final class WakeWordDetector {
    private let transcriber: Transcribing
    private let sampleRate = 16000
    private var window: [Int16] = []
    private let lock = NSLock()
    private var checking = false
    var onWake: (() -> Void)?
    private let voiceThreshold: Float = 500

    init(transcriber: Transcribing) { self.transcriber = transcriber }

    /// Feed frames from AudioCapture. Keeps ~1.5s of recent audio; when a voiced
    /// window fills, checks it for the wake phrase.
    func feed(_ samples: [Int16], rms: Float) {
        lock.lock()
        window.append(contentsOf: samples)
        let maxLen = sampleRate * 2
        if window.count > maxLen { window.removeFirst(window.count - maxLen) }
        let ready = window.count >= sampleRate * 1 && rms < voiceThreshold && !checking
        let snapshot = ready ? window : []
        if ready { checking = true; window.removeAll() }
        lock.unlock()
        guard ready else { return }

        Task.detached { [weak self] in
            guard let self else { return }
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("helm-wake-\(UUID().uuidString).wav")
            WavFile.write(samples: snapshot, sampleRate: self.sampleRate, to: url)
            let text = await self.transcriber.transcribe(wavPath: url.path).lowercased()
            try? FileManager.default.removeItem(at: url)
            self.lock.lock(); self.checking = false; self.lock.unlock()
            if Self.isWake(text) { await MainActor.run { self.onWake?() } }
        }
    }

    static func isWake(_ text: String) -> Bool {
        let t = text.replacingOccurrences(of: ",", with: " ")
        return t.contains("hey helm") || t.contains("ok helm")
            || t.contains("hey helmet") || t.contains("a helm")
            || (t.contains("helm") && t.split(separator: " ").count <= 3)
    }
}
