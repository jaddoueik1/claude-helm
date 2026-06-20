// Sources/HelmCore/Models/ClaudePromptState.swift
import Foundation

public struct ClaudePromptState: Equatable, Sendable {
    public enum Kind: Sendable { case numberedChoice; case confirm }
    public var kind: Kind
    public var optionCount: Int
    public init(kind: Kind, optionCount: Int) {
        self.kind = kind; self.optionCount = optionCount
    }
}
