import XCTest
@testable import HelmCore

final class TranscriptWatcherTests: XCTestCase {
    private func makeTempDir() -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("helm-watch-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testFiresWhenNewFileAppears() {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let exp = expectation(description: "onChange fired")
        exp.assertForOverFulfill = false
        let watcher = TranscriptWatcher(directory: dir, interval: 0.2) { exp.fulfill() }
        watcher.start()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) {
            try? "{\"type\":\"user\"}".write(to: dir.appendingPathComponent("s.jsonl"), atomically: true, encoding: .utf8)
        }
        wait(for: [exp], timeout: 3)
        watcher.stop()
    }

    func testFiresWhenExistingFileGrows() {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("s.jsonl")
        try? "line1\n".write(to: file, atomically: true, encoding: .utf8)

        let exp = expectation(description: "onChange fired on append")
        exp.assertForOverFulfill = false
        let watcher = TranscriptWatcher(directory: dir, interval: 0.2) { exp.fulfill() }
        watcher.start()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) {
            if let handle = try? FileHandle(forWritingTo: file) {
                handle.seekToEndOfFile()
                handle.write("line2\n".data(using: .utf8)!)
                try? handle.close()
            }
        }
        wait(for: [exp], timeout: 3)
        watcher.stop()
    }
}
