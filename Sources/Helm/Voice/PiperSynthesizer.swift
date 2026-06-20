// Sources/Helm/Voice/PiperSynthesizer.swift
import Foundation
import AVFoundation

/// Speaks text via Piper (subprocess → WAV) and AVAudioPlayer. `cancel()` stops
/// playback immediately (barge-in). Falls back to AVSpeechSynthesizer if Piper
/// is unavailable.
final class PiperSynthesizer: NSObject, Synthesizing {
    let piperPath: String?
    let voicePath: String?
    private var player: AVAudioPlayer?
    private let fallback = AVSpeechSynthesizer()

    init(piperPath: String?, voicePath: String?) {
        self.piperPath = piperPath; self.voicePath = voicePath
    }

    func speak(_ text: String) async {
        guard let piperPath, let voicePath else { speakFallback(text); return }
        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("helm-tts-\(UUID().uuidString).wav")
        let ok: Bool = await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: piperPath)
                p.arguments = ["-m", voicePath, "-f", outURL.path]
                let stdin = Pipe(); p.standardInput = stdin
                p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
                do { try p.run() } catch { cont.resume(returning: false); return }
                stdin.fileHandleForWriting.write(Data(text.utf8))
                try? stdin.fileHandleForWriting.close()
                p.waitUntilExit()
                cont.resume(returning: p.terminationStatus == 0)
            }
        }
        guard ok, let data = try? Data(contentsOf: outURL) else { speakFallback(text); return }
        try? FileManager.default.removeItem(at: outURL)
        await MainActor.run {
            self.player = try? AVAudioPlayer(data: data)
            self.player?.play()
        }
    }

    func cancel() {
        player?.stop(); player = nil
        if fallback.isSpeaking { fallback.stopSpeaking(at: .immediate) }
    }

    private func speakFallback(_ text: String) {
        let u = AVSpeechUtterance(string: text)
        fallback.speak(u)
    }
}
