import Foundation
import AppKit
import Observation
import HelmCore

/// Owns one project's Android emulator: boot lifecycle, screen mirroring, and input forwarding.
/// A live object outside the SwiftUI view lifecycle (like `BrowserModel` for the in-app browser),
/// so the emulator — and its mirrored screen — survive tab switches. Tool paths (`adbPath`,
/// `emulatorPath`) are passed in per call rather than stored, so a Settings change mid-session is
/// always picked up.
@MainActor
@Observable
final class EmulatorController {
    enum BootState: Equatable {
        case notRunning
        case booting
        case ready
        case failed(String)
    }

    private(set) var bootState: BootState = .notRunning
    private(set) var bootedAVD: String?
    private(set) var deviceSize: (width: Int, height: Int)?

    private var process: Process?
    private var bootPollTask: Task<Void, Never>?

    /// Launches `<emulatorPath> -avd <avd>` and polls `adb shell getprop sys.boot_completed`
    /// until boot finishes, then caches the device's screen resolution via `adb shell wm size`.
    func boot(avd: String, emulatorPath: String, adbPath: String) {
        guard bootState == .notRunning || isFailed else { return }
        bootState = .booting
        bootedAVD = avd

        let process = Process()
        process.executableURL = URL(fileURLWithPath: emulatorPath)
        process.arguments = ["-avd", avd]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] _ in
            Task { @MainActor in self?.handleProcessTermination() }
        }
        do {
            try process.run()
        } catch {
            bootState = .failed("could not launch emulator: \(error.localizedDescription)")
            return
        }
        self.process = process

        bootPollTask = Task { [weak self] in
            guard let self else { return }
            for _ in 0..<150 { // ~5 minutes at 2s intervals
                if Task.isCancelled { return }
                let result = await ProcessRunner.runAsync(
                    executable: adbPath, arguments: ["shell", "getprop", "sys.boot_completed"])
                if AndroidEmulatorService.isBootCompleted(result.stdout) {
                    await self.finishBooting(adbPath: adbPath)
                    return
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
            self.bootState = .failed("emulator did not finish booting")
        }
    }

    private func finishBooting(adbPath: String) async {
        let sizeResult = await ProcessRunner.runAsync(executable: adbPath, arguments: ["shell", "wm", "size"])
        deviceSize = AndroidEmulatorService.parseScreenSize(sizeResult.stdout)
        bootState = .ready
    }

    /// Stops the emulator process and resets to `.notRunning`.
    func stop() {
        bootPollTask?.cancel()
        bootPollTask = nil
        process?.terminate()
        process = nil
        bootState = .notRunning
        bootedAVD = nil
        deviceSize = nil
    }

    private func handleProcessTermination() {
        process = nil
        bootPollTask?.cancel()
        bootPollTask = nil
        bootState = .notRunning
        bootedAVD = nil
        deviceSize = nil
    }

    private var isFailed: Bool {
        if case .failed = bootState { return true }
        return false
    }
}
