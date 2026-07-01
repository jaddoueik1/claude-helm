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

    func testNormalizeFullURLPassesThrough() {
        XCTAssertEqual(LinkClassifier.normalizeAddressBarInput("https://react.dev/learn")?.absoluteString,
                       "https://react.dev/learn")
    }

    func testNormalizeLocalHostGetsHTTP() {
        XCTAssertEqual(LinkClassifier.normalizeAddressBarInput("localhost:3000")?.absoluteString,
                       "http://localhost:3000")
        XCTAssertEqual(LinkClassifier.normalizeAddressBarInput("127.0.0.1:8080")?.absoluteString,
                       "http://127.0.0.1:8080")
    }

    func testNormalizeDomainGetsHTTPS() {
        XCTAssertEqual(LinkClassifier.normalizeAddressBarInput("example.com")?.absoluteString,
                       "https://example.com")
    }

    func testNormalizeJunkReturnsNil() {
        XCTAssertNil(LinkClassifier.normalizeAddressBarInput(""))
        XCTAssertNil(LinkClassifier.normalizeAddressBarInput("hello world"))
        XCTAssertNil(LinkClassifier.normalizeAddressBarInput("justtext"))
    }
}
