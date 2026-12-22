<div align="center">

<img src="assets/icon.svg" width="128" alt="OrchardMixer app icon">

# OrchardMixer

**A volume slider for every app on your Mac.**<br>
Turn the music down and the call up, right from the menu bar.

<a href="https://github.com/aarontran321/orchardmixer/releases/latest/download/OrchardMixer.zip"><img src="docs/download.svg" width="260" alt="Download OrchardMixer for Mac"></a>

A free, open-source per-app volume mixer for macOS 14.4 or later.

</div>

## Get started

1. **Install.** Paste this into Terminal. It puts OrchardMixer in **Applications** and opens it:

   ```bash
   curl -fsSL https://raw.githubusercontent.com/aarontran321/orchardmixer/main/install.sh | sh
   ```

2. **Open the mixer.** Click the speaker icon in the menu bar. Every app that is playing sound has its own slider.

3. **Allow System Audio Recording.** macOS asks the first time you turn an app down. OrchardMixer needs this to change an app's volume, and restarts itself once after you allow it. It never records or saves audio.

To update, run the same command again. If you have AppleMix, the old name of this app, it is replaced and your settings are kept. macOS may treat the new version as a new app. If apps go silent below 100%, see [Troubleshooting](#troubleshooting).

### Other ways to install

[Download the zip](https://github.com/aarontran321/orchardmixer/releases/latest/download/OrchardMixer.zip), unzip it and drag **OrchardMixer** into **Applications**. Or use [Homebrew](https://brew.sh):

```bash
brew tap aarontran321/orchardmixer https://github.com/aarontran321/orchardmixer
brew install --cask aarontran321/orchardmixer/orchardmixer
```

With either of these, macOS blocks the first launch because OrchardMixer isn't notarized by Apple. Open it once, click **Done**, then go to **System Settings → Privacy & Security** and click **Open Anyway**.

## What it does

- **A slider per app**, separate from the system volume. Click an app's icon to mute it.
- **Boost** a quiet app up to 4× by clicking the **1×** under its icon.
- **Send an app to a different output**, so a call goes to your headphones while music stays on the speakers.
- **Switch the Mac's output** or connect your AirPods from the top of the mixer.
- **Play, pause and skip** for Spotify, Music and whatever else is playing.
- **Pin** an app to keep its row, or **ignore** it to leave its sound alone.
- **Use the keyboard.** ↑ ↓ pick an app, ← → change its volume, **M** mutes, and a number then Return sets that percent.
- **Remembers every app's settings.** Quitting OrchardMixer puts all volumes back to normal.

## Calls on AirPods and Bluetooth headphones

Bluetooth headphones can't play full-quality sound while their microphone is on. When a call uses that microphone, macOS lowers the quality of everything you hear through them, and music you send to another output can suffer too.

To avoid it, turn on **Use Mac Mic with Bluetooth** in the settings menu (gear icon). The call then uses your Mac's microphone and your headphones stay at full quality. With the lid closed, OrchardMixer leaves the headphones' microphone on, because the Mac's is off.

If you picked a microphone inside the call app itself, change it there to your Mac's microphone or the system default.

## Troubleshooting

| Problem | Fix |
|---|---|
| Apps go quiet or silent below 100% | Open **System Settings → Privacy & Security → Screen & System Audio Recording**, remove OrchardMixer with **−**, then lower an app and allow it again. This can happen after an update. |
| macOS won't open OrchardMixer | Go to **System Settings → Privacy & Security** and click **Open Anyway**. |
| An app isn't in the list | It shows up once it plays sound. If **Show Only Playing Apps** is on in settings, turn it off to see quiet apps. |
| Sound gets worse during a call | See [Calls on AirPods and Bluetooth headphones](#calls-on-airpods-and-bluetooth-headphones). |
| I want a slider per browser tab | macOS only offers one per app, so all tabs in a browser share a slider. |

## Privacy

OrchardMixer never records, stores or sends audio, and makes no network requests. Your settings stay on your Mac. Bluetooth access is only used to connect your headphones, and Automation access only for the Spotify and Music buttons.

## Uninstall

Turn off **Launch at Login** if it's on, choose **Quit OrchardMixer…** from the settings menu, then delete **OrchardMixer** from **Applications**. With Homebrew, run `brew uninstall --cask orchardmixer`.

## Build from source

Needs Xcode 15.3 or later. `scripts/build-app.sh --install` builds OrchardMixer and opens it. [AGENTS.md](AGENTS.md) explains the code.

[MIT License](LICENSE)
