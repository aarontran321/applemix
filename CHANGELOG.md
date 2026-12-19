# Changelog

All notable changes to AppleMix are documented here. Versions follow
[Semantic Versioning](https://semver.org): `MAJOR.MINOR.PATCH`. Before 1.0.0,
a minor bump may change how things look or behave.

## [Unreleased]

- The percent beside each slider is a readout. Drag the slider to set volume, or type a number then Return. Clicking the percent does nothing, and a value over 100 is ignored.
- A failed audio route shows its sentence on the app row and dims the slider.
- Pausing or muting an app from the mixer keeps its row, with play, so you can resume there. The row leaves after it has been idle for a while, or when the app quits. Apps that stop on their own do not stay. Ignore still hides the app.
- Each routed app row shows a peak meter while the mixer is open. The meter reads the route that app already has and never starts a tap.
- AppleMix is MIT licensed.
- FaceTime and Phone each keep their own mixer row. A live call stays on the app that owns it, and Zoom, Teams, and other call apps keep their own rows.

## [0.1.0] — 2026-12-19

The first public release. AppleMix is a menu bar volume mixer for macOS 14.4
and later: a volume slider for every app that is making sound.

### Added
- **A volume slider for every app.** Turn Music down and a video up,
  independently, from the speaker icon in the menu bar. The mixer is a glass
  panel under that icon. Click an app's icon to mute it.
- **Playback buttons.** Previous, play/pause and next sit beside the name of
  the app macOS is treating as now playing. Spotify and Music always show the
  buttons.
- **Boost.** Push a quiet app up to 2×, 3× or 4× from its options menu, with a
  limiter so it doesn't clip.
- **A different output per app.** Send one app to your headphones while the rest
  play through the speakers.
- **Switch the system output from the mixer**, and connect paired AirPods or
  headphones that aren't connected yet.
- **Pin and ignore.** Pin an app to keep its row while it's silent. Ignore an app
  to leave its audio completely alone.
- **Keyboard control.** With the mixer open, ↑ and ↓ move between rows, ← and →
  change the volume, M mutes, and typing a number then Return sets that
  percent. You can also click a percent and type it.
- **Scroll the list, not the volume.** The scroll wheel no longer changes an
  app's slider.
- **Apps at 100% stay untapped.** A turned-down app keeps a small passthrough
  while it is open. Apps left at full volume play straight to the output.
- **Seamless sliders.** Moving a slider on a routed app changes only the level,
  with no gap or click.
- **Works during FaceTime and phone calls.** AppleMix opts out of call ducking,
  so a turned-down app isn't pushed down further, or muted, by a call.
- **Remembers each app.** Volume, mute, boost and output are saved per app and
  come back the next time it plays.
- **Browser helpers grouped.** Audio from Chrome, Safari and Electron helper
  processes shows up under the app you know.
- **No driver.** Built on Core Audio process taps: nothing to install in the
  system, no kernel extension, and about 17 MB of memory with 0% CPU at idle.
- **Launch at Login** and **Show Only Playing Apps**, in the mixer's settings.
