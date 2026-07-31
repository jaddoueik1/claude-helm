import XCTest
@testable import HelmCore

final class ProcessRunnerTests: XCTestCase {
    func testRunAsyncBinaryReturnsRawNonUTF8Bytes() async {
        // 0xFF/0xFE are invalid UTF-8 lead bytes — proves this doesn't go through UTF-8 string
        // decoding, which is exactly the bug this function exists to avoid (needed for the
        // binary PNG frames `adb exec-out screencap -p` produces).
        let data = await ProcessRunner.runAsyncBinary(
            executable: "/usr/bin/python3",
            arguments: ["-c", "import sys; sys.stdout.buffer.write(b'\\xff\\xfe\\x01\\x00')"])
        XCTAssertEqual(data, Data([0xff, 0xfe, 0x01, 0x00]))
    }

    func testRunAsyncBinaryOnLaunchFailureReturnsEmptyData() async {
        let data = await ProcessRunner.runAsyncBinary(executable: "/nonexistent/binary/path", arguments: [])
        XCTAssertEqual(data, Data())
    }
}
