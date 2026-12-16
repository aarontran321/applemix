# AppleMix — agent guide

Menu bar per-app volume mixer for macOS 14.4+ (Swift, SwiftUI `MenuBarExtra`, Core Audio process taps).
Read `docs/ARCHITECTURE.md` first, especially **Hard-won details**: each item there cost real debugging time.

## Build / run

```sh
swift build                      # quick compile check
scripts/build-app.sh             # universal release → build/AppleMix.app, signed (see below)
scripts/build-app.sh --install   # copy to /Applications and launch
open build/AppleMix.app
```

- Always test through the signed `.app` (via `open`), never the raw binary: macOS attributes the
  System Audio Recording permission to the launching process, and a raw binary run from a terminal
  is attributed to the terminal.
- Signing: the script picks the first `Apple Development` / `Developer ID Application` identity, so the
  permission survives rebuilds. With ad-hoc signing every build loses the permission, and taps then
  deliver ~-30 dB audio, so the app seems "silent below 100%". Override with `SIGN_ID=...`.

## Layout

| Path | Role |
|---|---|
| `Audio/ProcessTap.swift` | One app's route: tap (`.mutedWhenTapped`) → private aggregate → gain IOProc (+ soft limiter). Realtime code: no allocations/locks in the IO block. |
| `Audio/AudioEngine.swift` | key → route registry; passthrough at 100%; rebuild on device/rate change; permission gating; watchdog. |
| `Audio/AudioProcessMonitor.swift` | Core Audio process objects → user-facing apps (responsibility PID, parent walk, bundle prefix, `avconferenced` → FaceTime/Phone). |
| `Audio/OutputDevice(s).swift` | Default output volume/mute; output device list and switching. |
| `Audio/BluetoothDevices.swift` | Paired-but-disconnected AirPods/headphones; connect from the menu. |
| `Audio/AudioPermission.swift` | TCC preflight/request (SPI via dlsym); relaunch once after grant. |
| `Audio/CoreAudioUtils.swift` | Property helpers + `AudioListener` (C-proc listener: block listeners can't be reliably removed). |
| `Model/MixerStore.swift` | Observable state, per-app settings persisted in UserDefaults (`appSettings` JSON). |
| `UI/MixerView.swift` | Menu content. |

## Verifying audio (how to test without ears)

The reliable signal is **inside the route's IO callback**: compare input peak and output peak (output ≈ input × gain).
A temporary probe that does this is easy to add (see git history of this file for notes). Gotchas:
- A process tap **cannot observe** audio another process re-plays from a tap (it reads ~-30 dB). Don't
  "verify" AppleMix by tapping AppleMix.
- A probe instance also starts the normal store, which re-applies the user's saved settings; isolate it
  or your measurements will include other apps' audio.
- Each new signature may trigger a permission prompt on the user's screen.

## Conventions

- No polling timers: everything is driven by Core Audio listeners / NSWorkspace notifications.
- Keep it light: ~17 MB footprint, 0% CPU idle, no work for apps at 100%.
- Don't commit `build/`, `.build/`.
