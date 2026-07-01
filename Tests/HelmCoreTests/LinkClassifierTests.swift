import XCTest
@testable import HelmCore

final class LinkClassifierTests: XCTestCase {
    func testIsInAppEligibleAllowsHTTPAndHTTPS() {
        XCTAssertTrue(LinkClassifier.isInAppEligible(URL(string: "http://example.com")!))
        XCTAssertTrue(LinkClassifier.isInAppEligible(URL(string: "https://example.com")!))
    }

    func testIsInAppEligibleRejectsOtherSchemes() {
        XCTAssertFalse(LinkClassifier.isInAppEligible(URL(string: "mailto:a@b.com")!))
        XCTAssertFalse(LinkClassifier.isInAppEligible(URL(string: "file:///tmp/x")!))
        XCTAssertFalse(LinkClassifier.isInAppEligible(URL(string: "tel:123")!))
    }
}
