import XCTest
@testable import HelmCore

final class AndroidEmulatorServiceTests: XCTestCase {
    func testParseAVDListSplitsLines() {
        XCTAssertEqual(
            AndroidEmulatorService.parseAVDList("Pixel_7_API_34\nPixel_Tablet_API_33\n"),
            ["Pixel_7_API_34", "Pixel_Tablet_API_33"])
    }

    func testParseAVDListEmptyOutput() {
        XCTAssertEqual(AndroidEmulatorService.parseAVDList(""), [])
    }

    func testIsBootCompletedTrue() {
        XCTAssertTrue(AndroidEmulatorService.isBootCompleted("1\n"))
    }

    func testIsBootCompletedFalse() {
        XCTAssertFalse(AndroidEmulatorService.isBootCompleted(""))
        XCTAssertFalse(AndroidEmulatorService.isBootCompleted("0\n"))
    }

    func testParseScreenSize() {
        let size = AndroidEmulatorService.parseScreenSize("Physical size: 1080x2400\n")
        XCTAssertEqual(size?.width, 1080)
        XCTAssertEqual(size?.height, 2400)
    }

    func testParseScreenSizeMalformedReturnsNil() {
        XCTAssertNil(AndroidEmulatorService.parseScreenSize("garbage"))
    }

    func testTapArguments() {
        XCTAssertEqual(
            AndroidEmulatorService.tapArguments(x: 100, y: 200),
            ["shell", "input", "tap", "100", "200"])
    }

    func testSwipeArguments() {
        XCTAssertEqual(
            AndroidEmulatorService.swipeArguments(x1: 0, y1: 0, x2: 100, y2: 200),
            ["shell", "input", "swipe", "0", "0", "100", "200", "200"])
    }

    func testTextArgumentsEscapesSpaces() {
        XCTAssertEqual(
            AndroidEmulatorService.textArguments("hello world"),
            ["shell", "input", "text", "hello%sworld"])
    }

    func testDevicePointCenterMapsToDeviceCenter() {
        // Display exactly matches the image's aspect ratio, so there's no letterboxing.
        let point = AndroidEmulatorService.devicePoint(
            viewPoint: CGPoint(x: 50, y: 100), displaySize: CGSize(width: 100, height: 200),
            imageWidth: 100, imageHeight: 200, deviceWidth: 1000, deviceHeight: 2000)
        XCTAssertEqual(point.x, 500)
        XCTAssertEqual(point.y, 1000)
    }

    func testDevicePointClampsToDeviceBounds() {
        let point = AndroidEmulatorService.devicePoint(
            viewPoint: CGPoint(x: -50, y: 9999), displaySize: CGSize(width: 100, height: 200),
            imageWidth: 100, imageHeight: 200, deviceWidth: 1000, deviceHeight: 2000)
        XCTAssertEqual(point.x, 0)
        XCTAssertEqual(point.y, 2000)
    }

    func testDevicePointHandlesLetterboxedWideDisplay() {
        // Image (100x200, aspect 0.5) shown in a wider 400x200 display area: scale = 200/200 = 1,
        // image drawn at width 100 centered horizontally, offsetX = (400 - 100)/2 = 150.
        let point = AndroidEmulatorService.devicePoint(
            viewPoint: CGPoint(x: 150, y: 0), displaySize: CGSize(width: 400, height: 200),
            imageWidth: 100, imageHeight: 200, deviceWidth: 1000, deviceHeight: 2000)
        XCTAssertEqual(point.x, 0)
        XCTAssertEqual(point.y, 0)
    }

    func testParseScreenSizeIgnoresOverrideSize() {
        let size = AndroidEmulatorService.parseScreenSize("Physical size: 1080x2340\nOverride size: 1080x2160\n")
        XCTAssertEqual(size?.width, 1080)
        XCTAssertEqual(size?.height, 2340)
    }

    func testTextArgumentsEscapesNewlinesAndSpaces() {
        XCTAssertEqual(
            AndroidEmulatorService.textArguments("hello\nworld test"),
            ["shell", "input", "text", "hello%sworld%stest"])
    }
}
