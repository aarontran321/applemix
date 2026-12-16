<img src="assets/icon.svg" width="64" height="64" alt="">

# AppleMix

A tiny menu bar mixer for macOS: set a volume (or mute) for each app independently — Music quiet, YouTube loud.

- Native SwiftUI menu bar app, ~260 KB, ~17 MB memory, 0% CPU when idle.
- No kernel extension or virtual audio driver: uses Core Audio process taps (macOS 14.4+).
- Apps at 100% are untouched. Only apps you turn down are routed through AppleMix.
- Settings are remembered per app and re-apply automatically when that app plays again.
- Browser helpers (Chrome, Safari/WebKit, Electron) are grouped under their app.

## Build & run

```sh
scripts/build-app.sh            # → build/AppleMix.app
scripts/build-app.sh --install  # copy to /Applications and launch
```

The build is signed with your Apple Development identity if you have one, so the permission survives
rebuilds (ad-hoc builds lose it every time). The first time you lower an app's volume, macOS asks for
**System Audio Recording** permission; after you allow it, AppleMix relaunches itself once so it takes effect
(System Settings → Privacy & Security → Screen & System Audio Recording). AppleMix never records or
stores audio; it only re-plays each app's sound at your chosen level.

## Limits

- Volume is per app, not per tab: two YouTube tabs in the same browser share one slider.
- A turned-down app keeps a small passthrough running while it is open, even when paused.

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for how it works.
