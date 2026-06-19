import XCTest
@testable import HelmCore

final class UsageServiceTests: XCTestCase {
    func testStripANSIRemovesColorCodes() {
        let input = "\u{1B}[1mCurrent session:\u{1B}[0m 44% used"
        XCTAssertEqual(UsageService.stripANSI(input), "Current session: 44% used")
    }

    func testStripANSIRemovesCursorAndOSC() {
        let input = "\u{1B}[2J\u{1B}[H\u{1B}]0;title\u{07}hello"
        XCTAssertEqual(UsageService.stripANSI(input), "hello")
    }

    func testStripANSILeavesPlainTextUntouched() {
        let input = "Current week (all models): 43% used"
        XCTAssertEqual(UsageService.stripANSI(input), input)
    }
}
