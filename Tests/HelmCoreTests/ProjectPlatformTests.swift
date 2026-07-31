import XCTest
@testable import HelmCore

final class ProjectPlatformTests: XCTestCase {
    func testDisplayNameAndSymbol() {
        XCTAssertEqual(ProjectPlatform.android.displayName, "Android")
        XCTAssertEqual(ProjectPlatform.android.symbolName, "candybarphone")
        XCTAssertEqual(ProjectPlatform.ios.displayName, "iOS")
        XCTAssertEqual(ProjectPlatform.ios.symbolName, "apple.logo")
    }

    /// Simulates a `workspace.json` written before this feature existed: the two new keys
    /// are simply absent. Decoding must succeed with both fields `nil`, not throw.
    func testProjectDecodesWithoutPlatformKeys() throws {
        let json = """
        {
            "id": "00000000-0000-0000-0000-000000000001",
            "name": "Proj",
            "path": "/tmp/proj",
            "addedAt": "2026-01-01T00:00:00Z"
        }
        """.data(using: .utf8)!
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let project = try decoder.decode(Project.self, from: json)
        XCTAssertNil(project.detectedPlatforms)
        XCTAssertNil(project.platformDetectedAt)
    }

    func testProjectRoundTripsPlatforms() throws {
        var project = Project(name: "Proj", path: "/tmp/proj")
        project.detectedPlatforms = [.android, .ios]
        project.platformDetectedAt = Date(timeIntervalSince1970: 0)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let data = try encoder.encode(project)
        let decoded = try decoder.decode(Project.self, from: data)
        XCTAssertEqual(decoded.detectedPlatforms, [.android, .ios])
        XCTAssertNotNil(decoded.platformDetectedAt)
    }
}
