<div align="center">

<img src="assets/icon.svg" width="128" alt="OrchardMix app icon">

# OrchardMix

**A volume slider for every app on your Mac.**<br>
Turn the music down and the call up, right from the menu bar.

<a href="https://github.com/aarontran321/orchardmix/releases/latest/download/OrchardMix.zip"><img src="docs/download.svg" width="260" alt="Download OrchardMix for Mac"></a>

A free, open-source per-app volume mixer for macOS 14.4 or later.

</div>

## Install

**Recommended: one Terminal command.** Open **Terminal** (press **⌘ Space** and type "Terminal"), paste this and press **Return**. It puts OrchardMix in **Applications** and opens it, with no macOS warning:

```bash
curl -fsSL https://raw.githubusercontent.com/aarontran321/orchardmix/main/install.sh | sh
```

**Or use the download button.** macOS blocks the app the first time, so you need to allow it once:

1. Double-click **OrchardMix.zip** in **Downloads** to unzip it. Safari may have done this already.
2. Drag **OrchardMix** into **Applications** and open it.
3. macOS says **"OrchardMix" Not Opened**. Click **Done**, not **Move to Trash**.
4. Open **System Settings → Privacy & Security**, scroll down and click **Open Anyway**, then confirm.

**Why the warning?** Apple shows it for apps that aren't notarized, which requires a paid Apple developer account. It means Apple hasn't checked OrchardMix, not that it found malware. The Terminal command avoids it because macOS only runs this check on files marked as downloaded, as browsers do. You can read [the install script](install.sh) and all of the app's code here first.

## Get started

1. **Open the mixer.** Click the speaker icon in the menu bar. Every app that is playing sound has its own slider.

2. **Allow System Audio Recording.** macOS asks the first time you change an app's sound. OrchardMix needs this for its volume and equalizer, and restarts itself once after you allow it. It never records or saves audio.

To update, run the Terminal command again. The settings menu (gear icon) shows your version; click it to see if there is a newer one. Updating keeps your settings and the audio permission.

### Homebrew

```bash
brew tap aarontran321/orchardmix https://github.com/aarontran321/orchardmix
brew install --cask aarontran321/orchardmix/orchardmix
```

macOS blocks the first launch here too, so follow steps 3 and 4 under [Install](#install). Update with `brew upgrade --cask orchardmix`.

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
| macOS won't open OrchardMix | Click **Done**, then go to **System Settings → Privacy & Security** and click **Open Anyway**. See [Install](#install). |
| An app isn't in the list | It shows up once it plays sound. Videos that start muted in Chrome, Edge, Brave and Arc show up right away. If **Show Only Playing Apps** is on in settings, turn it off to see quiet apps. |
| Sound gets worse during a call | See [Calls on AirPods and Bluetooth headphones](#calls-on-airpods-and-bluetooth-headphones). |
| I want a slider per browser tab | macOS only offers one per app, so all tabs in a browser share a slider. |

## Privacy

OrchardMix never records, stores or sends audio, and makes no network requests. Your settings stay on your Mac. Bluetooth access is only used to connect your headphones, and Automation access only for the Spotify and Music buttons.

## Uninstall

Turn off **Launch at Login** if it's on, choose **Quit OrchardMix…** from the settings menu, then delete **OrchardMix** from **Applications**. With Homebrew, run `brew uninstall --cask orchardmix`.

## Build from source

Needs Xcode 15.3 or later. `scripts/build-app.sh --install` builds OrchardMix and opens it. [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) explains the code.

[MIT License](LICENSE)
