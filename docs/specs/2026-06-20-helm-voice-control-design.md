# Helm Voice Control — Design Spec

**Date:** 2026-06-20
**Status:** Approved (design) — pending implementation plan

## Goal

Control Helm and Claude Code hands-free by voice, and have Claude's replies read
aloud — so you can work away from the keyboard. The **voice layer is 100%
open-source and local** (no cloud speech). Claude Code remains the engine that
does the actual work (out of scope to replace).

A user can, by speaking:
- Manage the workspace: "new space called Banking", "add project ~/work/api", "open Oscar", "go to dashboard".
- Dictate prompts to the active Claude session.
- Answer Claude's interactive prompts: "yes" / "approve" / "option 2" / "cancel".
- Hear Claude's responses spoken aloud, and interrupt by speaking (barge-in).

All triggered hands-free by the wake word **"Hey Helm"**.

## Scope

- **Phase 1 (this spec's focus): macOS app.** Fully local OSS pipeline.
- **Phase 2 (outlined): phone (PWA).** The phone streams mic audio to the Mac
  over the existing remote WebSocket and plays back TTS audio — keeps everything
  OSS/local (no browser cloud speech). Built after Phase 1.

### Non-goals (YAGNI)
- Replacing Claude with a local coding model.
- Multi-language UI commands (English first; STT itself can be multilingual later).
- Speaker identification / multi-user.
- Voice control of arbitrary terminal TUIs beyond Claude's prompt patterns.

## Open-source components (all local, Apple-Silicon)

| Job | Choice | License | Integration |
|-----|--------|---------|-------------|
| STT (commands/prompts) | **whisper.cpp** `large-v3-turbo` | MIT | Bundled binary + model; invoked on captured utterance audio. |
| Wake word "Hey Helm" | **VAD-gated tiny-whisper phrase match** (`tiny.en`) | MIT | Start here (no training). Upgrade path: trained **openWakeWord** model (Apache-2.0). |
| Voice activity / endpointing | **Silero VAD** | MIT | Detects utterance start/stop after wake word. |
| TTS (read-aloud) | **Piper** (default) | MIT | Bundled binary + voice; instant. Switchable to **Kokoro-82M** (Apache-2.0) for higher quality. |
| Intent routing | **Qwen2.5-3B** via **Ollama** (default) | Apache-2.0 | Auto-detected; if Ollama absent, fall back to a built-in **grammar** for the fixed command set. |

Models/binaries are downloaded on first enable (like the existing xterm/vis-network
vendoring) and cached under Application Support; the app degrades gracefully if a
component is missing (clear status in Settings).

## Architecture — `VoiceController` (new, in the `Helm` target)

A `@MainActor @Observable` coordinator owning the audio pipeline, mirroring how
`AppState` coordinates the app. Submodules (each independently testable; pure
logic in `HelmCore` where possible):

```
AudioCapture (AVAudioEngine, 16kHz mono)
  └─▶ WakeWordDetector ──(triggered)──▶ Endpointer (Silero VAD)
        └─▶ SpeechTranscriber (whisper.cpp)  ──text──▶ CommandRouter
              CommandRouter ─▶ IntentParser (Ollama/Qwen | grammar) ─▶ VoiceIntent
                 ├─ .app(action)      ─▶ AppState (addSpace/addProject/select/startSession/…)
                 ├─ .prompt(text)     ─▶ SessionIO.writeRemote(text + "\r")  (active session)
                 └─ .answer(choice)   ─▶ SessionIO.writeRemote(key sequence)  (when a prompt is detected)

TranscriptSpeaker (watches active session transcript)
  └─ new assistant text ─▶ SpeechSynthesizer (Piper/Kokoro) ─▶ output  (barge-in cancels)
```

### Where it plugs into existing code
- **App actions** already exist on `AppState`: `addSpace`, `addProject`, `select(project:)`, `selectAssistant` (Oscar), `startNewSession`, navigation via `selection`.
- **Prompt/answer input** reuses `SessionIO.writeRemote(_:)` (the PTY path already used by the phone) and the key sequences from the PWA key bar (`\r`, `\x1b[A/B`, digits, `\x1b`, `\x03`).
- **Read-aloud source** is the **JSONL transcript** via `TranscriptParser` (already parses assistant text vs thinking/tool_use), not the raw terminal — so we speak clean prose and skip code/tool noise.

## Data flow & modes

1. **Idle:** AudioCapture runs; WakeWordDetector listens for "Hey Helm" on short VAD-gated windows (low CPU).
2. **Wake:** on match, a chime + visual indicator; Endpointer captures the following utterance until silence.
3. **Transcribe:** whisper.cpp → text.
4. **Route** (CommandRouter):
   - IntentParser classifies into `VoiceIntent`:
     - `app(action, args)` — workspace/navigation commands.
     - `prompt(text)` — "tell Claude to …" / explicit dictation → send to the **active session**.
     - `answer(choice)` — yes/no/option-N/cancel, **only honored when a prompt is detected** (see below); otherwise treated as a prompt.
   - Ambiguity rule: app-commands require a recognized verb+object from the schema; everything else defaults to `prompt` to the active session.
5. **Execute** and give brief spoken confirmation for app actions ("Created space Banking").

### Detecting Claude's interactive prompts
A `PromptState` detector inspects recent terminal output / transcript for Claude's
known prompt shapes (e.g. lines like `❯ 1. Yes`, "Enter to confirm · Esc to cancel",
the trust-folder prompt). When active, `answer` intents map: yes→`1`/Enter,
no→last option/Esc, "option N"→`N`, cancel→`Esc`, up/down→arrows. When not active,
those words are dictated as prompt text. Best-effort; conservative (when unsure,
do nothing and say "I don't see a question to answer").

## Reading Claude aloud (`TranscriptSpeaker`)
- Subscribes to the active session's transcript updates (existing watcher).
- For each **new assistant message**, extract `text` blocks; **skip** `thinking`,
  `tool_use`, and fenced code blocks (optionally say "shared a code block").
- Queue + speak via Piper/Kokoro. **Barge-in:** any wake/VAD speech cancels playback.
- Toggle in Settings and by voice ("stop reading" / "read that again").

## UI / Settings
- **Voice section in Settings:** master toggle, wake-word on/off, voice picker
  (Piper voices / Kokoro), read-aloud toggle, intent backend (Ollama/grammar),
  component status (whisper/TTS/Ollama present?), download buttons, mic device.
- **Menu-bar / window indicator:** idle / listening / transcribing / speaking, plus
  the last recognized command (so failures are visible).
- A push-to-talk hotkey is added too (cheap, and a reliable fallback to the wake word).

## Packaging & prerequisites
- whisper.cpp + Piper as **bundled binaries** (or first-run download), models cached
  in `~/Library/Application Support/Helm/voice/`.
- Ollama is **optional/auto-detected**; without it, the grammar router handles the
  fixed command set (workspace + navigation + answers) and free text → prompt.
- Mic permission (NSMicrophoneUsageDescription) added to Info.plist.

## Error handling & fallbacks
- Missing component → feature disabled with a clear Settings message; never crash.
- STT empty/low-confidence → no action + soft "didn't catch that".
- No active session for a `prompt`/`answer` → say so (or offer to start Oscar).
- All processing local; only Claude's own API calls leave the machine (privacy note in Settings).

## Testing strategy
- **HelmCore (pure, unit-tested):** `IntentParser` grammar (utterance → `VoiceIntent`),
  `PromptState` detection (sample terminal/transcript snippets → expected prompt
  shape), transcript→speakable-text extraction (skips thinking/tool/code), key-sequence
  mapping for answers.
- **App-level (manual / scripted):** wake→STT→action happy paths; barge-in; read-aloud
  on a real session. Audio/model I/O is mocked behind protocols so routing logic is
  testable without a mic.

## Phase 2 — phone (outline)
- PWA captures mic audio (MediaRecorder/AudioWorklet) and streams it over a new
  `/ws/voice` to the Mac, which runs the **same** whisper/VAD/router pipeline.
- Mac streams TTS audio back to the PWA for playback.
- Wake word can run on-device-lite in the browser or be push-to-talk on the phone.
- Reuses Phase 1's `VoiceController`; the phone is just another audio transport.

## Risks / open questions
- Custom "Hey Helm" wake word accuracy with the tiny-whisper approach vs. training
  an openWakeWord model (start simple, measure, upgrade if false-trigger rate is high).
- Reliable detection of Claude's prompt states across CLI versions (pattern-based;
  may need updates).
- Latency budget on Apple Silicon (target < ~2s wake→action; mitigate with small
  models for wake/intent and turbo whisper for the utterance).
- Embedding/licensing of bundled binaries in `Helm.app`.
```
