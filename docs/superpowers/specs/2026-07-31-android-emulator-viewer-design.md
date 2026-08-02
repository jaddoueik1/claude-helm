# Embedded Android emulator viewer — Phase 2

**Date:** 2026-07-31
**Status:** Approved (design)
**Parent:** Phase 2 of a two-phase feature, gated on
[`2026-07-31-android-ios-platform-detection-design.md`](./2026-07-31-android-ios-platform-detection-design.md)
(Phase 1 — shipped). iOS Simulator support is a deliberately separate follow-up spec, designed after
this one ships (see Non-goals).

## Problem

Phase 1 lets Helm know a project is an Android app. This phase lets you actually run and interact
with that app's emulator from inside Helm, instead of switching to a separate Android Studio window
or a terminal `emulator`/`adb` invocation.

## Scope

- A new "Emulator" tab in the project detail view, visible only for projects Phase 1 detected as
  Android.
- Discover the Android SDK (`adb`, `emulator` binaries), with a Settings override.
- List AVDs, boot one from Helm, and wait for it to finish booting.
- Mirror the emulator's screen live inside the tab (screenshot polling, not smooth video).
- Forward taps, swipes, and typed text into the emulator.
- Stop the emulator from Helm.

## Non-goals (this phase)

- **iOS Simulator.** A separate follow-up spec. iOS's equivalent interactive-control tool (`idb`) is
  far less commonly installed than Android's `adb`, and mixing a fully-interactive Android experience
  with a possibly-view-only iOS one in a single spec would blur what "done" means for either. Ship a
  complete Android experience first.
- **True window embedding / screen capture (ScreenCaptureKit).** Considered and rejected in favor of
  talking to the emulator over ADB directly (the same mechanism `scrcpy` and Android Studio's embedded
  emulator use under the hood) — no macOS Screen Recording/Accessibility permission prompts, and it's
  robust to window management entirely.
- **H.264 video streaming.** `adb exec-out screenrecord` + a VideoToolbox decode pipeline would give a
  smooth, real-time picture, but is a substantial new subsystem (Annex-B parsing, a decompression
  session, frame delivery). Deferred; screenshot polling (~2 fps) is the accepted starting point.
- **Hardware button row** (Back/Home/Recents) and **volume controls**. Tap/swipe/text covers the large
  majority of app-testing interactions; buttons are a small, separable addition if ever needed.
- **Helm managing AVD creation/configuration.** Helm lists and boots existing AVDs; creating new ones
  is still Android Studio's/`avdmanager`'s job.
- **Configurable poll rate or resolution.** Fixed constants for this phase.

## Design

### 1. Tool discovery

New resolution functions in `AppState`, following the exact existing pattern used for
`graphifyPath`/`ngrokPath` (`Sources/Helm/AppState.swift:400-408`, run once from `bootstrap()` off the
main actor):

1. `$ANDROID_HOME` or `$ANDROID_SDK_ROOT` env var, if set and the directory exists.
2. Fallback: `~/Library/Android/sdk` (the default Android Studio install location on macOS).

From the resolved SDK root, `adb` = `<sdk>/platform-tools/adb`, `emulator` = `<sdk>/emulator/emulator`.
Stored as `androidSDKPath: String?` on `AppState`. `SettingsView` gets an "Android SDK path" override
field — a `TextField` + file picker + save, byte-for-byte the same UI pattern as the existing
`claudePath` override (`Sources/Helm/Views/SettingsView.swift:71-81`). When unresolved, the Emulator
tab shows "Android SDK not found — set its path in Settings," matching the existing "claude not
found" empty-state wording.

### 2. Per-project emulator state

A new `@Observable` `EmulatorController` class (`Sources/Helm/EmulatorController.swift`, app target —
it owns a live `Process` and a polling `Task`, so it belongs alongside `BrowserModel`/
`TerminalController`, not in the pure `HelmCore` target). `AppState` gets
`emulators: [UUID: EmulatorController]` keyed by project id, created lazily on first use — the same
shape as the existing `browsers: [UUID: BrowserModel]` (`AppState.swift:60`). Consequence: the
emulator keeps running when you switch tabs or projects, exactly like a live terminal session or the
browser pane already do, and — like a real emulator launched outside Helm — it keeps running even if
Helm quits; nothing auto-kills it.

