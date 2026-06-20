// Sources/HelmCore/Models/VoiceIntent.swift
import Foundation

/// What a spoken utterance resolves to.
public enum VoiceIntent: Equatable, Sendable {
    case app(AppCommand)        // workspace / navigation command
    case prompt(String)         // dictated text for the active Claude session
    case answer(PromptAnswer)   // answer to a Claude interactive prompt
    case none                   // nothing actionable
}

/// App/navigation commands the voice layer can execute against `AppState`.
public enum AppCommand: Equatable, Sendable {
    case newSpace(name: String)
    case addProject(path: String)
    case openProject(name: String)
    case openSpace(name: String)
    case openDashboard
    case openOscar
    case startSession
    case stopReading
    case repeatLast
}

/// An answer to a Claude interactive prompt.
public enum PromptAnswer: Equatable, Sendable {
    case yes
    case no
    case option(Int)   // 1-based
    case cancel
    case up
    case down
    case confirm       // bare Enter
}
