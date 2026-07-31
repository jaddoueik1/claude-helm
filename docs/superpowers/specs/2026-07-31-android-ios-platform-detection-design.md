# Android/iOS project-type detection — Phase 1

**Date:** 2026-07-31
**Status:** Approved (design)
**Parent:** Phase 1 of a two-phase feature. Phase 2 (an embedded emulator/simulator viewer, gated on
the platform(s) detected here) is a separate spec, designed after this one ships.

## Problem

Helm manages arbitrary project directories but has no notion of what kind of app a project *is*. A
follow-up feature (an embedded Android emulator / iOS simulator view) needs to know, per project,
whether it's an Android app, an iOS app, both (React Native/Flutter/Expo-style repos), or neither —
before it can decide what to offer. This phase adds just the detection and its UI surfacing; no
emulator/simulator behavior yet.

## Scope

- A `ProjectPlatform` model (`android`, `ios`) and a detected set on `Project`.
- A pure, filesystem-only detection service (`PlatformDetectionService`) in `HelmCore`.
- Detection runs when a project is added, once as a startup backfill for projects saved before this
  feature existed, and on demand via a manual rescan action.
- Small UI surfacing: a platform badge in the project detail header and a matching glyph in the
  sidebar project row.

## Non-goals (this phase)

- Anything emulator/simulator related (launching, embedding, streaming, input forwarding) — Phase 2.
- Live filesystem watching for changes to a project's structure — detection is cached and manually
  refreshed, not continuously reactive.
- Detecting frameworks/toolchains beyond "is there an Android surface" / "is there an iOS surface"
  (e.g. no attempt to identify Flutter vs. React Native vs. native as distinct categories).

## Design

### 1. Data model

`Sources/HelmCore/Models/Workspace.swift`:

```swift
public enum ProjectPlatform: String, Codable, Sendable, CaseIterable {
    case android, ios
}
```

On `Project`:

```swift
/// Detected mobile platform(s), or `nil` if never scanned (e.g. a project persisted before this
/// feature existed). An empty set means "scanned, no Android/iOS markers found".
public var detectedPlatforms: Set<ProjectPlatform>? = nil
/// When `detectedPlatforms` was last computed.
public var platformDetectedAt: Date? = nil
```

Both are optional with defaults, matching the existing `description: String? = nil` field — old
`workspace.json` files decode fine with these keys absent.

### 2. Detection service

New `Sources/HelmCore/Services/PlatformDetectionService.swift`, styled like `GitService` (a static
namespace) but with no subprocess — detection is pure `FileManager` existence/content checks, so it
can run synchronously on the calling thread:

```swift
public enum PlatformDetectionService {
    public static func detect(at path: String) -> Set<ProjectPlatform>
}
```

Checks are explicit, bounded paths — not an open-ended recursive walk (repos routinely have huge
`node_modules`/`Pods`/`build` trees that would make recursion slow and noisy):

**Android** — any of:
- `{root}/settings.gradle` or `settings.gradle.kts` alongside `build.gradle`/`build.gradle.kts`
- the same pair under `{root}/android/`
- `{root}/app/src/main/AndroidManifest.xml` or `{root}/android/app/src/main/AndroidManifest.xml`

**iOS** — any of:
- a `*.xcodeproj` or `*.xcworkspace` entry directly inside `{root}` or `{root}/ios` (single
  non-recursive `contentsOfDirectory` listing, matched by extension)
- `{root}/Podfile` or `{root}/ios/Podfile`
- `{root}/Package.swift` whose contents contain the literal substring `.iOS(` (catches SPM-based iOS
  apps without false-triggering on macOS-only packages like Helm's own `Package.swift`)

This correctly classifies React Native/Flutter/Expo-style repos (both `android/` and `ios/`) as
`{.android, .ios}`, plain native projects as a single platform, and unrelated repos as `[]`. It's a
best-effort heuristic, consistent with Helm's existing "best-effort hint, not a guarantee" posture
(see README limitations re: session "waiting for input" detection).

### 3. Triggers & integration

- **On add** — `WorkspaceStore.addProject` calls `PlatformDetectionService.detect(at:)` right after
  constructing the `Project` and stores the result + `Date()` before persisting. Synchronous: these
  are cheap stat/read calls, not a subprocess, so there's no need for `GitService`'s async/background
  wrapper pattern.
- **Backfill on launch** — at startup, `AppState` walks `workspace.spaces` once and runs detection for
  any `Project` with `detectedPlatforms == nil` (projects saved before this feature existed), then
  persists. Silent, one-time per project.
- **Manual rescan** — a "Rescan platform" action next to the existing pencil "Edit project" button in
  `ProjectDetailView`'s header, re-running detection and updating `platformDetectedAt`.

### 4. UI surfacing

- **`ProjectDetailView` header** — platform badge(s) rendered next to the existing git-branch pill,
  same capsule style (`Label(..., systemImage:)` in a `Theme.surfaceHover` capsule with
  `Theme.accentBorder`/`Theme.stroke` outline). iOS uses SF Symbol `apple.logo`; Android uses
  `candybarphone` (a generic phone glyph — SF Symbols has no Apple-authored Android mark). A project
  detected as both shows both pills. `nil` or empty `detectedPlatforms` renders nothing (no
  empty-state noise in the header).
- **`SidebarView` project row** — the same glyph(s), small and dimmed (`Theme.textTertiary`), next to
  the project name.

## Edge cases

- **Project directory missing** (`project.exists == false`) — detection isn't run (nothing to scan);
  `detectedPlatforms` stays whatever it last was (or `nil`).
- **Permission-denied subdirectory** — `FileManager` checks fail closed (treated as "not present"),
  never thrown/crashing.
- **Neither platform detected** — `detectedPlatforms = []`, distinct from `nil` ("never scanned"), so
  a rescan doesn't re-run needlessly and the UI can tell "scanned, nothing found" from "not yet
  scanned" if that distinction is ever needed later.
- **Symlinked project directories** — checks are single-level `contentsOfDirectory`/`fileExists`
  calls, not recursive, so symlink cycles aren't a concern.

## Testing

`Tests/HelmCoreTests/PlatformDetectionServiceTests.swift`, following `GitServiceTests`' style: build
small temp directory trees per case in `setUp`/`tearDown` using `FileManager`, then assert the
resulting `Set<ProjectPlatform>`:

- Plain Gradle Android layout (root `settings.gradle` + `build.gradle`) → `{.android}`.
- Plain Xcode iOS layout (root `*.xcodeproj`) → `{.ios}`.
- React-Native-style layout (`android/` with Gradle files + `ios/` with `.xcodeproj`) → `{.android, .ios}`.
- SPM-based iOS app (`Package.swift` containing `.iOS(`) → `{.ios}`.
- Helm's own `Package.swift` shape (`.macOS` only, no `.iOS(`) → `{}` (regression guard against the
  literal-substring heuristic self-triggering).
- Unrelated repo (e.g. just a `README.md`) → `{}`.

## Touch points (files)

- `Sources/HelmCore/Models/Workspace.swift` — `ProjectPlatform` enum + `Project.detectedPlatforms` /
  `platformDetectedAt`.
- `Sources/HelmCore/Services/PlatformDetectionService.swift` — new.
- `Sources/HelmCore/Services/WorkspaceStore.swift` — run detection in `addProject`.
- `Sources/Helm/AppState.swift` — startup backfill pass.
- `Sources/Helm/Views/ProjectDetailView.swift` — header badge(s) + rescan action.
- `Sources/Helm/Views/SidebarView.swift` — project row glyph(s).
- `Tests/HelmCoreTests/PlatformDetectionServiceTests.swift` — new.
