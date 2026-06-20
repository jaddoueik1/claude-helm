# Helm Voice Control (Phase 1, macOS) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Hands-free voice control of Helm and Claude Code on macOS — "Hey Helm" wake word → speak commands/prompts/answers → Claude's replies read aloud — using only local open-source models.

**Architecture:** Pure, decision-making logic lives in `HelmCore` (intent grammar, Claude prompt-state detection, answer→keystroke mapping, transcript→speakable-text) and is unit-tested. All audio + model I/O lives in the `Helm` target behind protocols, driven by subprocesses (whisper.cpp `whisper-cli`, `piper`) and the Ollama HTTP API — mirroring Helm's existing `ProcessRunner`/graphify/ngrok patterns. A `@MainActor @Observable VoiceController` wires the pipeline and routes results to existing `AppState` actions and `SessionIO` PTY input. Disabled by default behind a Settings toggle.

**Tech Stack:** Swift 6 (SwiftPM, language mode `.v5`), AVFoundation (mic capture + playback), whisper.cpp (`whisper-cli`), Piper TTS, Ollama (`qwen2.5:3b`) with a grammar fallback, XCTest.

**Spec:** `docs/specs/2026-06-20-helm-voice-control-design.md`

---

## File Structure

**HelmCore (pure logic, unit-tested):**
- `Sources/HelmCore/Models/VoiceIntent.swift` — `VoiceIntent`, `AppCommand`, `PromptAnswer` enums.
- `Sources/HelmCore/Models/ClaudePromptState.swift` — `ClaudePromptState` model.
- `Sources/HelmCore/Services/IntentGrammar.swift` — `IntentGrammar.parse(_:) -> VoiceIntent`.
- `Sources/HelmCore/Services/PromptStateDetector.swift` — `PromptStateDetector.detect(_:) -> ClaudePromptState?`.
- `Sources/HelmCore/Services/AnswerKeys.swift` — `AnswerKeys.sequence(for:in:) -> String?`.
- `Sources/HelmCore/Services/SpeakableText.swift` — `SpeakableText.fromAssistantJSONLine(_:) -> String?`.

**Helm (app, I/O behind protocols):**
- `Sources/Helm/Voice/VoiceProtocols.swift` — `Transcribing`, `Synthesizing`, `IntentParsing` protocols + DTOs.
- `Sources/Helm/Voice/VoiceModels.swift` — binary/model paths + availability.
- `Sources/Helm/Voice/WavFile.swift` — write 16 kHz mono PCM → WAV.
- `Sources/Helm/Voice/WhisperTranscriber.swift` — `whisper-cli` subprocess → text.
- `Sources/Helm/Voice/PiperSynthesizer.swift` — `piper` subprocess → WAV → playback, cancellable.
- `Sources/Helm/Voice/OllamaIntentParser.swift` — Ollama HTTP → `VoiceIntent`, falls back to `IntentGrammar`.
- `Sources/Helm/Voice/AudioCapture.swift` — `AVAudioEngine` mic tap + energy VAD endpointer.
- `Sources/Helm/Voice/WakeWordDetector.swift` — rolling tiny-whisper "hey helm" spotter.
- `Sources/Helm/Voice/TranscriptSpeaker.swift` — watches active transcript, speaks new assistant text.
- `Sources/Helm/Voice/VoiceController.swift` — `@MainActor @Observable` pipeline + routing.
- `Sources/Helm/AppState.swift` — add `activeSessionIO()` + `voice` wiring (modify).
- `Sources/Helm/Views/SettingsView.swift` — Voice section (modify).
- `scripts/bundle.sh` — add `NSMicrophoneUsageDescription` to Info.plist (modify).

---

## Task 0: Branch + Voice module scaffold

**Files:**
- Create: `Sources/Helm/Voice/` (directory, via the first file)

- [ ] **Step 1: Create a feature branch** (committing on the default branch is discouraged)

```bash
cd /Users/jaddoueik/Workspace/personal/Helm
git checkout -b feat/voice-control
```

- [ ] **Step 2: Confirm baseline is green**

Run: `swift build && swift test 2>&1 | tail -2`
Expected: `Build complete!` and `Executed 46 tests, with 0 failures`.

- [ ] **Step 3: Commit the branch point** (no-op commit not needed; proceed)

---

## Task 1: `VoiceIntent` model (HelmCore)

**Files:**
- Create: `Sources/HelmCore/Models/VoiceIntent.swift`
- Test: `Tests/HelmCoreTests/VoiceIntentTests.swift`

- [ ] **Step 1: Write the failing test**

```swift
// Tests/HelmCoreTests/VoiceIntentTests.swift
import XCTest
@testable import HelmCore

final class VoiceIntentTests: XCTestCase {
    func testEquatableCases() {
        XCTAssertEqual(VoiceIntent.app(.openDashboard), .app(.openDashboard))
        XCTAssertEqual(VoiceIntent.prompt("hi"), .prompt("hi"))
        XCTAssertEqual(VoiceIntent.answer(.option(2)), .answer(.option(2)))
        XCTAssertNotEqual(VoiceIntent.answer(.yes), .answer(.no))
    }
}
```

- [ ] **Step 2: Run to verify it fails**

Run: `swift test --filter VoiceIntentTests 2>&1 | tail -5`
Expected: FAIL — `cannot find 'VoiceIntent' in scope`.

- [ ] **Step 3: Write the implementation**

```swift
// Sources/HelmCore/Models/VoiceIntent.swift
import Foundation

/// What a spoken utterance resolves to.
public enum VoiceIntent: Equatable, Sendable {
    case app(AppCommand)        // workspace / navigation command
    case prompt(String)         // dictated text for the active Claude session
    case answer(PromptAnswer)   // answer to a Claude interactive prompt
    case none                   // nothing actionable
}

/// App/navigation commands the voice layer can execute against `AppState`.
public enum AppCommand: Equatable, Sendable {
    case newSpace(name: String)
    case addProject(path: String)
    case openProject(name: String)
    case openSpace(name: String)
    case openDashboard
    case openOscar
    case startSession
    case stopReading
    case repeatLast
}

/// An answer to a Claude interactive prompt.
public enum PromptAnswer: Equatable, Sendable {
    case yes
    case no
    case option(Int)   // 1-based
    case cancel
    case up
    case down
    case confirm       // bare Enter
}
```

- [ ] **Step 4: Run to verify it passes**

Run: `swift test --filter VoiceIntentTests 2>&1 | tail -3`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/HelmCore/Models/VoiceIntent.swift Tests/HelmCoreTests/VoiceIntentTests.swift
git commit -m "feat(core): VoiceIntent / AppCommand / PromptAnswer model"
```

---

## Task 2: `IntentGrammar.parse` (HelmCore)

**Files:**
- Create: `Sources/HelmCore/Services/IntentGrammar.swift`
- Test: `Tests/HelmCoreTests/IntentGrammarTests.swift`

The grammar is both the no-Ollama fallback AND the schema the LLM maps onto. It is
case-insensitive and tolerant of leading "hey helm".

- [ ] **Step 1: Write the failing test**

```swift
// Tests/HelmCoreTests/IntentGrammarTests.swift
import XCTest
@testable import HelmCore

