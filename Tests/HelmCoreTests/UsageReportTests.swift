import XCTest
@testable import HelmCore

final class UsageReportTests: XCTestCase {
    // Real `/usage` output captured from `claude -p "/usage"`.
    private let sample = """
    You are currently using your subscription to power your Claude Code usage

    Current session: 44% used · resets Jun 19 at 5:10am (Asia/Beirut)
    Current week (all models): 43% used · resets Jun 19 at 2pm (Asia/Beirut)
    Current week (Sonnet only): 2% used · resets Jun 19 at 2pm (Asia/Beirut)

    What's contributing to your limits usage?
    Approximate, based on local sessions on this machine — does not include other devices or claude.ai.

    Last 24h · 1030 requests · 9 sessions
      74% of your usage was at >150k context
      Top skills: /superpowers:brainstorming 4%, /run 1%

    Last 7d · 9590 requests · 63 sessions
      97% of your usage came from subagent-heavy sessions
    """

    func testParsesHeadline() {
        let r = UsageReport.parse(sample)
        XCTAssertEqual(r.headline, "You are currently using your subscription to power your Claude Code usage")
    }

    func testParsesLimits() {
        let r = UsageReport.parse(sample)
        XCTAssertEqual(r.limits.count, 3)
        XCTAssertEqual(r.limits[0].label, "Current session")
        XCTAssertEqual(r.limits[0].percent, 44)
        XCTAssertEqual(r.limits[0].resets, "Jun 19 at 5:10am (Asia/Beirut)")
        XCTAssertEqual(r.limits[1].label, "Current week (all models)")
        XCTAssertEqual(r.limits[1].percent, 43)
        XCTAssertEqual(r.limits[2].percent, 2)
    }

    func testParsesNote() {
        let r = UsageReport.parse(sample)
        XCTAssertNotNil(r.note)
        XCTAssertTrue(r.note?.hasPrefix("Approximate") ?? false)
    }

    func testParsesSections() {
        let r = UsageReport.parse(sample)
        XCTAssertEqual(r.sections.count, 2)
        XCTAssertEqual(r.sections[0].title, "Last 24h")
        XCTAssertEqual(r.sections[0].subtitle, "1030 requests · 9 sessions")
        XCTAssertEqual(r.sections[0].items.count, 2)
        XCTAssertEqual(r.sections[0].items[0], "74% of your usage was at >150k context")
        XCTAssertEqual(r.sections[1].title, "Last 7d")
    }

    func testHasStructure() {
        XCTAssertTrue(UsageReport.parse(sample).hasStructure)
        XCTAssertFalse(UsageReport.parse("some unexpected text").hasStructure)
    }
}
