// Tests/HelmCoreTests/PromptStateDetectorTests.swift
import XCTest
@testable import HelmCore

final class PromptStateDetectorTests: XCTestCase {
    func testNumberedMenu() {
        let out = """
        Do you want to proceed?
        ❯ 1. Yes
          2. Yes, and don't ask again
          3. No
        """
        let s = PromptStateDetector.detect(out)
        XCTAssertEqual(s?.kind, .numberedChoice)
        XCTAssertEqual(s?.optionCount, 3)
    }
    func testConfirmCancel() {
        let out = "Quick safety check: trust this folder?\n  1. Yes, I trust this folder\n  2. No, exit\nEnter to confirm · Esc to cancel"
        let s = PromptStateDetector.detect(out)
        XCTAssertEqual(s?.kind, .numberedChoice)
        XCTAssertEqual(s?.optionCount, 2)
    }
    func testNoPrompt() {
        XCTAssertNil(PromptStateDetector.detect("Done. Added the validation check.\n"))
    }
}
