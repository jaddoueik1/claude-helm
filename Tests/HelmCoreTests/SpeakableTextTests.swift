// Tests/HelmCoreTests/SpeakableTextTests.swift
import XCTest
@testable import HelmCore

final class SpeakableTextTests: XCTestCase {
    func testExtractsTextSkipsThinkingAndTool() {
        let line = #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"thinking","thinking":"hmm"},{"type":"text","text":"I'll add validation."},{"type":"tool_use","name":"Edit","input":{}}]}}"#
        XCTAssertEqual(SpeakableText.fromAssistantJSONLine(line), "I'll add validation.")
    }
    func testStripsFencedCode() {
        let line = #"{"type":"assistant","message":{"content":[{"type":"text","text":"Here:\n```swift\nlet x = 1\n```\nDone."}]}}"#
        XCTAssertEqual(SpeakableText.fromAssistantJSONLine(line), "Here: (code block) Done.")
    }
    func testNonAssistantReturnsNil() {
        XCTAssertNil(SpeakableText.fromAssistantJSONLine(#"{"type":"user","message":{"content":"hi"}}"#))
    }
    func testEmptyTextReturnsNil() {
        let line = #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash"}]}}"#
        XCTAssertNil(SpeakableText.fromAssistantJSONLine(line))
    }
}
