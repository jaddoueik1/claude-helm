// Sources/HelmCore/Services/AnswerKeys.swift
import Foundation

/// Maps a spoken answer to the key bytes to send to Claude's PTY, given the
/// detected prompt. Returns nil if the answer can't be applied (e.g. out of range).
public enum AnswerKeys {
    public static func sequence(for answer: PromptAnswer, in state: ClaudePromptState) -> String? {
        switch answer {
        case .up: return "\u{1b}[A"
        case .down: return "\u{1b}[B"
        case .cancel: return "\u{1b}"
        case .confirm: return "\r"
        case .option(let n):
            guard state.kind == .numberedChoice, n >= 1, n <= state.optionCount else { return nil }
            return "\(n)\r"
        case .yes:
            switch state.kind {
            case .numberedChoice: return "1\r"          // option 1 is conventionally "Yes"
            case .confirm: return "\r"
            }
        case .no:
            switch state.kind {
            case .numberedChoice:
                guard state.optionCount >= 1 else { return nil }
                return "\(state.optionCount)\r"          // last option is conventionally "No/exit"
            case .confirm: return "\u{1b}"
            }
        }
    }
}
