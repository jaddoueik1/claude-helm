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

    func testDetectVitenWithANSIColorCodes() {
        let line = "\u{1B}[32m  ➜  \u{1B}[1mLocal\u{1B}[0m:   \u{1B}[36mhttp://localhost:5173/\u{1B}[0m"
        XCTAssertEqual(LinkClassifier.detectServerURLs(in: line).map(\.absoluteString),
                       ["http://localhost:5173/"])
    }

    func testDetectVariousHosts() {
        XCTAssertEqual(LinkClassifier.detectServerURLs(in: "  - Local:  http://localhost:3000").map(\.absoluteString),
                       ["http://localhost:3000"])
        XCTAssertEqual(LinkClassifier.detectServerURLs(in: "Network: http://127.0.0.1:8080/app").map(\.absoluteString),
                       ["http://127.0.0.1:8080/app"])
        XCTAssertEqual(LinkClassifier.detectServerURLs(in: "listening http://0.0.0.0:3000").map(\.absoluteString),
                       ["http://0.0.0.0:3000"])
        XCTAssertEqual(LinkClassifier.detectServerURLs(in: "serving http://[::1]:4000").map(\.absoluteString),
                       ["http://[::1]:4000"])
    }

    func testDetectTrimsTrailingPunctuation() {
        XCTAssertEqual(LinkClassifier.detectServerURLs(in: "Open http://localhost:9000.").map(\.absoluteString),
                       ["http://localhost:9000"])
    }

    func testDetectIgnoresNonLocalAndPortless() {
        XCTAssertTrue(LinkClassifier.detectServerURLs(in: "Listening on localhost").isEmpty)
        XCTAssertTrue(LinkClassifier.detectServerURLs(in: "See https://github.com/vitejs/vite").isEmpty)
        XCTAssertTrue(LinkClassifier.detectServerURLs(in: "restarting localhost dev").isEmpty)
    }
}
