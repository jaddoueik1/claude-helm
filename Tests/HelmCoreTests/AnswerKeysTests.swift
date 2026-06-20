// Tests/HelmCoreTests/AnswerKeysTests.swift
import XCTest
@testable import HelmCore

final class AnswerKeysTests: XCTestCase {
    let menu3 = ClaudePromptState(kind: .numberedChoice, optionCount: 3)

    func testYesSelectsFirst() {
        XCTAssertEqual(AnswerKeys.sequence(for: .yes, in: menu3), "1\r")
    }
    func testNoSelectsLast() {
        XCTAssertEqual(AnswerKeys.sequence(for: .no, in: menu3), "3\r")
    }
    func testOption() {
        XCTAssertEqual(AnswerKeys.sequence(for: .option(2), in: menu3), "2\r")
        XCTAssertNil(AnswerKeys.sequence(for: .option(9), in: menu3)) // out of range
    }
    func testConfirmAndCancel() {
        XCTAssertEqual(AnswerKeys.sequence(for: .confirm, in: menu3), "\r")
        XCTAssertEqual(AnswerKeys.sequence(for: .cancel, in: menu3), "\u{1b}")
        XCTAssertEqual(AnswerKeys.sequence(for: .up, in: menu3), "\u{1b}[A")
        XCTAssertEqual(AnswerKeys.sequence(for: .down, in: menu3), "\u{1b}[B")
    }
    func testConfirmStateYesIsEnter() {
        let confirm = ClaudePromptState(kind: .confirm, optionCount: 0)
        XCTAssertEqual(AnswerKeys.sequence(for: .yes, in: confirm), "\r")
        XCTAssertEqual(AnswerKeys.sequence(for: .no, in: confirm), "\u{1b}")
    }
}
