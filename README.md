<div align="center">

<img src="docs/icon.png" width="128" alt="AppleMix app icon">

# AppleMix

**A volume slider for every app on your Mac.**<br>
Turn the music down and the call up, right from the menu bar.

<a href="#get-started"><img src="docs/download.svg" width="260" alt="Download AppleMix for Mac"></a>

Free and open source · MIT License · macOS 14.4 or later · Apple silicon and Intel

[Get started](#get-started) · [How it works](#how-it-works) · [Troubleshooting](#troubleshooting) · [Privacy](#security-and-privacy) · [All releases](https://github.com/aarontran321/applemix/releases)

</div>

## Get started

Three steps, about a minute. The latest release is **0.1.0**. Volumes below 100% won't work until the permission step is done.

1. **Install.** Paste this into Terminal. It puts AppleMix in **Applications** and opens it:

   ```bash
   curl -fsSL https://raw.githubusercontent.com/aarontran321/applemix/main/install.sh | sh
   ```

   Prefer a zip or Homebrew? See [other ways to install](#other-ways-to-install).

2. **First launch.** AppleMix lives in the menu bar. Click the speaker icon. A glass mixer opens under the icon. Play some sound and that app gets its own row and slider.

3. **Allow System Audio Recording.** The first time you turn an app below 100%, macOS asks for **System Audio Recording**. Allow it. If the prompt doesn't appear, turn on AppleMix under **System Settings → Privacy & Security → Screen & System Audio Recording**. AppleMix relaunches itself once so the permission takes effect. The mixer banner **Open Privacy Settings** opens that same page.

**Try it:** play some music, open AppleMix and drag the music app's slider halfway down. Only that app gets quieter.

AppleMix never records or stores audio. It only re-plays each app's sound at the level you choose.

### Other ways to install

[Download AppleMix.zip](https://github.com/aarontran321/applemix/releases/latest/download/AppleMix.zip), unzip it and drag **AppleMix** into **Applications**. Or use [Homebrew](https://brew.sh):

```bash
brew tap aarontran321/applemix https://github.com/aarontran321/applemix
brew install --cask aarontran321/applemix/applemix
```

AppleMix 0.1.0 is signed ad hoc and not notarized, so macOS blocks the first launch of a copy installed either way. Run this once in Terminal:

```bash
xattr -dr com.apple.quarantine /Applications/AppleMix.app && open /Applications/AppleMix.app
```

Or open it, click **Done**, then go to **System Settings → Privacy & Security** and click **Open Anyway**. A `curl` install is not quarantined, so that prompt usually does not appear.

## How it works

The mixer is a glass panel under the menu bar icon. Each app row has the name and controls on top, and the slider underneath.

- **A slider per app.** Each app making sound gets its own volume, independent of the others and of the system volume. Drag the slider. The scroll wheel scrolls the list.
- **A peak meter on a routed row.** While the mixer is open, a turned-down app shows the level its route already sees. An app at 100% has no route, so its meter stays blank.
- **Mute by clicking the app's icon.** Click it again to unmute.
- **Playback buttons.** Previous, play/pause and next sit in one capsule beside the name of the app macOS is treating as now playing (a browser, Podcasts, and so on). Spotify and Music always show the buttons. The first click on Spotify or Music asks once for Automation access.
- **Boost.** The row's **⋯** menu can push a quiet app to 2×, 3× or 4×, with a limiter so it doesn't clip.
- **A different output per app.** The output button on the row sends that app to another device, so a call can go to headphones while music plays on the speakers. The output menu at the top of the mixer switches the system output and connects paired AirPods or headphones. The first connect may ask for Bluetooth access.
- **Dropdowns.** Output, the row **⋯** menu, settings, and ignored apps open as glass menus that match the mixer, with grouped rows and a check on the current choice.
- **Pin and ignore.** Pin an app to keep its row when it's silent. Ignore an app to leave its audio completely alone.
- **Pause and mute from the mixer.** After you pause or mute an app here, its row stays so you can press play or unmute. The row leaves after it has been idle for a while, or when the app quits. Apps that stop on their own do not stay.
- **Keyboard.** With the mixer open, ↑ and ↓ pick a row, ← and → change its volume, **M** mutes, and typing a number then Return sets that percent. The percent beside the slider is a readout.
- **Remembers each app.** Volume, mute, boost and output come back the next time the app plays.
- **Calls stay loud.** FaceTime, Phone, and other call apps don't duck or mute apps you've turned down. FaceTime and Phone each keep their own row.
- **No driver.** AppleMix uses the Core Audio process taps built into macOS 14.4. There's no audio driver or kernel extension to install, and quitting AppleMix puts every app back to normal right away.
- **Light.** About 17 MB of memory and 0% CPU while idle. Apps left at 100% play straight to the output and are not tapped.

Quit from the gear menu: **Quit Apple Mix…**, then confirm. Cancel is the default. Command-Q asks the same way.

For the details, see [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Troubleshooting

| Problem | Fix |
|---|---|
| Apps sound quiet or muted below 100% | The System Audio Recording permission is missing, or was granted to an older 0.1.0 copy. 0.1.0 is signed ad hoc, so macOS treats each install as a new app. Open **System Settings → Privacy & Security → Screen & System Audio Recording**, remove AppleMix with **−**, add it again with **+** (or lower an app and allow it when asked), then quit and reopen AppleMix. |
| macOS won't open AppleMix, saying it can't verify the app | This happens with a browser download or Homebrew. Run the `xattr` command in [other ways to install](#other-ways-to-install) once, or use **Open Anyway**. |
| An app isn't in the list | Only apps that are playing sound get a row. Apps that played earlier are under the **Other apps** row; pin one to keep it at the top. If **Show Only Playing Apps** is on in the settings menu (gear icon), turn it off. After you pause or mute an app from the mixer, its row stays for a short time so you can resume it. |
| Playback buttons are missing on a row | They appear on Spotify and Music, and on whichever app macOS currently treats as now playing. Other apps don't get them, because macOS only lets AppleMix drive that now-playing app. |
| Spotify or Music asks for Automation | Allow it. AppleMix uses that once to send play, pause and skip when those apps aren't the system now-playing app. |
| Connecting AirPods asks for Bluetooth | Allow it. AppleMix lists paired headphones so you can connect them from the output menu. |
| I want a different volume for each browser tab | macOS gives AppleMix one audio stream per app, so all tabs in a browser share its slider. |

## Security and privacy

AppleMix needs the System Audio Recording permission because that is how macOS lets an app pass another app's sound through its own volume control. Here is exactly what it does with it.

- **Audio.** Each app's sound goes straight from that app, through AppleMix's volume control, to your output, in memory. AppleMix never records, stores or sends audio.
- **Playback.** Previous, play/pause and next talk to the now-playing app through macOS, or to Spotify and Music through Automation if you allow it. AppleMix does not read track titles or listening history.
- **Bluetooth.** Used only to list and connect paired AirPods and headphones from the mixer.
- **Network.** None. AppleMix makes no network requests: no analytics, telemetry, crash reporting or update checks.
- **Your data.** Settings (per-app volumes, pins, ignored apps) are kept in AppleMix's own preferences on your Mac, under `dev.applemix.AppleMix`, and nowhere else.
- **Installing.** AppleMix 0.1.0 is signed ad hoc and not notarized by Apple. The [install script](install.sh) avoids the macOS first-launch check because `curl` downloads aren't quarantined. It checks that the download's signature is intact and that it is AppleMix, and installs nothing if not.
- **Builds.** Releases use the hardened runtime and can't be attached to by a debugger. Every change is built and tested by [CI](https://github.com/aarontran321/applemix/actions/workflows/ci.yml), and each release is built from its tag by GitHub Actions.

To check a download is the one that was published, compare its checksum with the `.sha256` file on the same release:

```bash
shasum -a 256 ~/Downloads/AppleMix*.zip
```

To report a security problem, see [SECURITY.md](SECURITY.md).

## Uninstall

1. If **Launch at Login** is on, turn it off in the settings menu (gear icon). Then choose **Quit Apple Mix…** and confirm.
2. Delete **AppleMix** from **Applications**, or run `brew uninstall --cask applemix` if you installed it with Homebrew.
3. Optionally, remove its settings and permission:

   ```bash
   defaults delete dev.applemix.AppleMix
   ```

   Then remove AppleMix from **Screen & System Audio Recording** in **System Settings → Privacy & Security**.

## Build from source

Needs Xcode 15.3 or later (the macOS 14.4 SDK).

```bash
scripts/build-app.sh             # universal build to build/AppleMix.app
scripts/build-app.sh --install   # copy to /Applications and open it
swift test                       # run the tests
```

The script signs with your first **Apple Development** or **Developer ID** identity. Keep it that way: macOS ties the System Audio Recording permission to the signature, and an ad-hoc build (`SIGN_ID=-`) loses it on every rebuild, which makes apps sound muted below 100%. Always run the `.app`, not the raw binary, so the permission is attributed to AppleMix and not to Terminal.

CI runs the tests and a hardened universal build on every push and pull request. See [AGENTS.md](AGENTS.md) for how the code is laid out.

## Releasing

1. As you go, add a line for each change under `## [Unreleased]` in [CHANGELOG.md](CHANGELOG.md).
2. On an up-to-date, clean `main`, run `Tools/release.sh` (patch), `Tools/release.sh minor`, `major` or an explicit `X.Y.Z`. It runs the tests, sets the version in `Resources/Info.plist` and the Homebrew cask, dates the changelog, commits, tags `vX.Y.Z` and pushes.
3. The tag starts the [Release workflow](https://github.com/aarontran321/applemix/actions/workflows/release.yml), which builds, signs and checks the app, then publishes `AppleMix-X.Y.Z.zip`, its `.sha256`, and `AppleMix.zip` with the changelog section as the notes.

Signing and notarization use these optional repository secrets. Without a certificate the release is signed ad hoc, and its notes warn that the permission must be allowed again after updating.

| Secret | What it is |
|---|---|
| `MACOS_CERTIFICATE_P12` | The signing certificate and its private key, exported as `.p12` and base64-encoded (`base64 -i cert.p12 \| pbcopy`) |
| `MACOS_CERTIFICATE_PASSWORD` | The password of that `.p12` |
| `MACOS_SIGN_ID` | Optional: the identity name, e.g. `Developer ID Application: Name (TEAMID)`. Detected from the certificate if unset |
| `APPLE_ID`, `APPLE_TEAM_ID`, `APPLE_APP_PASSWORD` | Optional: notarize with `notarytool`. Needs a Developer ID Application certificate; skipped otherwise |

## License

AppleMix is available under the [MIT License](LICENSE).

[![CI](https://github.com/aarontran321/applemix/actions/workflows/ci.yml/badge.svg)](https://github.com/aarontran321/applemix/actions/workflows/ci.yml)
[![Latest release](https://img.shields.io/github/v/release/aarontran321/applemix)](https://github.com/aarontran321/applemix/releases/latest)
