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
    private(set) var currentFrame: CGImage?

    private var process: Process?
    private var bootPollTask: Task<Void, Never>?
    private var mirrorTask: Task<Void, Never>?

    /// Launches `<emulatorPath> -avd <avd>` and polls `adb shell getprop sys.boot_completed`
    /// until boot finishes, then caches the device's screen resolution via `adb shell wm size`.
    func boot(avd: String, emulatorPath: String, adbPath: String) {
        guard bootState == .notRunning || isFailed else { return }
        // A prior attempt may have left a process behind (e.g. a timed-out boot):
        // clean it up before starting a fresh one.
        if process != nil {
            resetState()
        }
        bootState = .booting

        let process = Process()
        process.executableURL = URL(fileURLWithPath: emulatorPath)
        process.arguments = ["-avd", avd]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] terminatedProcess in
            Task { @MainActor in self?.handleProcessTermination(for: terminatedProcess) }
        }
        do {
            try process.run()
        } catch {
            bootState = .failed("could not launch emulator: \(error.localizedDescription)")
            return
        }
        self.process = process
        bootedAVD = avd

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
            self.resetState(to: .failed("emulator did not finish booting"))
        }
    }

    private func finishBooting(adbPath: String) async {
        let sizeResult = await ProcessRunner.runAsync(executable: adbPath, arguments: ["shell", "wm", "size"])
        deviceSize = AndroidEmulatorService.parseScreenSize(sizeResult.stdout)
        bootState = .ready
    }

    /// Stops the emulator process and resets to `.notRunning`.
    func stop() {
        resetState()
    }

    /// Starts polling `adb exec-out screencap -p` (~2 fps) and publishing decoded frames to
    /// `currentFrame`. A no-op if already mirroring or not booted. Call when the Emulator tab
    /// becomes visible; pair with `stopMirroring()` when it's hidden — the emulator process
    /// itself is unaffected either way.
    func startMirroring(adbPath: String) {
        guard bootState == .ready, mirrorTask == nil else { return }
        mirrorTask = Task { [weak self] in
            while !Task.isCancelled {
                let data = await ProcessRunner.runAsyncBinary(
                    executable: adbPath, arguments: ["exec-out", "screencap", "-p"])
                if let image = EmulatorController.decodeImage(data) {
                    guard let self, !Task.isCancelled else { return }
                    self.currentFrame = image
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    func stopMirroring() {
        mirrorTask?.cancel()
        mirrorTask = nil
    }

    // MARK: - Input forwarding

    func tap(x: Int, y: Int, adbPath: String) {
        Task {
            _ = await ProcessRunner.runAsync(
                executable: adbPath, arguments: AndroidEmulatorService.tapArguments(x: x, y: y))
        }
    }

    func swipe(from: (x: Int, y: Int), to: (x: Int, y: Int), adbPath: String) {
        Task {
            _ = await ProcessRunner.runAsync(
                executable: adbPath,
                arguments: AndroidEmulatorService.swipeArguments(x1: from.x, y1: from.y, x2: to.x, y2: to.y))
        }
    }

    func typeText(_ text: String, adbPath: String) {
        Task {
            _ = await ProcessRunner.runAsync(
                executable: adbPath, arguments: AndroidEmulatorService.textArguments(text))
        }
    }

    private static func decodeImage(_ data: Data) -> CGImage? {
        guard !data.isEmpty else { return nil }
        return NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    /// Called when `process`'s `terminationHandler` fires. Guards against a stale callback
    /// from a *previous* process firing after `boot()` has already replaced `self.process`
    /// with a new one (e.g. `stop()` followed immediately by `boot()`).
    private func handleProcessTermination(for terminatedProcess: Process) {
        guard terminatedProcess === process else { return }
        resetState()
    }

    /// Cancels the boot poll task, terminates and clears the process, stops mirroring, and
    /// resets boot state. Shared by `stop()`, `handleProcessTermination()`, and the boot-timeout
    /// path so the cleanup paths can't drift apart as more state is added.
    private func resetState(to finalState: BootState = .notRunning) {
        bootPollTask?.cancel()
        bootPollTask = nil
        process?.terminate()
        process = nil
        stopMirroring()
        currentFrame = nil
        bootState = finalState
        bootedAVD = nil
        deviceSize = nil
    }

    private var isFailed: Bool {
        if case .failed = bootState { return true }
        return false
    }
}
