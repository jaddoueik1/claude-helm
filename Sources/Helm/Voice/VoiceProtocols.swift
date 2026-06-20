// Sources/Helm/Voice/VoiceProtocols.swift
import Foundation
import HelmCore

/// Transcribes a WAV file (16 kHz mono) to text.
protocol Transcribing: Sendable {
    func transcribe(wavPath: String) async -> String
}

/// Speaks text; cancellable for barge-in.
protocol Synthesizing: AnyObject {
    func speak(_ text: String) async
    func cancel()
}

/// Resolves a recognized utterance into a VoiceIntent (LLM, falling back to grammar).
protocol IntentParsing: Sendable {
    func parse(_ utterance: String) async -> VoiceIntent
}