```swift
@Observable
final class EmulatorController {
    enum BootState: Equatable {
        case notRunning
        case booting
        case ready
        case failed(String)
    }

    private(set) var bootState: BootState = .notRunning
    private(set) var currentFrame: CGImage?
    private(set) var deviceSize: (width: Int, height: Int)?

    func boot(avd: String, emulatorPath: String, adbPath: String) { ... }
    func stop() { ... }
    func tap(at point: CGPoint, in displaySize: CGSize) { ... }
    func swipe(from: CGPoint, to: CGPoint, in displaySize: CGSize) { ... }
    func typeText(_ text: String) { ... }
}
```

### 3. Boot sequence

1. `AndroidEmulatorService.listAVDs(emulatorPath:)` runs `emulator -list-avds`, parsed into `[String]`.
2. User picks one; `EmulatorController.boot(avd:)` launches
   `Process(emulatorPath, ["-avd", name])` as a detached background process (no PTY — the emulator
   isn't an interactive shell program) and sets `bootState = .booting`.
3. A polling loop runs `adb shell getprop sys.boot_completed` every ~2s until it reads `"1"`, then
   `bootState = .ready`.
4. Once ready, run `adb shell wm size` once to cache the device's real pixel resolution (needed for
   tap-coordinate mapping), then start the screen-mirroring loop (§4).

### 4. Screen mirroring

Every ~500ms (fixed constant — the accepted "simple but choppy" tradeoff), run
`adb exec-out screencap -p`, decode the PNG bytes into a `CGImage`, publish as
`EmulatorController.currentFrame`. This loop runs **only while the Emulator tab is the active tab**
for that project — it starts on tab focus and stops on tab blur (via `.onChange(of: app.detailTab)`
in the pane, calling `startMirroring()`/`stopMirroring()`) — the booted emulator process itself is
unaffected; only the polling (and its adb/CPU cost) pauses.

### 5. Input forwarding

All via `adb shell input ...`, argument-building as pure/testable functions on
`AndroidEmulatorService`, execution through the existing `ProcessRunner`:

- **Tap** — `.onTapGesture { location in ... }` on the mirrored `Image`, mapping the tap's view-space
  point to device pixels using the cached `wm size` resolution and the image's displayed frame size →
  `adb shell input tap <x> <y>`.
- **Swipe** — a `DragGesture`'s start/end points, mapped the same way →
  `adb shell input swipe <x1> <y1> <x2> <y2> <durationMs>`.
- **Text** — a small text field in the pane's toolbar (not an overlay on the mirror image itself —
  avoids fighting SwiftUI focus/keyboard routing on a plain `Image`); its contents are sent via
  `adb shell input text <escaped>` on submit. Documented limitation: `adb input text` is ASCII-only,
  no special keys.

### 6. UI integration

