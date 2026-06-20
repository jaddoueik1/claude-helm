// Sources/Helm/Voice/AudioCapture.swift
import Foundation
import AVFoundation

/// Mic capture at 16 kHz mono. Provides (a) a callback of recent RMS+samples for
/// the wake detector and (b) `recordUtterance()` that returns samples once the
/// speaker goes quiet.
final class AudioCapture {
    private let engine = AVAudioEngine()
    private let targetRate: Double = 16000
    private var converter: AVAudioConverter?
    private var onFrames: (([Int16], Float) -> Void)?

    private let lock = NSLock()
    /// Thread-safe sink for wake-word frames, swapped under `lock`. Lets the
    /// real-time audio thread feed the wake detector without touching any
    /// actor-isolated state on `VoiceController`.
    private var wakeSink: (([Int16], Float) -> Void)?
    private var recording = false
    private var recorded: [Int16] = []
    private var silenceFrames = 0
    private var voicedFrames = 0
    private var initialSilenceTimeout: Double = 8.0
    private var utteranceCont: CheckedContinuation<[Int16], Never>?
    /// Most recent input RMS (for the Settings mic-level meter / diagnostics).
    private var _level: Float = 0

    /// Thread-safe current input level (RMS of the last buffer). 0 = silence/no mic.
    func currentLevel() -> Float { lock.lock(); defer { lock.unlock() }; return _level }

    /// dBFS-ish energy threshold (RMS of Int16). Tunable.
    private let voiceThreshold: Float = 500
    private let silenceTimeoutFrames = 18   // ~ (frames * bufferDur) of silence to end
    private let maxUtteranceFrames = 600

    func start(onFrames: @escaping ([Int16], Float) -> Void) throws {
        self.onFrames = onFrames
        let input = engine.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        let outFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: targetRate,
                                      channels: 1, interleaved: true)!
        converter = AVAudioConverter(from: inFormat, to: outFormat)
        input.installTap(onBus: 0, bufferSize: 1024, format: inFormat) { [weak self] buffer, _ in
            self?.handle(buffer, outFormat: outFormat)
        }
        try engine.start()
    }

    /// Sets the thread-safe wake-word sink under `lock`. Pass `nil` to stop
    /// feeding the wake detector (e.g. during an utterance or on disable).
    func setWakeSink(_ sink: (([Int16], Float) -> Void)?) {
        lock.lock(); wakeSink = sink; lock.unlock()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        lock.lock()
        let cont = utteranceCont; utteranceCont = nil; recording = false
        lock.unlock()
        cont?.resume(returning: [])
    }

    /// Records until silence; returns the captured 16 kHz samples.
    ///
    /// `initialSilenceTimeout` ends the recording (returning `[]`) if no voiced
    /// frame arrives within that many seconds — so a conversational follow-up
    /// loop stops when the user doesn't speak. Once speech starts, the existing
    /// trailing-silence behavior takes over.
    func recordUtterance(initialSilenceTimeout: Double = 8.0) async -> [Int16] {
        await withCheckedContinuation { cont in
            lock.lock()
            // Guard against a double-call orphaning the prior continuation.
            if recording || utteranceCont != nil {
                lock.unlock()
                cont.resume(returning: [])
                return
            }
            recorded.removeAll(); silenceFrames = 0; voicedFrames = 0
            self.initialSilenceTimeout = initialSilenceTimeout
            recording = true; utteranceCont = cont
            lock.unlock()
        }
    }

    private func handle(_ buffer: AVAudioPCMBuffer, outFormat: AVAudioFormat) {
        guard let converter else { return }
        let cap = AVAudioFrameCount(outFormat.sampleRate * Double(buffer.frameLength) /
                                    buffer.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: cap) else { return }
        var err: NSError?
        converter.convert(to: out, error: &err) { _, status in
            status.pointee = .haveData; return buffer
        }
        guard err == nil, let ch = out.int16ChannelData else { return }
        let n = Int(out.frameLength)
        var samples = [Int16](repeating: 0, count: n)
        for i in 0..<n { samples[i] = ch[0][i] }
        let rms = rms(samples)

        onFrames?(samples, rms)

        // Read the wake sink under the lock, then call it outside the lock so
        // the wake detector never runs while we hold `lock`.
        lock.lock(); let sink = wakeSink; _level = rms; lock.unlock()
        sink?(samples, rms)

        lock.lock()
        if recording {
            // Append every frame while recording (including pre-voice frames) so
            // `recorded.count` measures elapsed time even before the first word.
            recorded.append(contentsOf: samples)
            if rms > voiceThreshold { voicedFrames += 1; silenceFrames = 0 }
            else if voicedFrames > 0 { silenceFrames += 1 }
            // No-speech pre-roll timeout: no voiced frame within the window → end
            // the turn (caller treats the empty result as "no follow-up").
            let preRollTimedOut = voicedFrames == 0
                && recorded.count > Int(targetRate * initialSilenceTimeout)
            let done = (silenceFrames >= silenceTimeoutFrames && voicedFrames > 0)
                || preRollTimedOut
                || recorded.count > Int(targetRate) * 20   // 20s hard cap
            if done {
                recording = false
                // On a pure no-speech timeout, return nothing so callers see an
                // empty turn (rather than transcribing several seconds of noise).
                let result = preRollTimedOut ? [] : recorded
                let cont = utteranceCont; utteranceCont = nil
                lock.unlock()
                cont?.resume(returning: result)
                return
            }
        }
        lock.unlock()
        _ = maxUtteranceFrames
    }

    private func rms(_ s: [Int16]) -> Float {
        guard !s.isEmpty else { return 0 }
        var acc: Float = 0
        for v in s { let f = Float(v); acc += f * f }
        return (acc / Float(s.count)).squareRoot()
    }
}
