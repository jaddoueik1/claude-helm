// Sources/Helm/Voice/WakeWordDetector.swift
import Foundation

/// Rolling wake-word spotter using the tiny whisper model on short voiced windows.
final class WakeWordDetector {
    private let transcriber: Transcribing
    private let sampleRate = 16000
    private var window: [Int16] = []
    private let lock = NSLock()
    private var checking = false
    private var hadVoice = false
    var onWake: (() -> Void)?
    /// Reports what each wake window transcribed to (for diagnostics in Settings).
    var onHeard: ((String) -> Void)?
    private let voiceThreshold: Float = 500

    init(transcriber: Transcribing) { self.transcriber = transcriber }

    /// Feed frames from AudioCapture. Buffers ~2s; whenever ≥1.5s of audio that
    /// contained speech has accumulated, transcribes it and checks for the phrase.
    /// (Triggering on "window-had-voice" rather than a precise silence moment is
    /// far more reliable across noise levels.)
    func feed(_ samples: [Int16], rms: Float) {
        lock.lock()
        window.append(contentsOf: samples)
        if rms > voiceThreshold { hadVoice = true }
        let maxLen = sampleRate * 2
        if window.count > maxLen { window.removeFirst(window.count - maxLen) }
        let ready = window.count >= sampleRate * 3 / 2 && hadVoice && !checking
        let snapshot = ready ? window : []
        // Keep the last ~0.5s as overlap so a phrase straddling the window
        // boundary ("hey…helm") is still captured whole next time.
        if ready { checking = true; window = Array(window.suffix(sampleRate / 2)); hadVoice = false }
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
            let matched = Self.isWake(text)
            await MainActor.run {
                self.onHeard?(text.isEmpty ? "(silence)" : text)
                if matched { self.onWake?() }
            }
        }
    }

    static func isWake(_ text: String) -> Bool {
        let t = text.replacingOccurrences(of: ",", with: " ")
        return t.contains("hey helm") || t.contains("ok helm")
            || t.contains("hey helmet") || t.contains("a helm")
            || (t.contains("helm") && t.split(separator: " ").count <= 3)
    }
}