- New `AppState.DetailTab` case `.emulator` (symbol: `candybarphone`, i.e.
  `ProjectPlatform.android.symbolName` — visual consistency with Phase 1's badges).
- `ProjectDetailView`'s `tabBar` (currently `ForEach(AppState.DetailTab.allCases)`) changes to filter
  cases per-project: `.emulator` appears only when `project.detectedPlatforms?.contains(.android) ==
  true` — direct reuse of Phase 1's detection.
- New `Sources/Helm/Views/EmulatorPane.swift`, structured like `BrowserPane.swift`: empty state (SDK
  missing) → AVD picker (SDK found, nothing booted for this project) → booting progress → live mirror
  + toolbar (AVD name, text-input field, Stop button) once ready. Kept mounted across tab switches the
  same way `EditorTabView`/`BrowserPane` already are in `ProjectDetailView.content`.

## Edge cases

- **SDK not found** — Emulator tab (still shown, since it's gated on *project* platform, not SDK
  presence) renders the "set path in Settings" empty state instead of an AVD picker.
- **SDK found, no AVDs** — empty state: "No AVDs found — create one in Android Studio," with a
  Refresh button (re-runs `listAVDs`).
- **Emulator process exits unexpectedly** (crash, killed externally) — `EmulatorController` detects
  process termination (`Process.terminationHandler`) and resets to `bootState = .notRunning`, stopping
  the mirror loop; the pane falls back to the AVD picker.
- **`adb` briefly unavailable mid-poll** (e.g. device rebooting) — a single failed `screencap`/`getprop`
  call is treated as "no new frame this tick," not a hard failure; only a `Process.terminationHandler`
  firing on the emulator itself resets `bootState`.
- **Switching projects while an emulator is booted elsewhere** — unaffected; `emulators` is keyed by
  project id, so each project's emulator (if any) is independent, and only the active tab's mirror
  loop runs.
- **User quits Helm while an emulator is running** — the emulator process is not a child Helm needs to
  reap; it's left running, exactly like it would be if launched outside Helm.
- **Rescanning platform detection while an emulator is booted** — if a rescan removes `.android` from
  `detectedPlatforms` while the project's Emulator tab is open, the tab and pane disappear immediately
  (`ProjectDetailView.isAndroidProject`), and the underlying `EmulatorController` is stopped via a
  `.onChange(of: isAndroidProject)` hook — it does not keep running orphaned in the background.
- **Known limitation — device rotation.** `EmulatorController.deviceSize` is cached once at boot from
  `adb shell wm size` (the device's native/physical resolution) and does not update if the emulator is
  rotated afterward, while `currentFrame`'s pixel dimensions *do* reflect the live, possibly-rotated
  screencap. `AndroidEmulatorService.devicePoint(...)` letterboxes correctly against the live frame's
  aspect ratio, but its final scale-to-device-pixels step uses the stale, unrotated `deviceSize` — so
  taps/swipes on a rotated device can land at transposed/incorrect coordinates. Not fixed in Phase 2;
  a future fix would re-derive orientation per frame (e.g. re-run `wm size` alongside each screencap
  poll, or infer rotation from the live frame's aspect ratio vs. the cached portrait dimensions).

## Testing

**Unit-testable (`HelmCoreTests`, pure functions, no live process):**
- `AndroidEmulatorService.parseAVDList(_:)` — `emulator -list-avds` output → `[String]`.
- `AndroidEmulatorService.isBootCompleted(_:)` — `getprop` output → `Bool`.
- `AndroidEmulatorService.parseScreenSize(_:)` — `wm size` output (e.g.
  `"Physical size: 1080x2400"`) → `(width: Int, height: Int)`.
- Tap/swipe/text argument builders (e.g. `AndroidEmulatorService.tapArguments(x:y:) -> [String]`) —
  pure, no execution.
- SDK path candidate resolution — same style as the existing `ShellEnvironmentTests`.

**Not unit-testable, manual only:** the live boot/poll/mirror/input loop needs a real Android SDK with
at least one AVD installed and booted. This is a new manual-testing dependency beyond what Phase 1
needed — it must be verified on a machine with Android Studio's SDK set up (may need to happen outside
this environment if no SDK is installed here).

## Touch points (files)

- `Sources/HelmCore/Services/AndroidEmulatorService.swift` — new; pure parsing/argument-building.
- `Sources/Helm/EmulatorController.swift` — new; live process/polling/state owner.
- `Sources/Helm/Views/EmulatorPane.swift` — new; the SwiftUI view.
- `Sources/Helm/AppState.swift` — SDK path resolution, `emulators: [UUID: EmulatorController]`, new
  `.emulator` `DetailTab` case.
- `Sources/Helm/Views/ProjectDetailView.swift` — tab-bar filtering by `project.detectedPlatforms`,
  mounting `EmulatorPane` in `content`.
- `Sources/Helm/Views/SettingsView.swift` — Android SDK path override field.
- `Tests/HelmCoreTests/AndroidEmulatorServiceTests.swift` — new.
