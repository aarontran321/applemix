# Changelog

All notable changes to AppleMix are documented here. Versions follow
[Semantic Versioning](https://semver.org): `MAJOR.MINOR.PATCH`. Before 1.0.0,
a minor bump may change how things look or behave.

## [Unreleased]

### Mixer
- On macOS 26 the mixer is real Liquid Glass: clearer, with edges that bend and catch the light of your desktop. Older versions of macOS get a lighter blur.
- The output device sits in its own tile, lined up with the apps below, and its highlight has even space on both sides.
- Bigger slider thumbs and playback buttons, and brighter small text.

## [0.1.1] — 2026-12-22

### Calls
- **Keep Bluetooth headphones at full quality during calls.** Turn on **Use Mac Mic with Bluetooth** in settings and calls use the Mac's microphone, so the headphones don't drop to call quality. The mixer offers this when it sees it happening.
- An app sent to a different output is rebuilt when a call changes the headphones' sample rate. Before, only apps playing on the headphones were.
- An app sent to Bluetooth headphones while the Mac plays elsewhere no longer drifts out of step, which could crackle.
- An app whose volume route broke as a call started gets it back once the headphones settle, instead of staying at full volume.
- Higher-quality resampling when an app and its output run at different rates.

### Mixer
- A new look: a see-through panel that takes its colour from your desktop, with a light card for each app and thinner sliders.
- The percent beside each slider is a readout. Drag the slider to set volume, or type a number then Return. Clicking the percent does nothing, and a value over 100 is ignored.
- A failed audio route shows its sentence on the app row and dims the slider.
- Pausing or muting an app from the mixer keeps its row, with play, so you can resume there. The row leaves after it has been idle for a while, or when the app quits. Apps that stop on their own do not stay. Ignore still hides the app.
- FaceTime and Phone each keep their own mixer row. A live call stays on the app that owns it, and Zoom, Teams, and other call apps keep their own rows.

### Fixed
- AppleMix no longer holds up logging out, restarting or shutting down with its quit prompt.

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
