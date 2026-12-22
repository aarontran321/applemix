# OrchardMixer — agent guide

Menu bar per-app volume mixer for macOS 14.4+ (Swift, SwiftUI in an AppKit menu bar panel, Core Audio process taps).
Read `docs/ARCHITECTURE.md` first, especially **Hard-won details**: each item there cost real debugging time.

## Build / run

```sh
swift build                      # quick compile check
scripts/build-app.sh             # universal release → build/OrchardMixer.app, signed (see below)
scripts/build-app.sh --install   # copy to /Applications and launch
open build/OrchardMixer.app
```

- Always test through the signed `.app` (via `open`), never the raw binary: macOS attributes the
  System Audio Recording permission to the launching process, and a raw binary run from a terminal
  is attributed to the terminal.
- Signing: the script picks the first `Apple Development` / `Developer ID Application` identity, so the
  permission survives rebuilds. With ad-hoc signing every build loses the permission, and taps then
  deliver ~-30 dB audio, so the app seems "silent below 100%". Override with `SIGN_ID=...`
  (`SIGN_ID=-` forces ad-hoc, as CI does).

## Release

- Signing and notarization secrets: `docs/RELEASING.md`.
- The version lives only in `Resources/Info.plist`. Note each change under `## [Unreleased]` in `CHANGELOG.md`.
- `Tools/release.sh [patch|minor|major|X.Y.Z]` on a clean, current `main`: tests, bumps Info.plist and
  `Casks/orchardmixer.rb`, dates the changelog, commits `chore: release X.Y.Z`, tags `vX.Y.Z`, pushes.
  It builds and publishes nothing locally.
- The tag runs `.github/workflows/release.yml`: build, sign (certificate secrets, else ad hoc with a
  warning in the notes), optional notarization, checks, then `gh release create` with
  `OrchardMixer-X.Y.Z.zip`, its `.sha256` and `OrchardMixer.zip` (what `install.sh` downloads).
- `.github/workflows/ci.yml` runs tests and an ad-hoc hardened universal build on every push and PR.

## Name

OrchardMixer was AppleMix up to 0.1.2. The bundle ID is still `dev.applemix.AppleMix` on purpose: macOS ties
settings, the audio permission and the login item to it. `install.sh`, `build-app.sh --install` and
`cask_renames.json` move people off the old app.

The logo is `assets/icon.svg`. After editing it, run `swift scripts/make-icon.swift` (needs Xcode 26).

## Layout

| Path | Role |
|---|---|
| `Audio/ProcessTap.swift` | One app's route: tap (`.mutedWhenTapped`) → private aggregate → gain IOProc (+ soft limiter, optional 10-band EQ). Realtime code: no allocations/locks in the IO block; EQ coefficients are swapped in between callbacks. |
| `OrchardMixerCore/EQ.swift` | Curve, presets, biquad coefficients, and the unity-route rule (off/flat and silent apps stay untapped). |
| `Audio/AudioEngine.swift` | key → route registry; apps at 100% stay untapped; leftover 100% taps are never rebuilt; failed starts and stalled taps stay held, unless the device change that broke them just finished; a slider grab builds the route so the drag is a gain change; rebuild on device/rate change; permission gating; stall watchdog. |
| `Audio/AudioProcessMonitor.swift` | Core Audio process objects → user-facing apps (responsibility PID, parent walk, bundle prefix, `avconferenced` → FaceTime and Phone, each with its own row). |
| `Audio/OutputDevice(s).swift` | Default output volume/mute; output device list and switching. |
| `Audio/CallMicrophone.swift` | Optional: default input → the Mac's microphone, so Bluetooth headphones stay out of call quality. Rule in `OrchardMixerCore/CallMicrophoneRule.swift`. |
| `Audio/BluetoothDevices.swift` | Paired-but-disconnected AirPods/headphones; connect from the menu. |
| `Audio/AudioPermission.swift` | TCC preflight/request (SPI via dlsym); relaunch once after grant. |
| `Audio/CoreAudioUtils.swift` | Property helpers + `AudioListener` (C-proc listener: block listeners can't be reliably removed). |
| `Audio/MediaControls.swift` | Row prev/play-pause/next: MediaRemote for the now-playing app, Apple Events for Spotify/Music. |
| `Model/MixerStore.swift` | Observable state, per-app settings persisted in UserDefaults (`appSettings` JSON). |
| `UI/MixerView.swift` | Menu content. |
| `UI/MixerDesign.swift` | Design system: grid, spacing, radii, fonts, tints. Views take their numbers from here. |
| `UI/GlassPlate.swift` | The glass: `NSGlassEffectView` on macOS 26 (full effect only in the key window), blur before that. `EdgeGlow` keeps it from looking flat over plain windows. Darker, flatter, glossier and thick-edged looks were tried and rejected. |
| `App/MixerPanel.swift` | Menu bar icon and the window it opens. Not `MenuBarExtra`: its own glass stops ours from rendering. Check glass changes in this window, not a plain test window. |

## Verifying audio (how to test without ears)

The reliable signal is **inside the route's IO callback**: compare input peak and output peak (output ≈ input × gain).
Method used to verify every release so far (temporary code, reverted after):
1. A small CLI plays a 440 Hz sine at peak 0.0183 straight to the default output (raw IOProc).
2. A probe file in the app, enabled by env var, creates its own `AudioEngine`, calls `apply(...)` on the
   CLI's process object for a list of `volume:boost:deviceUID` steps, and logs peak in/out from a global
   peak buffer written at the end of the IO block. Launch with
   `open -n --env ORCHARDMIXER_PROBE_PID=<pid> ... build/OrchardMixer.app`.
3. Expect `out = in × volume² × boost`, capped below 1.0 by the limiter. Measure each step alone: a gain
   ramp or a still-running previous route inflates the next reading.
Mute system output (`osascript -e 'set volume output muted true'`) for loud tests; taps capture pre-volume.
Gotchas:
- A process tap **cannot observe** audio another process re-plays from a tap (it reads ~-30 dB). Don't
  "verify" OrchardMixer by tapping OrchardMixer.
- A probe instance also starts the normal store, which re-applies the user's saved settings; isolate it
  or your measurements will include other apps' audio.
- Each new signature may trigger a permission prompt on the user's screen.

## Conventions

- No polling while the menu is closed.
- Keep it light: ~11 MB footprint until the mixer first opens and ~25 MB after, 0% CPU idle, no tap and no process watch for an app left at 100%.
- Don't commit `build/`, `.build/`.
