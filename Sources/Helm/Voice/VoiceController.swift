// Sources/Helm/Voice/VoiceController.swift
import Foundation
import Observation
import AppKit
import AVFoundation
import HelmCore

/// The voice-control pipeline: wake-word spotting → STT → intent parsing →
/// routing into `AppState` (navigation / dictation / prompt answers), plus
/// transcript-driven read-aloud with barge-in. `@MainActor`-isolated so all
/// routing into `AppState` is safe.
@MainActor
@Observable
final class VoiceController {
    enum State: String { case off, starting, idle, listening, transcribing, working, speaking }
    private(set) var state: State = .off
    private(set) var lastHeard: String = ""
    private(set) var statusMessage: String = ""
    private(set) var ollamaAvailable = false
    /// Live input level (RMS) for the Settings mic meter — moves when the mic hears you.
    private(set) var micLevel: Float = 0
    /// What the wake detector last transcribed (diagnostic: shows if it hears "hey helm").
    private(set) var lastWakeHeard: String = ""

    private weak var app: AppState?
    private let capture = AudioCapture()
    private var wake: WakeWordDetector?
    private var transcriber: Transcribing?
    private var intent: IntentParsing?
    private var synth: (Synthesizing)?
    private var speaker: TranscriptSpeaker?
    private var levelTimer: Timer?

    init(app: AppState) { self.app = app }

    /// Wires up models and starts listening. Safe to call when already on.
    func enable() {
        guard state == .off else { return }
        guard let whisper = VoiceModels.whisperCLI,
              let model = VoiceModels.whisperModel else {
            statusMessage = "Install whisper.cpp + the large-v3-turbo model (see Settings)."
            return
        }
        let big = WhisperTranscriber(cliPath: whisper, modelPath: model)
        let tiny = VoiceModels.whisperTinyModel.map { WhisperTranscriber(cliPath: whisper, modelPath: $0) } ?? big
        transcriber = big
        // Start in grammar mode so `intent` is never nil; the Ollama probe below
        // upgrades it asynchronously without blocking the main thread.
        intent = OllamaIntentParser(useOllama: false)
        let s = PiperSynthesizer(piperPath: VoiceModels.piperCLI, voicePath: VoiceModels.piperVoice)
        synth = s
        speaker = TranscriptSpeaker(synthesizer: s)

        let wake = WakeWordDetector(transcriber: tiny)
        wake.onWake = { [weak self] in Task { await self?.onWake() } }
        wake.onHeard = { [weak self] heard in self?.lastWakeHeard = heard }   // called on MainActor
        self.wake = wake

        // Request microphone access (fires the system prompt on first use), then
        // start capturing. Without this the engine can silently get no audio.
        state = .starting
        statusMessage = "Requesting microphone access…"
        Task {
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            guard granted else {
                self.state = .off
                self.statusMessage = "Microphone access is off. Enable Helm in System Settings → Privacy & Security → Microphone, then toggle this back on."
                return
            }
            do {
                // The tap closure feeds `recordUtterance` only; it must not read
                // any actor-isolated state on the audio thread.
                try self.capture.start { _, _ in }
                self.installWakeSink()        // route wake frames via the lock-safe sink
                self.startLevelMeter()
                self.state = .idle
                self.statusMessage = "Listening — say 'Hey Helm'."
                self.startSpeakingActiveTranscript()
                self.ollamaAvailable = await VoiceModels.ollamaReachable()
                self.intent = OllamaIntentParser(useOllama: self.ollamaAvailable)
                if !self.ollamaAvailable {
                    self.statusMessage = "Listening (grammar mode) — say 'Hey Helm'."
                }
            } catch {
                self.state = .off
                self.statusMessage = "Mic unavailable: \(error.localizedDescription)"
            }
        }
    }

