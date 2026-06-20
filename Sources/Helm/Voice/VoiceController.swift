// Sources/Helm/Voice/VoiceController.swift
import Foundation
import Observation
import HelmCore

/// The voice-control pipeline: wake-word spotting → STT → intent parsing →
/// routing into `AppState` (navigation / dictation / prompt answers), plus
/// transcript-driven read-aloud with barge-in. `@MainActor`-isolated so all
/// routing into `AppState` is safe.
@MainActor
@Observable
final class VoiceController {
    enum State: String { case off, idle, listening, transcribing, working, speaking }
    private(set) var state: State = .off
    private(set) var lastHeard: String = ""
    private(set) var statusMessage: String = ""

    private weak var app: AppState?
    private let capture = AudioCapture()
    private var wake: WakeWordDetector?
    private var transcriber: Transcribing?
    private var intent: IntentParsing?
    private var synth: (Synthesizing)?
    private var speaker: TranscriptSpeaker?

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
        intent = OllamaIntentParser(useOllama: VoiceModels.ollamaReachable)
        let s = PiperSynthesizer(piperPath: VoiceModels.piperCLI, voicePath: VoiceModels.piperVoice)
        synth = s
        speaker = TranscriptSpeaker(synthesizer: s)

        let wake = WakeWordDetector(transcriber: tiny)
        wake.onWake = { [weak self] in Task { await self?.onWake() } }
        self.wake = wake

        do {
            try capture.start { [weak self] samples, rms in
                guard let self else { return }
                if self.state == .idle { self.wake?.feed(samples, rms: rms) }
            }
            state = .idle
            statusMessage = VoiceModels.ollamaReachable ? "Listening — say 'Hey Helm'." :
                "Listening (grammar mode) — say 'Hey Helm'."
            startSpeakingActiveTranscript()
        } catch {
            statusMessage = "Mic unavailable: \(error.localizedDescription)"
        }
    }

    func disable() {
        capture.stop(); synth?.cancel(); speaker?.stop()
        state = .off; statusMessage = ""
    }

    /// Call when the active session changes so read-aloud follows it.
    func startSpeakingActiveTranscript() {
        if let path = app?.activeTranscriptPath() { speaker?.start(transcriptPath: path) }
    }

    private func onWake() async {
        guard state == .idle else { return }
        synth?.cancel()                 // barge-in
        state = .listening
        let samples = await capture.recordUtterance()
        state = .transcribing
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("helm-utt-\(UUID().uuidString).wav")
        WavFile.write(samples: samples, sampleRate: 16000, to: url)
        let text = await (transcriber?.transcribe(wavPath: url.path) ?? "")
        try? FileManager.default.removeItem(at: url)
        lastHeard = text
        guard !text.isEmpty else { state = .idle; return }
        state = .working
        let voiceIntent = await (intent?.parse(text) ?? IntentGrammar.parse(text))
        await route(voiceIntent)
        state = .idle
    }

    private func route(_ intent: VoiceIntent) async {
        guard let app else { return }
        switch intent {
        case .none:
            break
        case .app(let cmd):
            await runApp(cmd, app: app)
        case .prompt(let text):
            if let io = app.activeSessionIO() { io.writeRemote(text + "\r") }
            else { statusMessage = "No active session — say 'chat with Oscar'." }
        case .answer(let answer):
            let output = app.activeRecentOutput()
            if let st = PromptStateDetector.detect(output),
               let seq = AnswerKeys.sequence(for: answer, in: st),
               let io = app.activeSessionIO() {
                io.writeRemote(seq)
            } else {
                statusMessage = "I don't see a question to answer."
            }
        }
    }

    private func runApp(_ cmd: AppCommand, app: AppState) async {
        switch cmd {
        case .newSpace(let name):
            _ = app.remoteCreateSpace(name: name, symbol: nil)
        case .addProject(let path):
            // Add to the currently selected space if any; report otherwise.
            if let spaceID = app.selectedSpaceID() { _ = app.remoteAddProject(spaceID: spaceID, path: path, name: nil) }
            else { statusMessage = "Open a space first." }
        case .openProject(let name):
            if let p = app.findProject(named: name) { app.select(project: p); startSpeakingActiveTranscript() }
            else { statusMessage = "No project named \(name)." }
        case .openSpace(let name):
            if let id = app.findSpaceID(named: name) { app.selection = .space(id) }
            else { statusMessage = "No space named \(name)." }
        case .openDashboard:
            app.selection = .dashboard
        case .openOscar:
            app.selectAssistant(); startSpeakingActiveTranscript()
        case .startSession:
            if let p = app.selectedProject { app.startNewSession(project: p); startSpeakingActiveTranscript() }
            else { statusMessage = "Open a project first." }
        case .stopReading:
            synth?.cancel()
        case .repeatLast:
            speaker?.repeatLast()
        }
    }
}
