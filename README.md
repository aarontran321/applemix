<img src="assets/icon.svg" width="64" height="64" alt="">

# AppleMix

A tiny menu bar mixer for macOS: set a volume (or mute) for each app independently — Music quiet, YouTube loud.

- Native SwiftUI menu bar app, ~260 KB, ~17 MB memory, 0% CPU when idle.
- No kernel extension or virtual audio driver: uses Core Audio process taps (macOS 14.4+).
- Sliders are seamless: a playing app is routed at unity gain, so moving a slider only changes its gain.
- Works during FaceTime/phone calls (AppleMix opts out of call ducking).
- Settings are remembered per app and re-apply automatically when that app plays again.
- Browser helpers (Chrome, Safari/WebKit, Electron) are grouped under their app.
- Pin silent apps to keep them settable; ignore an app to tear its tap down and restore normal output.
- Type a percent on a row, drive the open menu with arrow keys and M, and pick an output from the row.
- Each app has a 10-band EQ, off and flat until you turn it on. An unused EQ does not keep the app routed, and a silent app is not tapped.
- Previous / play-pause / next as one capsule beside the name of the system's now-playing app
  (browsers, Podcasts, …), and always on Spotify and Music (macOS asks once for Automation access,
  on the first click). Output and the row menu stay on the trailing edge.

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
- Media buttons for apps other than Spotify and Music appear only while that app is the system's
  now-playing app (the one the keyboard play key controls); macOS doesn't let other apps target the rest.
- A turned-down app keeps a small passthrough running while it is open, even when paused. Apps at 100%
  keep one while playing, released 30 s after they stop.

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for how it works.
