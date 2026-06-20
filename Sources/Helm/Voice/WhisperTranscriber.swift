// Sources/Helm/Voice/WhisperTranscriber.swift
import Foundation

/// Transcribes via whisper.cpp's `whisper-cli` (subprocess). Writes plain text.
struct WhisperTranscriber: Transcribing {
    let cliPath: String
    let modelPath: String

    func transcribe(wavPath: String) async -> String {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: cliPath)
                // -nt: no timestamps, -l en, -np: no prints, -nf: no temperature
                // fallback (cuts hallucinations like "I'll see you later" on quiet clips).
                p.arguments = ["-m", modelPath, "-f", wavPath, "-nt", "-l", "en", "-np", "-nf"]
                let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
                do { try p.run() } catch { cont.resume(returning: ""); return }
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                let text = (String(data: data, encoding: .utf8) ?? "")
                    .replacingOccurrences(of: "[BLANK_AUDIO]", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                cont.resume(returning: text)
            }
        }
    }
}
