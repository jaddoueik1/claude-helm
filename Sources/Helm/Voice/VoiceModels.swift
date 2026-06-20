// Sources/Helm/Voice/VoiceModels.swift
import Foundation

/// Locates the voice binaries/models. Looks on PATH and in Application Support;
/// reports availability so the UI can guide the user. Phase 1 expects the user
/// to have `whisper-cli` and `piper` installed (Homebrew) or placed in the
/// support dir; a future task can auto-download.
enum VoiceModels {
    static var supportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Helm/voice", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    /// Finds an executable by name on a small set of known locations + PATH.
    static func executable(_ name: String) -> String? {
        let candidates = [
            "/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)",
            supportDir.appendingPathComponent(name).path,
        ]
        for c in candidates where FileManager.default.isExecutableFile(atPath: c) { return c }
        // PATH lookup via /usr/bin/which
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        p.arguments = [name]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        try? p.run(); p.waitUntilExit()
        let out = String(data: pipe.fileDataAvailable(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let out, !out.isEmpty, FileManager.default.isExecutableFile(atPath: out) { return out }
        return nil
    }

    static func model(_ filename: String) -> String? {
        let path = supportDir.appendingPathComponent(filename).path
        return FileManager.default.fileExists(atPath: path) ? path : nil
    }

    static var whisperCLI: String? { executable("whisper-cli") ?? executable("whisper-cpp") }
    /// TTS command: Piper if present, else the Kokoro shim (`voice/tts`) we install.
    static var piperCLI: String? { executable("piper") ?? executable("tts") }
    static var whisperModel: String? { model("ggml-large-v3-turbo.bin") }
    static var whisperTinyModel: String? { model("ggml-tiny.en.bin") }
    /// TTS voice model (the shim ignores the path; Piper would use it).
    static var piperVoice: String? { model("kokoro-v1.0.onnx") ?? model("en_US-amy-medium.onnx") }

    static func ollamaReachable() async -> Bool {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:11434/api/tags")!)
        req.timeoutInterval = 0.5
        guard let (_, resp) = try? await URLSession.shared.data(for: req) else { return false }
        return (resp as? HTTPURLResponse)?.statusCode == 200
    }
}

private extension Pipe {
    func fileDataAvailable() -> Data { fileHandleForReading.readDataToEndOfFile() }
}
