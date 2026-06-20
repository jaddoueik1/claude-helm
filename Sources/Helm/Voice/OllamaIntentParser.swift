// Sources/Helm/Voice/OllamaIntentParser.swift
import Foundation
import HelmCore

struct OllamaIntentParser: IntentParsing {
    let useOllama: Bool
    let model: String

    init(useOllama: Bool, model: String = "qwen2.5:3b") {
        self.useOllama = useOllama; self.model = model
    }

    func parse(_ utterance: String) async -> VoiceIntent {
        // Grammar first — high-precision for known commands.
        let g = IntentGrammar.parse(utterance)
        if case .prompt = g, useOllama {
            // Only ask the LLM to reclassify the ambiguous "looks like free text" case.
            if let cmd = await classify(utterance) { return cmd }
        }
        return g
    }

    /// Asks Ollama to map fuzzy phrasing to a single app-command line that the
    /// grammar then parses; returns nil to keep it as a prompt.
    private func classify(_ utterance: String) async -> VoiceIntent? {
        let sys = """
        You map a spoken phrase to ONE canonical command or to NONE.
        Canonical commands (output EXACTLY one, nothing else):
        open dashboard | chat with oscar | new session |
        open project <name> | open space <name> | new space called <name> |
        add project <path> | stop reading | read that again | NONE
        If the phrase is an instruction for the AI coding assistant, output NONE.
        """
        let prompt = "\(sys)\n\nPhrase: \(utterance)\nCommand:"
        guard let line = await generate(prompt) else { return nil }
        let cleaned = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned.uppercased() == "NONE" { return nil }
        let mapped = IntentGrammar.parse(cleaned)
        if case .app = mapped { return mapped }
        return nil
    }

    private func generate(_ prompt: String) async -> String? {
        guard let url = URL(string: "http://127.0.0.1:11434/api/generate") else { return nil }
        var req = URLRequest(url: url); req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "model": model, "prompt": prompt, "stream": false,
            "options": ["temperature": 0],
        ])
        req.timeoutInterval = 8
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let text = obj["response"] as? String else { return nil }
        return text.split(separator: "\n").first.map(String.init) ?? text
    }
}
