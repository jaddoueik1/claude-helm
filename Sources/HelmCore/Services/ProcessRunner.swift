import Foundation

/// Result of running a subprocess to completion.
public struct ProcessResult: Sendable {
    public var stdout: String
    public var stderr: String
    public var exitCode: Int32

    public var succeeded: Bool { exitCode == 0 }
}

/// Runs short-lived subprocesses (git, env probes) and captures their output.
/// For long-lived interactive processes (claude in a terminal) the UI uses
/// SwiftTerm's PTY instead.
public enum ProcessRunner {

    /// Runs a command to completion. Blocking; call from a background context.
    public static func run(
        executable: String,
        arguments: [String],
        currentDirectory: String? = nil,
        environment: [String: String]? = nil
    ) -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let cwd = currentDirectory {
            process.currentDirectoryURL = URL(fileURLWithPath: cwd)
        }
        if let environment {
            process.environment = environment
        }

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        do {
            try process.run()
        } catch {
            return ProcessResult(stdout: "", stderr: "failed to launch \(executable): \(error.localizedDescription)", exitCode: -1)
        }

        // Read both pipes before waiting to avoid deadlock on large output.
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        return ProcessResult(
            stdout: String(data: outData, encoding: .utf8) ?? "",
            stderr: String(data: errData, encoding: .utf8) ?? "",
            exitCode: process.terminationStatus
        )
    }

    /// Runs a command, streaming combined stdout+stderr line-by-line to `onLine`
    /// as it arrives. Blocking; call from a background context. Returns exit code.
    @discardableResult
    public static func runStreaming(
        executable: String,
        arguments: [String],
        currentDirectory: String? = nil,
        environment: [String: String]? = nil,
        onLine: @escaping @Sendable (String) -> Void
    ) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let cwd = currentDirectory { process.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        if let environment { process.environment = environment }

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let handle = pipe.fileHandleForReading

        do {
            try process.run()
        } catch {
            onLine("failed to launch \(executable): \(error.localizedDescription)")
            return -1
        }

        var buffer = Data()
        while true {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer.subdata(in: buffer.startIndex..<newline)
                buffer.removeSubrange(buffer.startIndex...newline)
                onLine(String(data: lineData, encoding: .utf8) ?? "")
            }
        }
        if !buffer.isEmpty, let tail = String(data: buffer, encoding: .utf8), !tail.isEmpty {
            onLine(tail)
        }
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// Async wrapper that runs the subprocess off the calling actor.
    public static func runAsync(
        executable: String,
        arguments: [String],
        currentDirectory: String? = nil,
        environment: [String: String]? = nil
    ) async -> ProcessResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = run(
                    executable: executable,
                    arguments: arguments,
                    currentDirectory: currentDirectory,
                    environment: environment
                )
                continuation.resume(returning: result)
            }
        }
    }

    /// Runs a command to completion and returns raw stdout bytes, unlike `run`/`runAsync` which
    /// decode stdout as UTF-8 (and would corrupt binary output, e.g. PNG image data).
    public static func runAsyncBinary(
        executable: String,
        arguments: [String],
        currentDirectory: String? = nil,
        environment: [String: String]? = nil
    ) async -> Data {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                if let currentDirectory {
                    process.currentDirectoryURL = URL(fileURLWithPath: currentDirectory)
                }
                if let environment {
                    process.environment = environment
                }
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                guard (try? process.run()) != nil else {
                    continuation.resume(returning: Data())
                    return
                }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                continuation.resume(returning: data)
            }
        }
    }
}
