<div align="center">

<img src="assets/icon.svg" width="128" alt="OrchardMix app icon">

# OrchardMix

**A volume slider for every app on your Mac.**<br>
Turn the music down and the call up, right from the menu bar.<br>
Free and open source, for macOS 14.4 or later.

</div>

## Install

1. Open **Terminal**: press **⌘ Space**, type **Terminal** and press **Return**.
2. Copy this line, paste it into Terminal and press **Return**:

   ```bash
   curl -fsSL https://raw.githubusercontent.com/aarontran321/orchardmix/main/install.sh | sh
   ```

That's it. OrchardMix is now in **Applications** and opens by itself. You can read [the install script](install.sh) first if you want to see what it does.

## Get started

1. **Open the mixer.** Click the speaker icon in the menu bar. Every app that is playing sound has its own slider.

2. **Allow System Audio Recording.** macOS asks the first time you change an app's sound. OrchardMix needs this for its volume and equalizer, and restarts itself once after you allow it. It never records or saves audio.

To update, run the install command again. The settings menu (gear icon) shows your version; click it to see if there is a newer one. Updating keeps your settings and the audio permission.

## What it does

- **A slider per app**, separate from the system volume. Click an app's icon to mute it.
- **Boost** a quiet app up to 4× by clicking the **1×** under its icon.
- **Shape the sound of each app** with its own 10-band equalizer and presets like Bass Boost and Vocal Clarity. Click the sliders button on its row and pick a preset, or drag the bands to make your own. Each app remembers its **Custom** curve, and **Flat** turns the equalizer off. To hide the equalizer everywhere, turn off **Equalizer** in the settings menu (gear icon).
- **Send an app to a different output**, so a call goes to your headphones while music stays on the speakers.
- **Switch the Mac's output** or connect your AirPods from the top of the mixer.
- **Play, pause and skip** for Spotify, Music and whatever else is playing.
- **Spotify and Music keep their place** while they're open, ready to play. Any other app keeps its place for 5 minutes after it stops, or until you click **×**. Then it moves down to **Other apps**, or leaves the list if **Show Only Playing Apps** is on.
- **Pin** an app to keep its row, or **ignore** it to leave its sound alone.
- **Use the keyboard.** ↑ ↓ pick an app, ← → change its volume, **M** mutes, and a number then Return sets that percent.
- **Remembers every app's settings.** Quitting OrchardMix puts all volumes back to normal.

## How it works

When you change an app's volume, OrchardMix catches that app's sound on its way to your speakers, makes it quieter or louder, and plays it straight away. Other apps aren't touched. An app at 100% and **1×** on the Mac's normal output, with no equalizer, is left alone completely.

The slider can only turn an app down from its original volume. **Boost** goes past that by multiplying the sound: **2×** makes the signal twice as strong, **3×** three times and **4×** four times. Your ears don't hear that as twice as loud; **2×** is a clear step up, and **4×** is roughly double.

Your speakers have a maximum level, so OrchardMix softens any peaks that boost or the equalizer would push past it. That's why boost works best on quiet apps: one that is already loud has little room left, and can sound squashed or distorted.

## Calls on AirPods and Bluetooth headphones

Bluetooth headphones can't play full-quality sound while their microphone is on. When a call uses that microphone, macOS lowers the quality of everything you hear through them, and music you send to another output can suffer too.

To avoid it, turn on **Use Mac Mic with Bluetooth** in the settings menu (gear icon). The call then uses your Mac's microphone and your headphones stay at full quality. With the lid closed, OrchardMix leaves the headphones' microphone on, because the Mac's is off.

If you picked a microphone inside the call app itself, change it there to your Mac's microphone or the system default.

## Troubleshooting

| Problem | Fix |
|---|---|
| Apps go quiet or silent when you change their volume or equalizer | Open **System Settings → Privacy & Security → Screen & System Audio Recording**, remove OrchardMix with **−**, then lower an app and allow it again. |
| macOS says **"OrchardMix" Not Opened** | This happens to copies from Homebrew or a browser, because OrchardMix isn't notarized by Apple. Click **Done**, then run the [install command](#install), which replaces the copy in **Applications**. Or go to **System Settings → Privacy & Security** and click **Open Anyway**. |
| An app isn't in the list | It shows up once it plays sound. Videos that start muted in Chrome, Edge, Brave and Arc show up right away. If **Show Only Playing Apps** is on in settings, turn it off to see quiet apps. |
| Sound gets worse during a call | See [Calls on AirPods and Bluetooth headphones](#calls-on-airpods-and-bluetooth-headphones). |
| I want a slider per browser tab | macOS only offers one per app, so all tabs in a browser share a slider. |

## Privacy

OrchardMix never records, stores or sends audio, and makes no network requests. Your settings stay on your Mac. Bluetooth access is only used to connect your headphones, and Automation access only for the Spotify and Music buttons.

## Uninstall

Turn off **Launch at Login** if it's on, choose **Quit OrchardMix…** from the settings menu, then delete **OrchardMix** from **Applications**. With Homebrew, run `brew uninstall --cask orchardmix`.

## Homebrew

If you already use [Homebrew](https://brew.sh), you can install with it instead:

```bash
brew tap aarontran321/orchardmix https://github.com/aarontran321/orchardmix
brew install --cask aarontran321/orchardmix/orchardmix
```

macOS blocks the first launch this way. Click **Done**, then go to **System Settings → Privacy & Security** and click **Open Anyway**. Update with `brew upgrade --cask orchardmix`.

## Build from source

Needs Xcode 15.3 or later. `scripts/build-app.sh --install` builds OrchardMix and opens it. [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) explains the code.

[MIT License](LICENSE)