final class IntentGrammarTests: XCTestCase {
    func p(_ s: String) -> VoiceIntent { IntentGrammar.parse(s) }

    func testNewSpace() {
        XCTAssertEqual(p("new space called Banking"), .app(.newSpace(name: "Banking")))
        XCTAssertEqual(p("create a space named Personal Stuff"), .app(.newSpace(name: "Personal Stuff")))
    }
    func testAddProject() {
        XCTAssertEqual(p("add project /Users/me/api"), .app(.addProject(path: "/Users/me/api")))
    }
    func testNavigation() {
        XCTAssertEqual(p("open dashboard"), .app(.openDashboard))
        XCTAssertEqual(p("go to the dashboard"), .app(.openDashboard))
        XCTAssertEqual(p("chat with oscar"), .app(.openOscar))
        XCTAssertEqual(p("open oscar"), .app(.openOscar))
        XCTAssertEqual(p("open project helm"), .app(.openProject(name: "helm")))
        XCTAssertEqual(p("open space banking"), .app(.openSpace(name: "banking")))
        XCTAssertEqual(p("new session"), .app(.startSession))
    }
    func testReadingControls() {
        XCTAssertEqual(p("stop reading"), .app(.stopReading))
        XCTAssertEqual(p("be quiet"), .app(.stopReading))
        XCTAssertEqual(p("read that again"), .app(.repeatLast))
    }
    func testAnswers() {
        XCTAssertEqual(p("yes"), .answer(.yes))
        XCTAssertEqual(p("approve"), .answer(.yes))
        XCTAssertEqual(p("no"), .answer(.no))
        XCTAssertEqual(p("option 2"), .answer(.option(2)))
        XCTAssertEqual(p("number three"), .answer(.option(3)))
        XCTAssertEqual(p("cancel"), .answer(.cancel))
    }
    func testExplicitPrompt() {
        XCTAssertEqual(p("tell claude to add a login form"), .prompt("add a login form"))
        XCTAssertEqual(p("ask claude what files changed"), .prompt("what files changed"))
    }
    func testWakePrefixStripped() {
        XCTAssertEqual(p("hey helm open dashboard"), .app(.openDashboard))
    }
    func testFreeTextIsPrompt() {
        XCTAssertEqual(p("refactor the parser into smaller functions"),
                       .prompt("refactor the parser into smaller functions"))
    }
    func testEmpty() {
        XCTAssertEqual(p("   "), .none)
    }
}
```

- [ ] **Step 2: Run to verify it fails**

Run: `swift test --filter IntentGrammarTests 2>&1 | tail -5`
Expected: FAIL — `cannot find 'IntentGrammar' in scope`.

- [ ] **Step 3: Write the implementation**

```swift
// Sources/HelmCore/Services/IntentGrammar.swift
import Foundation

