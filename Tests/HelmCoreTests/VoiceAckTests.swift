// Tests/HelmCoreTests/VoiceAckTests.swift
import XCTest
@testable import HelmCore

final class VoiceAckTests: XCTestCase {
    func testOpenDashboard() {
        XCTAssertEqual(VoiceAck.confirm(.app(.openDashboard), ok: true), "Here's the dashboard.")
    }

    func testOpenProjectOk() {
        XCTAssertEqual(VoiceAck.confirm(.app(.openProject(name: "Helm")), ok: true), "Opening Helm.")
    }

    func testOpenProjectFail() {
        XCTAssertEqual(VoiceAck.confirm(.app(.openProject(name: "Helm")), ok: false),
                       "I couldn't find a project called Helm.")
    }

    func testNewSpaceOk() {
        XCTAssertEqual(VoiceAck.confirm(.app(.newSpace(name: "Work")), ok: true), "Created the space Work.")
    }

    func testPromptOk() {
        XCTAssertEqual(VoiceAck.confirm(.prompt("hi"), ok: true), "Sent.")
    }

    func testPromptFail() {
        XCTAssertEqual(VoiceAck.confirm(.prompt("hi"), ok: false),
                       "There's no active session. Say, chat with Oscar.")
    }

    func testAnswerFail() {
        XCTAssertEqual(VoiceAck.confirm(.answer(.yes), ok: false),
                       "I don't see a question to answer right now.")
    }

    func testNone() {
        XCTAssertEqual(VoiceAck.confirm(.none, ok: false), "Sorry, I didn't catch that.")
    }

    func testRepeatLastReturnsEmpty() {
        XCTAssertEqual(VoiceAck.confirm(.app(.repeatLast), ok: true), "")
    }
}
