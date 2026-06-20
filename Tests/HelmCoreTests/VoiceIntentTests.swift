// Tests/HelmCoreTests/VoiceIntentTests.swift
import XCTest
@testable import HelmCore

final class VoiceIntentTests: XCTestCase {
    func testEquatableCases() {
        XCTAssertEqual(VoiceIntent.app(.openDashboard), .app(.openDashboard))
        XCTAssertEqual(VoiceIntent.prompt("hi"), .prompt("hi"))
        XCTAssertEqual(VoiceIntent.answer(.option(2)), .answer(.option(2)))
        XCTAssertNotEqual(VoiceIntent.answer(.yes), .answer(.no))
    }
}
