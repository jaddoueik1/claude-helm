// Sources/Helm/Voice/PiperSynthesizer.swift
import Foundation
import AVFoundation

/// Speaks text via Piper (subprocess → WAV) and AVAudioPlayer. `speak()` now
/// awaits until playback finishes (or `cancel()` interrupts). `cancel()` stops
/// playback immediately (barge-in). Falls back to AVSpeechSynthesizer if Piper
/// is unavailable.
final class PiperSynthesizer: NSObject, Synthesizing, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
    let piperPath: String?
    let voicePath: String?
    private var player: AVAudioPlayer?
    private let fallback = AVSpeechSynthesizer()

    /// Resumed when playback finishes or `cancel()` fires; niled before resuming
    /// to guard against a double-resume. Touched only under `lock`.
    private let lock = NSLock()
    private var playbackCont: CheckedContinuation<Void, Never>?

    init(piperPath: String?, voicePath: String?) {
        self.piperPath = piperPath; self.voicePath = voicePath
        super.init()
        fallback.delegate = self
    }

    func speak(_ text: String) async {
        guard let piperPath, let voicePath else { await speakFallback(text); return }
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
        guard ok, let data = try? Data(contentsOf: outURL) else { await speakFallback(text); return }
        try? FileManager.default.removeItem(at: outURL)

        // Await playback completion: the delegate (or cancel) resumes us once.
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            Task { @MainActor in
                let player = try? AVAudioPlayer(data: data)
                guard let player else {
                    // Couldn't decode — resume immediately so callers aren't stuck.
                    self.resumePlayback(with: cont)
                    return
                }
                player.delegate = self
                self.player = player
                self.lock.lock(); self.playbackCont = cont; self.lock.unlock()
                if !player.play() {
                    // play() failed — resume now (stored cont may already be set).
                    self.finishPlayback()
                }
            }
        }
    }

    func cancel() {
        Task { @MainActor in
            self.player?.stop(); self.player = nil
            if self.fallback.isSpeaking { self.fallback.stopSpeaking(at: .immediate) }
        }
        finishPlayback()
    }

    /// Resumes any pending playback continuation exactly once.
    private func finishPlayback() {
        lock.lock()
        let cont = playbackCont; playbackCont = nil
        lock.unlock()
        cont?.resume()
    }

    /// Stores then immediately resumes `cont` (used when there's nothing to wait
    /// on), respecting the double-resume guard.
    private func resumePlayback(with cont: CheckedContinuation<Void, Never>) {
        lock.lock(); playbackCont = cont; let c = playbackCont; playbackCont = nil; lock.unlock()
        c?.resume()
    }

    // MARK: - AVAudioPlayerDelegate

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        finishPlayback()
    }

    // MARK: - AVSpeechSynthesizerDelegate

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        finishPlayback()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        finishPlayback()
    }

    /// Speaks via AVSpeechSynthesizer and awaits `didFinish`/`didCancel`.
    private func speakFallback(_ text: String) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            Task { @MainActor in
                self.lock.lock(); self.playbackCont = cont; self.lock.unlock()
                let u = AVSpeechUtterance(string: text)
                self.fallback.speak(u)
            }
        }
    }
}