/// Rule-based utterance → VoiceIntent. Deterministic; the Ollama parser maps onto
/// the same cases and uses this as its fallback.
public enum IntentGrammar {
    private static let numberWords: [String: Int] = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
        "six": 6, "seven": 7, "eight": 8, "nine": 9,
    ]

    public static func parse(_ raw: String) -> VoiceIntent {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !t.isEmpty else { return .none }
        // Strip a leading wake phrase.
        for prefix in ["hey helm", "helm", "ok helm"] where t.hasPrefix(prefix) {
            t = String(t.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        // Strip trailing punctuation.
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: ".!?,"))
        guard !t.isEmpty else { return .none }

        // Reading controls
        if t == "stop reading" || t == "be quiet" || t == "stop talking" { return .app(.stopReading) }
        if t == "read that again" || t == "repeat that" || t == "say that again" { return .app(.repeatLast) }

        // Navigation
        if t.contains("dashboard") { return .app(.openDashboard) }
        if t.contains("oscar") { return .app(.openOscar) }
        if t == "new session" || t == "start session" || t == "start a session" { return .app(.startSession) }
        if let name = match(t, prefixes: ["open project ", "go to project "]) { return .app(.openProject(name: name)) }
        if let name = match(t, prefixes: ["open space ", "go to space "]) { return .app(.openSpace(name: name)) }

        // New space
        if let name = match(t, regexes: [
            #"^(?:new|create)(?: a)? space (?:called |named )?(.+)$"#
        ]) { return .app(.newSpace(name: titlecasePreservingWords(name))) }

        // Add project (path expected)
        if let path = match(t, prefixes: ["add project at ", "add project ", "add a project ", "import project "]) {
            return .app(.addProject(path: restoreCase(in: raw, lowered: path)))
        }

        // Answers
        if ["yes", "yeah", "yep", "approve", "approved", "do it", "confirm", "ok", "okay"].contains(t) {
            return t == "confirm" ? .answer(.confirm) : .answer(.yes)
        }
        if ["no", "nope", "deny", "reject"].contains(t) { return .answer(.no) }
        if t == "cancel" || t == "escape" || t == "never mind" { return .answer(.cancel) }
        if t == "up" { return .answer(.up) }
        if t == "down" { return .answer(.down) }
        if let n = optionNumber(t) { return .answer(.option(n)) }

        // Explicit prompt
        if let p = match(t, prefixes: ["tell claude to ", "ask claude to ", "ask claude ", "tell claude "]) {
            return .prompt(restoreCase(in: raw, lowered: p))
        }

        // Default: dictate to Claude.
        return .prompt(raw.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: helpers

    private static func match(_ t: String, prefixes: [String]) -> String? {
        for p in prefixes where t.hasPrefix(p) {
            let rest = String(t.dropFirst(p.count)).trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty { return rest }
        }
        return nil
    }

    private static func match(_ t: String, regexes: [String]) -> String? {
        for pattern in regexes {
            guard let re = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(t.startIndex..., in: t)
            if let m = re.firstMatch(in: t, range: range), m.numberOfRanges > 1,
               let r = Range(m.range(at: 1), in: t) {
                return String(t[r]).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    private static func optionNumber(_ t: String) -> Int? {
        // "option 2", "number three", "choice 1"
        for kw in ["option ", "number ", "choice ", "select "] where t.hasPrefix(kw) {
            let rest = String(t.dropFirst(kw.count)).trimmingCharacters(in: .whitespaces)
            if let n = Int(rest) { return n }
            if let n = numberWords[rest] { return n }
        }
        return nil
    }

    /// Re-extract the matched tail from the ORIGINAL (cased) string so paths/prompts
    /// keep their capitalization.
    private static func restoreCase(in original: String, lowered tail: String) -> String {
        let orig = original.trimmingCharacters(in: .whitespacesAndNewlines)
        if orig.count >= tail.count {
            let suffix = String(orig.suffix(tail.count))
            if suffix.lowercased() == tail { return suffix }
        }
        return tail
    }

    private static func titlecasePreservingWords(_ s: String) -> String {
        // Restore typical space naming: keep words, capitalize first letters.
        s.split(separator: " ").map { w in
            w.prefix(1).uppercased() + w.dropFirst()
        }.joined(separator: " ")
    }
}
```

- [ ] **Step 4: Run to verify it passes**

Run: `swift test --filter IntentGrammarTests 2>&1 | tail -3`
Expected: PASS. If `testNewSpace` capitalization differs, adjust `titlecasePreservingWords` (the test expects `Banking` / `Personal Stuff`).

- [ ] **Step 5: Commit**

```bash
git add Sources/HelmCore/Services/IntentGrammar.swift Tests/HelmCoreTests/IntentGrammarTests.swift
git commit -m "feat(core): rule-based voice intent grammar"
```

---

## Task 3: `ClaudePromptState` + `PromptStateDetector` (HelmCore)

**Files:**
- Create: `Sources/HelmCore/Models/ClaudePromptState.swift`
- Create: `Sources/HelmCore/Services/PromptStateDetector.swift`
- Test: `Tests/HelmCoreTests/PromptStateDetectorTests.swift`

Detects Claude Code's interactive prompt shapes from recent terminal output
(ANSI already stripped by the caller).

- [ ] **Step 1: Write the failing test**

```swift
// Tests/HelmCoreTests/PromptStateDetectorTests.swift
import XCTest
@testable import HelmCore

final class PromptStateDetectorTests: XCTestCase {
    func testNumberedMenu() {
        let out = """
        Do you want to proceed?
        ❯ 1. Yes
          2. Yes, and don't ask again
          3. No
        """
        let s = PromptStateDetector.detect(out)
        XCTAssertEqual(s?.kind, .numberedChoice)
        XCTAssertEqual(s?.optionCount, 3)
    }
    func testConfirmCancel() {
        let out = "Quick safety check: trust this folder?\n  1. Yes, I trust this folder\n  2. No, exit\nEnter to confirm · Esc to cancel"
        let s = PromptStateDetector.detect(out)
        XCTAssertEqual(s?.kind, .numberedChoice)
        XCTAssertEqual(s?.optionCount, 2)
    }
    func testNoPrompt() {
        XCTAssertNil(PromptStateDetector.detect("Done. Added the validation check.\n"))
    }
}
```

- [ ] **Step 2: Run to verify it fails**

Run: `swift test --filter PromptStateDetectorTests 2>&1 | tail -5`
Expected: FAIL — `cannot find 'PromptStateDetector'`.

- [ ] **Step 3: Write the implementations**

```swift
// Sources/HelmCore/Models/ClaudePromptState.swift
import Foundation

public struct ClaudePromptState: Equatable, Sendable {
    public enum Kind: Sendable { case numberedChoice; case confirm }
    public var kind: Kind
    public var optionCount: Int
    public init(kind: Kind, optionCount: Int) {
        self.kind = kind; self.optionCount = optionCount
    }
}
```

```swift
// Sources/HelmCore/Services/PromptStateDetector.swift
import Foundation

/// Heuristically detects whether the tail of Claude's output is an interactive
/// prompt awaiting an answer. Conservative: returns nil when unsure.
public enum PromptStateDetector {
    public static func detect(_ output: String) -> ClaudePromptState? {
        // Look only at the last ~25 non-empty lines.
        let lines = output.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .suffix(25)
        guard !lines.isEmpty else { return nil }

        // Count numbered options like "1. ...", "❯ 2. ...".
        var maxOption = 0
        let re = try? NSRegularExpression(pattern: #"^[❯>\s]*([0-9]+)\.\s"#)
        for line in lines {
            let r = NSRange(line.startIndex..., in: line)
            if let m = re?.firstMatch(in: line, range: r), let g = Range(m.range(at: 1), in: line),
               let n = Int(line[g]) { maxOption = max(maxOption, n) }
        }
        if maxOption >= 2 {
            return ClaudePromptState(kind: .numberedChoice, optionCount: maxOption)
        }
        // Confirm-style prompt with no numbered list.
        let joined = lines.joined(separator: " ").lowercased()
        if joined.contains("enter to confirm") || joined.contains("(y/n)") || joined.contains("[y/n]") {
            return ClaudePromptState(kind: .confirm, optionCount: 0)
        }
        return nil
    }
}
```

- [ ] **Step 4: Run to verify it passes**

Run: `swift test --filter PromptStateDetectorTests 2>&1 | tail -3`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/HelmCore/Models/ClaudePromptState.swift Sources/HelmCore/Services/PromptStateDetector.swift Tests/HelmCoreTests/PromptStateDetectorTests.swift
git commit -m "feat(core): detect Claude interactive prompt state"
```

---

## Task 4: `AnswerKeys.sequence` (HelmCore)

**Files:**
- Create: `Sources/HelmCore/Services/AnswerKeys.swift`
- Test: `Tests/HelmCoreTests/AnswerKeysTests.swift`

Maps a `PromptAnswer` (+ detected state) to the bytes to send to the PTY.

- [ ] **Step 1: Write the failing test**

```swift
// Tests/HelmCoreTests/AnswerKeysTests.swift
import XCTest
@testable import HelmCore

final class AnswerKeysTests: XCTestCase {
    let menu3 = ClaudePromptState(kind: .numberedChoice, optionCount: 3)

    func testYesSelectsFirst() {
        XCTAssertEqual(AnswerKeys.sequence(for: .yes, in: menu3), "1\r")
    }
    func testNoSelectsLast() {
        XCTAssertEqual(AnswerKeys.sequence(for: .no, in: menu3), "3\r")
    }
    func testOption() {
        XCTAssertEqual(AnswerKeys.sequence(for: .option(2), in: menu3), "2\r")
        XCTAssertNil(AnswerKeys.sequence(for: .option(9), in: menu3)) // out of range
    }
    func testConfirmAndCancel() {
        XCTAssertEqual(AnswerKeys.sequence(for: .confirm, in: menu3), "\r")
        XCTAssertEqual(AnswerKeys.sequence(for: .cancel, in: menu3), "\u{1b}")
        XCTAssertEqual(AnswerKeys.sequence(for: .up, in: menu3), "\u{1b}[A")
        XCTAssertEqual(AnswerKeys.sequence(for: .down, in: menu3), "\u{1b}[B")
    }
    func testConfirmStateYesIsEnter() {
        let confirm = ClaudePromptState(kind: .confirm, optionCount: 0)
        XCTAssertEqual(AnswerKeys.sequence(for: .yes, in: confirm), "\r")
        XCTAssertEqual(AnswerKeys.sequence(for: .no, in: confirm), "\u{1b}")
    }
}
```

- [ ] **Step 2: Run to verify it fails**

Run: `swift test --filter AnswerKeysTests 2>&1 | tail -5`
Expected: FAIL — `cannot find 'AnswerKeys'`.

- [ ] **Step 3: Write the implementation**

```swift
// Sources/HelmCore/Services/AnswerKeys.swift
import Foundation

/// Maps a spoken answer to the key bytes to send to Claude's PTY, given the
/// detected prompt. Returns nil if the answer can't be applied (e.g. out of range).
public enum AnswerKeys {
    public static func sequence(for answer: PromptAnswer, in state: ClaudePromptState) -> String? {
        switch answer {
        case .up: return "\u{1b}[A"
        case .down: return "\u{1b}[B"
        case .cancel: return "\u{1b}"
        case .confirm: return "\r"
        case .option(let n):
            guard state.kind == .numberedChoice, n >= 1, n <= state.optionCount else { return nil }
            return "\(n)\r"
        case .yes:
            switch state.kind {
            case .numberedChoice: return "1\r"          // option 1 is conventionally "Yes"
            case .confirm: return "\r"
            }
        case .no:
            switch state.kind {
            case .numberedChoice:
                guard state.optionCount >= 1 else { return nil }
                return "\(state.optionCount)\r"          // last option is conventionally "No/exit"
            case .confirm: return "\u{1b}"
            }
        }
    }
}
```

- [ ] **Step 4: Run to verify it passes**

Run: `swift test --filter AnswerKeysTests 2>&1 | tail -3`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/HelmCore/Services/AnswerKeys.swift Tests/HelmCoreTests/AnswerKeysTests.swift
git commit -m "feat(core): map spoken answers to PTY key sequences"
```

---

## Task 5: `SpeakableText.fromAssistantJSONLine` (HelmCore)

**Files:**
- Create: `Sources/HelmCore/Services/SpeakableText.swift`
- Test: `Tests/HelmCoreTests/SpeakableTextTests.swift`

Extracts speakable prose from one transcript JSONL line: assistant `text` blocks
only, skipping `thinking`/`tool_use`, and stripping fenced code blocks.

- [ ] **Step 1: Write the failing test**

```swift
// Tests/HelmCoreTests/SpeakableTextTests.swift
import XCTest
@testable import HelmCore

final class SpeakableTextTests: XCTestCase {
    func testExtractsTextSkipsThinkingAndTool() {
        let line = #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"thinking","thinking":"hmm"},{"type":"text","text":"I'll add validation."},{"type":"tool_use","name":"Edit","input":{}}]}}"#
        XCTAssertEqual(SpeakableText.fromAssistantJSONLine(line), "I'll add validation.")
    }
    func testStripsFencedCode() {
        let line = #"{"type":"assistant","message":{"content":[{"type":"text","text":"Here:\n```swift\nlet x = 1\n```\nDone."}]}}"#
        XCTAssertEqual(SpeakableText.fromAssistantJSONLine(line), "Here: (code block) Done.")
    }
    func testNonAssistantReturnsNil() {
        XCTAssertNil(SpeakableText.fromAssistantJSONLine(#"{"type":"user","message":{"content":"hi"}}"#))
    }
    func testEmptyTextReturnsNil() {
        let line = #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash"}]}}"#
        XCTAssertNil(SpeakableText.fromAssistantJSONLine(line))
    }
}
```

- [ ] **Step 2: Run to verify it fails**

Run: `swift test --filter SpeakableTextTests 2>&1 | tail -5`
Expected: FAIL — `cannot find 'SpeakableText'`.

- [ ] **Step 3: Write the implementation**

```swift
// Sources/HelmCore/Services/SpeakableText.swift
import Foundation

/// Turns an assistant transcript line into text suitable for TTS.
public enum SpeakableText {
    public static func fromAssistantJSONLine(_ line: String) -> String? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              obj["type"] as? String == "assistant",
              let message = obj["message"] as? [String: Any]
        else { return nil }

        var texts: [String] = []
        if let content = message["content"] as? [[String: Any]] {
            for block in content where block["type"] as? String == "text" {
                if let t = block["text"] as? String { texts.append(t) }
            }
        } else if let content = message["content"] as? String {
            texts.append(content)
        }

        let joined = texts.joined(separator: " ")
        let speakable = stripCodeBlocks(joined).trimmingCharacters(in: .whitespacesAndNewlines)
        return speakable.isEmpty ? nil : speakable
    }

    /// Replaces ```fenced``` blocks with "(code block)" and collapses whitespace.
    static func stripCodeBlocks(_ s: String) -> String {
        var result = s
        if let re = try? NSRegularExpression(pattern: "```[\\s\\S]*?```", options: []) {
            let range = NSRange(result.startIndex..., in: result)
            result = re.stringByReplacingMatches(in: result, range: range, withTemplate: " (code block) ")
        }
        // Collapse newlines/multiple spaces to single spaces.
        result = result.replacingOccurrences(of: "\n", with: " ")
        while result.contains("  ") { result = result.replacingOccurrences(of: "  ", with: " ") }
        return result
    }
}
```

- [ ] **Step 4: Run to verify it passes**

Run: `swift test --filter SpeakableTextTests 2>&1 | tail -3`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/HelmCore/Services/SpeakableText.swift Tests/HelmCoreTests/SpeakableTextTests.swift
git commit -m "feat(core): extract speakable text from assistant transcript lines"
```

---

## Task 6: Voice I/O protocols + `VoiceModels` (Helm)

**Files:**
- Create: `Sources/Helm/Voice/VoiceProtocols.swift`
- Create: `Sources/Helm/Voice/VoiceModels.swift`

No unit test (filesystem/host-dependent); verified by build + manual.

- [ ] **Step 1: Write the protocols**

```swift
// Sources/Helm/Voice/VoiceProtocols.swift
import Foundation
import HelmCore

/// Transcribes a WAV file (16 kHz mono) to text.
protocol Transcribing: Sendable {
    func transcribe(wavPath: String) async -> String
}

/// Speaks text; cancellable for barge-in.
protocol Synthesizing: AnyObject {
    func speak(_ text: String) async
    func cancel()
}

/// Resolves a recognized utterance into a VoiceIntent (LLM, falling back to grammar).
protocol IntentParsing: Sendable {
    func parse(_ utterance: String) async -> VoiceIntent
}
```

- [ ] **Step 2: Write `VoiceModels`**

```swift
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
    static var piperCLI: String? { executable("piper") }
    static var whisperModel: String? { model("ggml-large-v3-turbo.bin") }
    static var whisperTinyModel: String? { model("ggml-tiny.en.bin") }
    static var piperVoice: String? { model("en_US-amy-medium.onnx") }

    static var ollamaReachable: Bool {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:11434/api/tags")!)
        req.timeoutInterval = 0.5
        let sem = DispatchSemaphore(value: 0); var ok = false
        URLSession.shared.dataTask(with: req) { _, resp, _ in
            ok = (resp as? HTTPURLResponse)?.statusCode == 200; sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 1); return ok
    }
}

private extension Pipe {
    func fileDataAvailable() -> Data { fileHandleForReading.readDataToEndOfFile() }
}
```

- [ ] **Step 3: Build**

Run: `swift build 2>&1 | tail -3`
Expected: `Build complete!`

- [ ] **Step 4: Commit**

```bash
git add Sources/Helm/Voice/VoiceProtocols.swift Sources/Helm/Voice/VoiceModels.swift
git commit -m "feat(voice): I/O protocols + model/binary locator"
```

---

## Task 7: `WavFile` + `WhisperTranscriber` (Helm)

**Files:**
- Create: `Sources/Helm/Voice/WavFile.swift`
- Create: `Sources/Helm/Voice/WhisperTranscriber.swift`

- [ ] **Step 1: Write `WavFile`** (writes 16 kHz mono 16-bit PCM)

```swift
// Sources/Helm/Voice/WavFile.swift
import Foundation

enum WavFile {
    /// Writes mono 16-bit PCM samples at `sampleRate` to a .wav file.
    static func write(samples: [Int16], sampleRate: Int, to url: URL) {
        var data = Data()
        let byteRate = sampleRate * 2
        let dataSize = samples.count * 2
        func append(_ s: String) { data.append(s.data(using: .ascii)!) }
        func append32(_ v: UInt32) { var x = v.littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
        func append16(_ v: UInt16) { var x = v.littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
        append("RIFF"); append32(UInt32(36 + dataSize)); append("WAVE")
        append("fmt "); append32(16); append16(1); append16(1)
        append32(UInt32(sampleRate)); append32(UInt32(byteRate)); append16(2); append16(16)
        append("data"); append32(UInt32(dataSize))
        for s in samples { append16(UInt16(bitPattern: s)) }
        try? data.write(to: url)
    }
}
```

- [ ] **Step 2: Write `WhisperTranscriber`**

```swift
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
                // -nt: no timestamps, -otxt off (we read stdout), -l en, -np: no prints
                p.arguments = ["-m", modelPath, "-f", wavPath, "-nt", "-l", "en", "-np"]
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
```

- [ ] **Step 3: Build**

Run: `swift build 2>&1 | tail -3`
Expected: `Build complete!`

- [ ] **Step 4: Manual smoke (if whisper installed)**

```bash
say -o /tmp/h.aiff "open dashboard"; afconvert /tmp/h.aiff -d LEI16 -f WAVE -c 1 -r 16000 /tmp/h.wav 2>/dev/null
whisper-cli -m "$HOME/Library/Application Support/Helm/voice/ggml-large-v3-turbo.bin" -f /tmp/h.wav -nt -np 2>/dev/null
```
Expected: prints "open dashboard" (skip if whisper not yet installed — covered by Settings status in Task 14).

- [ ] **Step 5: Commit**

```bash
git add Sources/Helm/Voice/WavFile.swift Sources/Helm/Voice/WhisperTranscriber.swift
git commit -m "feat(voice): WAV writer + whisper.cpp transcriber"
```

---

## Task 8: `PiperSynthesizer` (Helm)

**Files:**
- Create: `Sources/Helm/Voice/PiperSynthesizer.swift`

- [ ] **Step 1: Write the implementation** (text → piper → WAV → AVAudioPlayer; cancellable)

```swift
// Sources/Helm/Voice/PiperSynthesizer.swift
import Foundation
import AVFoundation

/// Speaks text via Piper (subprocess → WAV) and AVAudioPlayer. `cancel()` stops
/// playback immediately (barge-in). Falls back to AVSpeechSynthesizer if Piper
/// is unavailable.
final class PiperSynthesizer: NSObject, Synthesizing {
    let piperPath: String?
    let voicePath: String?
    private var player: AVAudioPlayer?
    private let fallback = AVSpeechSynthesizer()

    init(piperPath: String?, voicePath: String?) {
        self.piperPath = piperPath; self.voicePath = voicePath
    }

    func speak(_ text: String) async {
        guard let piperPath, let voicePath else { speakFallback(text); return }
        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("helm-tts-\(UUID().uuidString).wav")
        let ok: Bool = await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: piperPath)
                p.arguments = ["-m", voicePath, "-f", outURL.path]
                let stdin = Pipe(); p.standardInput = stdin
                p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
                do { try p.run() } catch { cont.resume(returning: false); return }
                stdin.fileHandleForWriting.write(Data(text.utf8))
                try? stdin.fileHandleForWriting.close()
                p.waitUntilExit()
                cont.resume(returning: p.terminationStatus == 0)
            }
        }
        guard ok, let data = try? Data(contentsOf: outURL) else { speakFallback(text); return }
        try? FileManager.default.removeItem(at: outURL)
        await MainActor.run {
            self.player = try? AVAudioPlayer(data: data)
            self.player?.play()
        }
    }

    func cancel() {
        player?.stop(); player = nil
        if fallback.isSpeaking { fallback.stopSpeaking(at: .immediate) }
    }

    private func speakFallback(_ text: String) {
        let u = AVSpeechUtterance(string: text)
        fallback.speak(u)
    }
}
```

- [ ] **Step 2: Build**

Run: `swift build 2>&1 | tail -3`
Expected: `Build complete!`

- [ ] **Step 3: Commit**

```bash
git add Sources/Helm/Voice/PiperSynthesizer.swift
git commit -m "feat(voice): Piper TTS with AVSpeechSynthesizer fallback + barge-in cancel"
```

---

## Task 9: `OllamaIntentParser` (Helm)

**Files:**
- Create: `Sources/Helm/Voice/OllamaIntentParser.swift`

Uses Ollama if reachable, else `IntentGrammar`. Even when Ollama is used, the
result is re-normalized through `IntentGrammar` for app-command shapes to keep
one source of truth; the LLM mainly disambiguates command-vs-prompt for fuzzy
phrasings.

- [ ] **Step 1: Write the implementation**

```swift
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
```

- [ ] **Step 2: Build**

Run: `swift build 2>&1 | tail -3`
Expected: `Build complete!`

- [ ] **Step 3: Commit**

```bash
git add Sources/Helm/Voice/OllamaIntentParser.swift
git commit -m "feat(voice): Ollama intent parser with grammar source-of-truth"
```

---

## Task 10: `AudioCapture` + energy VAD (Helm)

**Files:**
- Create: `Sources/Helm/Voice/AudioCapture.swift`

Captures mic at 16 kHz mono, exposes a rolling buffer for the wake detector, and
can record one utterance ending on silence (energy-based VAD).

- [ ] **Step 1: Write the implementation**

```swift
// Sources/Helm/Voice/AudioCapture.swift
import Foundation
import AVFoundation

/// Mic capture at 16 kHz mono. Provides (a) a callback of recent RMS+samples for
/// the wake detector and (b) `recordUtterance()` that returns samples once the
/// speaker goes quiet.
final class AudioCapture {
    private let engine = AVAudioEngine()
    private let targetRate: Double = 16000
    private var converter: AVAudioConverter?
    private var onFrames: (([Int16], Float) -> Void)?

    private let lock = NSLock()
    private var recording = false
    private var recorded: [Int16] = []
    private var silenceFrames = 0
    private var voicedFrames = 0
    private var utteranceCont: CheckedContinuation<[Int16], Never>?

    /// dBFS-ish energy threshold (RMS of Int16). Tunable.
    private let voiceThreshold: Float = 500
    private let silenceTimeoutFrames = 18   // ~ (frames * bufferDur) of silence to end
    private let maxUtteranceFrames = 600

    func start(onFrames: @escaping ([Int16], Float) -> Void) throws {
        self.onFrames = onFrames
        let input = engine.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        let outFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: targetRate,
                                      channels: 1, interleaved: true)!
        converter = AVAudioConverter(from: inFormat, to: outFormat)
        input.installTap(onBus: 0, bufferSize: 1024, format: inFormat) { [weak self] buffer, _ in
            self?.handle(buffer, outFormat: outFormat)
        }
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    /// Records until silence; returns the captured 16 kHz samples.
    func recordUtterance() async -> [Int16] {
        await withCheckedContinuation { cont in
            lock.lock()
            recorded.removeAll(); silenceFrames = 0; voicedFrames = 0
            recording = true; utteranceCont = cont
            lock.unlock()
        }
    }

    private func handle(_ buffer: AVAudioPCMBuffer, outFormat: AVAudioFormat) {
        guard let converter else { return }
        let cap = AVAudioFrameCount(outFormat.sampleRate * Double(buffer.frameLength) /
                                    buffer.format.sampleRate) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: cap) else { return }
        var err: NSError?
        converter.convert(to: out, error: &err) { _, status in
            status.pointee = .haveData; return buffer
        }
        guard err == nil, let ch = out.int16ChannelData else { return }
        let n = Int(out.frameLength)
        var samples = [Int16](repeating: 0, count: n)
        for i in 0..<n { samples[i] = ch[0][i] }
        let rms = rms(samples)

        onFrames?(samples, rms)

        lock.lock()
        if recording {
            recorded.append(contentsOf: samples)
            if rms > voiceThreshold { voicedFrames += 1; silenceFrames = 0 }
            else if voicedFrames > 0 { silenceFrames += 1 }
            let done = (silenceFrames >= silenceTimeoutFrames && voicedFrames > 0)
                || recorded.count > Int(targetRate) * 20   // 20s hard cap
            if done {
                recording = false
                let result = recorded
                let cont = utteranceCont; utteranceCont = nil
                lock.unlock()
                cont?.resume(returning: result)
                return
            }
        }
        lock.unlock()
        _ = maxUtteranceFrames
    }

    private func rms(_ s: [Int16]) -> Float {
        guard !s.isEmpty else { return 0 }
        var acc: Float = 0
        for v in s { let f = Float(v); acc += f * f }
        return (acc / Float(s.count)).squareRoot()
    }
}
```

- [ ] **Step 2: Build**

Run: `swift build 2>&1 | tail -3`
Expected: `Build complete!`

- [ ] **Step 3: Commit**

```bash
git add Sources/Helm/Voice/AudioCapture.swift
git commit -m "feat(voice): AVAudioEngine 16kHz capture + energy VAD utterance recorder"
```

---

## Task 11: `WakeWordDetector` (Helm)

**Files:**
- Create: `Sources/Helm/Voice/WakeWordDetector.swift`

Accumulates ~1.5 s of voiced audio, transcribes with the tiny model, and fires
when the text contains "helm" (preceded by "hey"/"ok" or alone).

- [ ] **Step 1: Write the implementation**

```swift
// Sources/Helm/Voice/WakeWordDetector.swift
import Foundation

/// Rolling wake-word spotter using the tiny whisper model on short voiced windows.
final class WakeWordDetector {
    private let transcriber: Transcribing
    private let sampleRate = 16000
    private var window: [Int16] = []
    private let lock = NSLock()
    private var checking = false
    var onWake: (() -> Void)?
    private let voiceThreshold: Float = 500

    init(transcriber: Transcribing) { self.transcriber = transcriber }

    /// Feed frames from AudioCapture. Keeps ~1.5s of recent audio; when a voiced
    /// window fills, checks it for the wake phrase.
    func feed(_ samples: [Int16], rms: Float) {
        lock.lock()
        window.append(contentsOf: samples)
        let maxLen = sampleRate * 2
        if window.count > maxLen { window.removeFirst(window.count - maxLen) }
        let ready = window.count >= sampleRate * 1 && rms < voiceThreshold && !checking
        let snapshot = ready ? window : []
        if ready { checking = true; window.removeAll() }
        lock.unlock()
        guard ready else { return }

        Task.detached { [weak self] in
            guard let self else { return }
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("helm-wake-\(UUID().uuidString).wav")
            WavFile.write(samples: snapshot, sampleRate: self.sampleRate, to: url)
            let text = await self.transcriber.transcribe(wavPath: url.path).lowercased()
            try? FileManager.default.removeItem(at: url)
            self.lock.lock(); self.checking = false; self.lock.unlock()
            if Self.isWake(text) { await MainActor.run { self.onWake?() } }
        }
    }

    static func isWake(_ text: String) -> Bool {
        let t = text.replacingOccurrences(of: ",", with: " ")
        return t.contains("hey helm") || t.contains("ok helm")
            || t.contains("hey helmet") || t.contains("a helm")
            || (t.contains("helm") && t.split(separator: " ").count <= 3)
    }
}
```

- [ ] **Step 2: Add a small test for `isWake`**

```swift
// Tests/HelmCoreTests/... NOT applicable (Helm target). Add an inline app test instead:
// Sources/Helm/Voice/WakeWordDetector.swift already pure for isWake — verify by build.
```
(Skip a unit test here — `isWake` is trivial and lives in the app target; covered by manual smoke.)

- [ ] **Step 3: Build**

Run: `swift build 2>&1 | tail -3`
Expected: `Build complete!`

- [ ] **Step 4: Commit**

```bash
git add Sources/Helm/Voice/WakeWordDetector.swift
git commit -m "feat(voice): tiny-whisper wake-word spotter for 'hey helm'"
```

---

## Task 12: `TranscriptSpeaker` (Helm)

**Files:**
- Create: `Sources/Helm/Voice/TranscriptSpeaker.swift`

Polls the active session's transcript file; speaks newly appended assistant lines.

- [ ] **Step 1: Write the implementation**

```swift
// Sources/Helm/Voice/TranscriptSpeaker.swift
import Foundation
import HelmCore

/// Watches a transcript .jsonl and speaks each new assistant message's text.
final class TranscriptSpeaker {
    private let synthesizer: Synthesizing
    private var timer: Timer?
    private var path: String?
    private var lastLineCount = 0
    private(set) var lastSpoken: String?

    init(synthesizer: Synthesizing) { self.synthesizer = synthesizer }

    /// Start speaking new assistant lines from `transcriptPath` (skips existing).
    @MainActor func start(transcriptPath: String) {
        stop()
        path = transcriptPath
        lastLineCount = currentLines().count   // don't replay history
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    @MainActor func stop() { timer?.invalidate(); timer = nil; path = nil }

    func repeatLast() {
        if let lastSpoken { Task { await synthesizer.speak(lastSpoken) } }
    }

    private func currentLines() -> [String] {
        guard let path, let content = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return content.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    }

    private func tick() {
        let lines = currentLines()
        guard lines.count > lastLineCount else { return }
        let newLines = lines[lastLineCount...]
        lastLineCount = lines.count
        for line in newLines {
            if let text = SpeakableText.fromAssistantJSONLine(line) {
                lastSpoken = text
                Task { await synthesizer.speak(text) }
            }
        }
    }
}
```

- [ ] **Step 2: Build**

Run: `swift build 2>&1 | tail -3`
Expected: `Build complete!`

- [ ] **Step 3: Commit**

```bash
git add Sources/Helm/Voice/TranscriptSpeaker.swift
git commit -m "feat(voice): speak new assistant transcript lines aloud"
```

---

## Task 13: `VoiceController` + `AppState` wiring (Helm)

**Files:**
- Create: `Sources/Helm/Voice/VoiceController.swift`
- Modify: `Sources/Helm/AppState.swift` (add `activeSessionIO()`, `voice` instance, enable/disable)

- [ ] **Step 1: Add `activeSessionIO()` to AppState**

In `AppState.swift`, add near the other session helpers:

```swift
    /// The SessionIO for the currently selected project's active terminal, if any.
    func activeSessionIO() -> SessionIO? {
        guard let project = selectedProject,
              let tabID = selectedTerminal[project.id] else { return nil }
        return terminals.sessionIO(for: tabID)
    }

    /// Recent terminal output of the active session (ANSI-stripped) for prompt detection.
    func activeRecentOutput() -> String {
        activeSessionIO()?.recentText() ?? ""
    }
```

(If `selectedTerminal`/`selectedProject` names differ in the current file, use the
existing equivalents — they are defined in the Sessions section.)

- [ ] **Step 2: Add `recentText()` to `SessionIO`**

In `SessionIO.swift`, expose the ring buffer as text (ANSI stripped):

```swift
    /// Recent PTY output as text (ANSI escape codes removed), for prompt detection.
    func recentText(maxBytes: Int = 8192) -> String {
        lock.lock(); let bytes = Array(ring.suffix(maxBytes)); lock.unlock()
        let raw = String(decoding: bytes, as: UTF8.self)
        return UsageReport.stripANSI(raw)   // reuse existing ANSI stripper
    }
```

(If `UsageReport.stripANSI` is not accessible, copy the small regex used there into
a `HelmCore` helper `ANSI.strip(_:)` and call that.)

- [ ] **Step 3: Write `VoiceController`**

```swift
// Sources/Helm/Voice/VoiceController.swift
import Foundation
import Observation
import HelmCore

@MainActor
@Observable
final class VoiceController {
    enum State: String { case off, idle, listening, transcribing, working, speaking }
    private(set) var state: State = .off
    private(set) var lastHeard: String = ""
    private(set) var statusMessage: String = ""

    private weak var app: AppState?
    private let capture = AudioCapture()
    private var wake: WakeWordDetector?
    private var transcriber: Transcribing?
    private var intent: IntentParsing?
    private var synth: (Synthesizing)?
    private var speaker: TranscriptSpeaker?

    init(app: AppState) { self.app = app }

    /// Wires up models and starts listening. Safe to call when already on.
    func enable() {
        guard state == .off else { return }
        guard let whisper = VoiceModels.whisperCLI,
              let model = VoiceModels.whisperModel else {
            statusMessage = "Install whisper.cpp + the large-v3-turbo model (see Settings)."
            return
        }
        let big = WhisperTranscriber(cliPath: whisper, modelPath: model)
        let tiny = VoiceModels.whisperTinyModel.map { WhisperTranscriber(cliPath: whisper, modelPath: $0) } ?? big
        transcriber = big
        intent = OllamaIntentParser(useOllama: VoiceModels.ollamaReachable)
        let s = PiperSynthesizer(piperPath: VoiceModels.piperCLI, voicePath: VoiceModels.piperVoice)
        synth = s
        speaker = TranscriptSpeaker(synthesizer: s)

        let wake = WakeWordDetector(transcriber: tiny)
        wake.onWake = { [weak self] in Task { await self?.onWake() } }
        self.wake = wake

        do {
            try capture.start { [weak self] samples, rms in
                guard let self else { return }
                if self.state == .idle { self.wake?.feed(samples, rms: rms) }
            }
            state = .idle
            statusMessage = VoiceModels.ollamaReachable ? "Listening — say 'Hey Helm'." :
                "Listening (grammar mode) — say 'Hey Helm'."
            startSpeakingActiveTranscript()
        } catch {
            statusMessage = "Mic unavailable: \(error.localizedDescription)"
        }
    }

    func disable() {
        capture.stop(); synth?.cancel(); speaker?.stop()
        state = .off; statusMessage = ""
    }

    /// Call when the active session changes so read-aloud follows it.
    func startSpeakingActiveTranscript() {
        if let path = app?.activeTranscriptPath() { speaker?.start(transcriptPath: path) }
    }

    private func onWake() async {
        guard state == .idle else { return }
        synth?.cancel()                 // barge-in
        state = .listening
        let samples = await capture.recordUtterance()
        state = .transcribing
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("helm-utt-\(UUID().uuidString).wav")
        WavFile.write(samples: samples, sampleRate: 16000, to: url)
        let text = await (transcriber?.transcribe(wavPath: url.path) ?? "")
        try? FileManager.default.removeItem(at: url)
        lastHeard = text
        guard !text.isEmpty else { state = .idle; return }
        state = .working
        let voiceIntent = await (intent?.parse(text) ?? IntentGrammar.parse(text))
        await route(voiceIntent)
        state = .idle
    }

    private func route(_ intent: VoiceIntent) async {
        guard let app else { return }
        switch intent {
        case .none:
            break
        case .app(let cmd):
            await runApp(cmd, app: app)
        case .prompt(let text):
            if let io = app.activeSessionIO() { io.writeRemote(text + "\r") }
            else { statusMessage = "No active session — say 'chat with Oscar'." }
        case .answer(let answer):
            let output = app.activeRecentOutput()
            if let st = PromptStateDetector.detect(output),
               let seq = AnswerKeys.sequence(for: answer, in: st),
               let io = app.activeSessionIO() {
                io.writeRemote(seq)
            } else {
                statusMessage = "I don't see a question to answer."
            }
        }
    }

    private func runApp(_ cmd: AppCommand, app: AppState) async {
        switch cmd {
        case .newSpace(let name):
            _ = app.remoteCreateSpace(name: name, symbol: nil)
        case .addProject(let path):
            // Add to the currently selected space if any; report otherwise.
            if let spaceID = app.selectedSpaceID() { _ = app.remoteAddProject(spaceID: spaceID, path: path, name: nil) }
            else { statusMessage = "Open a space first." }
        case .openProject(let name):
            if let p = app.findProject(named: name) { app.select(project: p); startSpeakingActiveTranscript() }
            else { statusMessage = "No project named \(name)." }
        case .openSpace(let name):
            if let id = app.findSpaceID(named: name) { app.selection = .space(id) }
            else { statusMessage = "No space named \(name)." }
        case .openDashboard:
            app.selection = .dashboard
        case .openOscar:
            app.selectAssistant(); startSpeakingActiveTranscript()
        case .startSession:
            if let p = app.selectedProject { app.startNewSession(project: p); startSpeakingActiveTranscript() }
            else { statusMessage = "Open a project first." }
        case .stopReading:
            synth?.cancel()
        case .repeatLast:
            speaker?.repeatLast()
        }
    }
}
```

- [ ] **Step 4: Add the small AppState lookup helpers used above**

In `AppState.swift`:

```swift
    func selectedSpaceID() -> String? {
        if case .space(let id) = selection { return id }
        if let p = selectedProject, let s = workspace.space(forProjectID: p.id) { return s.id }
        return nil
    }
    func findProject(named name: String) -> Project? {
        let n = name.lowercased()
        return workspace.spaces.flatMap { $0.projects }.first { $0.name.lowercased() == n }
    }
    func findSpaceID(named name: String) -> String? {
        let n = name.lowercased()
        return workspace.spaces.first { $0.name.lowercased() == n }?.id
    }
    func activeTranscriptPath() -> String? {
        guard let project = selectedProject, let tabID = selectedTerminal[project.id] else { return nil }
        return project.transcriptDirectory.appendingPathComponent("\(tabID).jsonl").path
    }
    var voice: VoiceController {
        if let v = _voice { return v }
        let v = VoiceController(app: self); _voice = v; return v
    }
```

And add the stored property near the top of `AppState`:

```swift
    private var _voice: VoiceController?
```

(Adjust `workspace.space(forProjectID:)`, `transcriptDirectory`, and `remoteCreateSpace`/`remoteAddProject` to the exact existing signatures — all already exist in the codebase.)

- [ ] **Step 5: Build**

Run: `swift build 2>&1 | tail -4`
Expected: `Build complete!` (fix any signature mismatches against the real AppState/SessionIO).

- [ ] **Step 6: Run the full test suite**

Run: `swift test 2>&1 | tail -2`
Expected: `Executed 6X tests, with 0 failures` (46 baseline + the new core tests).

- [ ] **Step 7: Commit**

```bash
git add Sources/Helm/Voice/VoiceController.swift Sources/Helm/AppState.swift Sources/Helm/SessionIO.swift
git commit -m "feat(voice): VoiceController pipeline + AppState/SessionIO wiring"
```

---

## Task 14: Settings UI + mic permission (Helm)

**Files:**
- Modify: `Sources/Helm/Views/SettingsView.swift`
- Modify: `scripts/bundle.sh` (Info.plist `NSMicrophoneUsageDescription`)

- [ ] **Step 1: Add the Voice section to SettingsView**

Add a section (mirroring the existing Remote section's style):

```swift
// Inside SettingsView's body, a new section:
Section("Voice") {
    Toggle("Enable voice control", isOn: Binding(
        get: { app.voice.state != .off },
        set: { on in on ? app.voice.enable() : app.voice.disable() }))
    if app.voice.state != .off {
        HStack { Text("Status"); Spacer(); Text(app.voice.state.rawValue).foregroundStyle(.secondary) }
        if !app.voice.lastHeard.isEmpty {
            HStack { Text("Heard"); Spacer(); Text(app.voice.lastHeard).foregroundStyle(.secondary) }
        }
    }
    if !app.voice.statusMessage.isEmpty {
        Text(app.voice.statusMessage).font(.footnote).foregroundStyle(.secondary)
    }
    // Component availability
    LabeledContent("whisper.cpp", value: VoiceModels.whisperCLI == nil ? "missing" : "ok")
    LabeledContent("model", value: VoiceModels.whisperModel == nil ? "missing" : "ok")
    LabeledContent("Piper TTS", value: VoiceModels.piperCLI == nil ? "missing (uses system voice)" : "ok")
    LabeledContent("Ollama", value: VoiceModels.ollamaReachable ? "ok" : "off (grammar mode)")
    Text("Place models in ~/Library/Application Support/Helm/voice/ (ggml-large-v3-turbo.bin, ggml-tiny.en.bin, en_US-amy-medium.onnx). Install whisper-cli and piper via Homebrew.")
        .font(.footnote).foregroundStyle(.secondary)
}
```

(Match `@Environment(AppState.self) private var app` usage already in `SettingsView`.)

- [ ] **Step 2: Add mic permission to the bundled Info.plist**

In `scripts/bundle.sh`, find the Info.plist heredoc and add inside `<dict>`:

```xml
	<key>NSMicrophoneUsageDescription</key>
	<string>Helm uses the microphone for hands-free voice control.</string>
```

- [ ] **Step 3: Build + bundle**

Run: `swift build 2>&1 | tail -2 && ./scripts/bundle.sh release 2>&1 | tail -2`
Expected: `Build complete!` and `✓ Built …/Helm.app`.

- [ ] **Step 4: Verify the plist key landed**

Run: `/usr/libexec/PlistBuddy -c "Print :NSMicrophoneUsageDescription" Helm.app/Contents/Info.plist`
Expected: prints the usage string.

- [ ] **Step 5: Commit**

```bash
git add Sources/Helm/Views/SettingsView.swift scripts/bundle.sh
git commit -m "feat(voice): Settings section + microphone usage description"
```

---

## Task 15: Manual smoke + install

**Files:** none (verification only).

- [ ] **Step 1: Install prerequisites (one-time, document in README)**

```bash
brew install whisper-cpp piper-tts || true
mkdir -p "$HOME/Library/Application Support/Helm/voice"
# Download ggml-large-v3-turbo.bin, ggml-tiny.en.bin (whisper.cpp models) and a Piper voice
# (en_US-amy-medium.onnx + .json) into that folder.
# Optional: `ollama pull qwen2.5:3b` for natural-language commands.
```

- [ ] **Step 2: Install + launch**

Run: `./scripts/install.sh && open -a Helm`
Then: Settings → Voice → Enable voice control → grant mic permission. Status should read "Listening".

- [ ] **Step 3: Exercise the flows (check each)**
  - [ ] "Hey Helm, open dashboard" → dashboard shown.
  - [ ] "Hey Helm, chat with Oscar" → Oscar session opens.
  - [ ] "Hey Helm, refactor this function" → text sent to the active session.
  - [ ] At a permission prompt: "Hey Helm, yes" → option 1 selected.
  - [ ] Read-aloud speaks Claude's reply; "Hey Helm, stop reading" interrupts.

- [ ] **Step 4: Final commit + push (only if the user asks to push)**

```bash
git add -A && git commit -m "docs: voice control prerequisites in README" --allow-empty
# git push -u origin feat/voice-control   # only when the user approves
```

---

## Self-Review

**Spec coverage:**
- Wake word → Task 11. STT → Task 7. VAD/endpoint → Task 10. Intent (Ollama+grammar) → Tasks 2, 9. App actions → Task 13. Prompt dictation → Task 13. Answer interactive prompts → Tasks 3, 4, 13. Read-aloud (transcript-driven, skip code/tools) → Tasks 5, 12. Barge-in → Tasks 8, 13. Settings/status + packaging + mic permission → Tasks 6, 14. Privacy (local) → inherent (subprocess/localhost). Phase 2 explicitly out of scope. ✅
- Silero VAD and openWakeWord from the spec are implemented as the simpler energy-VAD + tiny-whisper variants (spec lists them as the upgrade path / "start here"); noted in Tasks 10–11. ✅

**Placeholder scan:** No TBD/TODO; every code step has full code. Tasks that reference existing APIs (`remoteCreateSpace`, `selectedTerminal`, `transcriptDirectory`, `UsageReport.stripANSI`, `workspace.space(forProjectID:)`) call out to verify exact signatures during implementation — these all exist in the current codebase.

**Type consistency:** `VoiceIntent`/`AppCommand`/`PromptAnswer` (Task 1) are used identically in Tasks 2, 9, 13. `ClaudePromptState` (Task 3) is consumed by `AnswerKeys` (Task 4) and `VoiceController` (Task 13) with matching `kind`/`optionCount`. Protocols `Transcribing`/`Synthesizing`/`IntentParsing` (Task 6) match their implementations (Tasks 7, 8, 9) and consumers (Tasks 11, 12, 13). `WavFile.write(samples:sampleRate:to:)` signature consistent across Tasks 7, 11, 13.