    /// Polls the capture level so the Settings meter shows live mic activity.
    private func startLevelMeter() {
        levelTimer?.invalidate()
        levelTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.micLevel = self.capture.currentLevel()
        }
    }

    /// Routes wake-word frames to the (lock-safe) `WakeWordDetector` via the
    /// audio-capture sink, without capturing `self` or any actor state.
    private func installWakeSink() {
        let wake = self.wake
        capture.setWakeSink { [weak wake] samples, rms in wake?.feed(samples, rms: rms) }
    }

    func disable() {
        levelTimer?.invalidate(); levelTimer = nil
        capture.setWakeSink(nil)
        capture.stop(); synth?.cancel(); speaker?.stop()
        state = .off; statusMessage = ""; micLevel = 0
    }

    /// Call when the active session changes so read-aloud follows it.
    func startSpeakingActiveTranscript() {
        if let path = app?.activeTranscriptPath() { speaker?.start(transcriptPath: path) }
    }

    /// Maximum back-and-forth turns in one wake-triggered conversation.
    private let maxConversationTurns = 6

    /// Manually start a conversation (push-to-talk) — same as the wake word but
    /// triggered by a button/menu, so it's reliable regardless of wake detection.
    func startConversation() { Task { await runConversation() } }

    private func onWake() async { await runConversation() }

    /// Chime, then run a keep-listening conversation. After the first turn no wake
    /// word is needed — Helm keeps the mic open until the user stops following up
    /// (or the turn cap is hit).
    private func runConversation() async {
        guard state == .idle else { return }
        NSSound(named: "Pop")?.play()    // audible "I'm listening"
        // Wake detection is OFF for the whole conversation so the loop doesn't
        // re-trigger itself; re-installed once on exit.
        capture.setWakeSink(nil)

        var firstTurn = true
        for _ in 0..<maxConversationTurns {
            synth?.cancel()              // stop any prior speech / barge-in
            state = .listening
            let samples = await capture.recordUtterance(initialSilenceTimeout: firstTurn ? 8.0 : 6.0)
            // Too short to be speech → no follow-up; end the conversation.
            if samples.count < 16000 / 2 { break }

            state = .transcribing
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("helm-utt-\(UUID().uuidString).wav")
            WavFile.write(samples: samples, sampleRate: 16000, to: url)
            let text = await (transcriber?.transcribe(wavPath: url.path) ?? "")
            try? FileManager.default.removeItem(at: url)
            lastHeard = text
            if text.isEmpty { break }

            state = .working
            let voiceIntent = await (intent?.parse(text) ?? IntentGrammar.parse(text))
            let (ok, detail) = route(voiceIntent)

            // Speak the acknowledgment and WAIT for it to finish, so the mic on
            // the next turn doesn't capture Helm's own voice.
            let ack = VoiceAck.confirm(voiceIntent, ok: ok, detail: detail)
            if !ack.isEmpty {
                state = .speaking
                await synth?.speak(ack)
            }
            firstTurn = false
        }

        state = .idle
        installWakeSink()                // resume wake detection
    }

    /// Executes `intent`, returning whether it succeeded and an optional detail
    /// message (used by `VoiceAck` for some failures).
    @discardableResult
    private func route(_ intent: VoiceIntent) -> (ok: Bool, detail: String) {
        guard let app else { return (false, "") }
        switch intent {
        case .none:
            return (false, "")
        case .app(let cmd):
            return runApp(cmd, app: app)
        case .prompt(let text):
            if let io = app.activeSessionIO() { io.writeRemote(text + "\r"); return (true, "") }
            return (false, "")
        case .answer(let answer):
            let output = app.activeRecentOutput()
            if let st = PromptStateDetector.detect(output),
               let seq = AnswerKeys.sequence(for: answer, in: st),
               let io = app.activeSessionIO() {
                io.writeRemote(seq)
                return (true, "")
            }
            return (false, "")
        }
    }

    private func runApp(_ cmd: AppCommand, app: AppState) -> (ok: Bool, detail: String) {
        switch cmd {
        case .newSpace(let name):
            return (app.remoteCreateSpace(name: name, symbol: nil), "")
        case .addProject(let path):
            // Add to the currently selected space if any; report otherwise.
            guard let spaceID = app.selectedSpaceID() else { return (false, "Open a space first.") }
            let added = app.remoteAddProject(spaceID: spaceID, path: path, name: nil)
            return (added, added ? "" : "I couldn't find that folder.")
        case .openProject(let name):
            if let p = app.findProject(named: name) {
                app.select(project: p); startSpeakingActiveTranscript(); return (true, "")
            }
            return (false, "")
        case .openSpace(let name):
            if let id = app.findSpaceID(named: name) { app.selection = .space(id); return (true, "") }
            return (false, "")
        case .openDashboard:
            app.selection = .dashboard; return (true, "")
        case .openOscar:
            app.selectAssistant(); startSpeakingActiveTranscript(); return (true, "")
        case .startSession:
            if let p = app.selectedProject {
                app.startNewSession(project: p); startSpeakingActiveTranscript(); return (true, "")
            }
            return (false, "")
        case .stopReading:
            synth?.cancel(); return (true, "")
        case .repeatLast:
            speaker?.repeatLast(); return (true, "")
        }
    }
}
