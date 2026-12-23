# Changelog

All notable changes to OrchardMix (AppleMix up to 0.1.2) are documented here. Versions follow
[Semantic Versioning](https://semver.org): `MAJOR.MINOR.PATCH`. Before 1.0.0,
a minor bump may change how things look or behave.

## [Unreleased]

## [0.2.2] — 2026-12-22

### Mixer
- Each app remembers the last equalizer curve you made by hand. Try a preset, then pick **Custom** in the preset menu to get yours back.
- The settings menu shows which version you have. Click it to see all versions on GitHub.

### Performance
- An app dragged almost to 100% now counts as 100%, so OrchardMix leaves its sound alone instead of processing it for no reason.

## [0.2.1] — 2026-12-22

### Mixer
- An equalizer for every app. The new button on a row opens 10 bands, from 32 Hz to 16 kHz and ±12 dB, with five presets: Flat, Bass Boost, Bass Cut, Treble Boost and Vocal Clarity. Each app keeps its own curve. Double-click a band to put it back to 0.
- Don't need it? Turn off **Equalizer** in the settings menu. The buttons go away, apps play without it, and your curves are kept.
- Spotify and Music keep their row while they're open, so you can press play from the mixer.
- When a video or song stops, its row keeps its place for 5 minutes, with an **×** to clear it right away. It comes back when the app plays again. Short sounds such as notifications still leave at once.
- An app's output icon is blue again while it plays on a different device than the Mac's main output.
- The mixer is slightly wider, so app names still fit next to the new button.

## [0.1.5] — 2026-12-22

### Updating
- Updates now keep the audio permission. Releases are signed with a certificate from this version on, so macOS sees each one as the same app. This update needs the old steps one last time: in **System Settings → Privacy & Security → Screen & System Audio Recording**, remove OrchardMix with **−**, then lower an app's volume and allow it again.

### Mixer
- A video that starts muted in Chrome, Edge, Brave, Arc or an Electron app now shows up right away, so you can set its volume before you unmute it. No new permission.

### Performance
- Less work in the background. When any app starts or stops using audio, checking who it belongs to takes about a third of the time it did, because OrchardMix no longer asks macOS about every running app.
- Opening the mixer no longer waits for the Launch at Login status.

## [0.1.4] — 2026-12-22

### Mixer
- Pointing at a button no longer puts a circle or capsule behind it. The icon brightens and grows slightly instead.

## [0.1.3] — 2026-12-22

### App
- AppleMix is now called **OrchardMix**. It is the same app and keeps your settings. The install command removes the old copy; if you install from the zip, delete **AppleMix** from **Applications** yourself.
- A real app icon: a flat apple built from volume bars. Before, the app showed a blank one.

### Mixer
- The glass has a thin edge instead of a thick one, so over a white window it no longer looks like a white frame around a gray box.

## [0.1.2] — 2026-12-22

### Calls
- Fixed FaceTime freezing and dropping the call when switching to Bluetooth headphones with **Use Mac Mic with Bluetooth** on. AppleMix now waits for the switch to finish before it touches the call's audio or microphone.
- Sliders no longer freeze or lag behind while an app's audio route is starting or failing to start.

### Mixer
- On macOS 26 the mixer is real Liquid Glass with a thick, lit edge that bends your desktop, so it looks like glass over plain windows too. Older versions of macOS get a lighter blur.
- Dropdowns are the same glass, with an icon on every row. The **⋯** menu is down to Pin, Ignore and Reset, since mute and boost are on the row.
- Each app's output and options buttons are bigger.
- The boost level sits under the app's icon. Click it to step through 1×, 2×, 3× and 4×.
- The output device sits in its own tile, lined up with the apps below, and each tile has a soft lit edge.
- Bigger slider thumbs and playback buttons, and brighter small text.
- Dragging a slider uses less CPU, and opening the mixer starts one short helper process instead of two or three.
- Fixed a rare crash that could happen when an audio device or app went away at the wrong moment.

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
