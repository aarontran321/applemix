# OrchardMix — architecture

A menu bar per-app volume mixer for macOS 14.4+. No kernel extension, no virtual audio driver:
it uses the public **Core Audio process tap** API (`AudioHardwareCreateProcessTap` + `CATapDescription`).

## How per-app volume works

An app at 100% costs nothing: it is not tapped, so it plays straight to the output device.
A route starts when the slider, mute, boost, a chosen device, or a shaping EQ needs one.
Building a route mutes the app for a moment. Grabbing a slider builds the route then, so the drag
itself only changes gain. A route that is no longer needed is released after a 30 s grace
(`AudioEngine.idleGrace`). A leftover 100% tap is never rebuilt: a process or device change drops
it so the app plays directly. If a running tap stops receiving IO callbacks, or keeps clocking
while writing silence, the engine drops it so the muted app plays directly. A failed start or
stall stays held across process refreshes, helper churn, and menu-open retry. The exception is a hold
less than 10 s old when its device or sample rate changes: that change is what broke it, so the route
gets one fresh start (`AudioEngine.releaseRecentHold`). Changing the mix of a held app also retries it, at
most every 2 s, so a drag on a broken route can't restart it on every step.

Routes start off the main thread (`AudioEngine.Build`). Gain changes made meanwhile go to the new route
and to the one it replaces. A start that takes over 5 s is dropped, which unmutes the app.

A route is:

1. Create a process tap on that app's audio process objects with `muteBehavior = .mutedWhenTapped`.
   While we read the tap, the app's original output is silenced by the system.
2. Create a **private** aggregate device (`kAudioAggregateDeviceIsPrivateKey = 1`) whose main
   sub-device is the current default output device and whose tap list contains the tap
   (`kAudioAggregateDeviceTapListKey`, `kAudioSubTapDriftCompensationKey = 1`,
   `kAudioAggregateDeviceTapAutoStartKey = 1`).
3. Install an IOProc (`AudioDeviceCreateIOProcIDWithBlock`, on the device thread) that copies the tap's
   input buffers to the output buffers multiplied by a gain (smoothed per buffer to avoid zipper noise),
   then `AudioDeviceStart`. If that app's EQ is not flat, the same callback runs a 10-band
   peaking EQ on the samples it just wrote.
4. When the app stops playing at 100%, the chain is torn down after the idle grace.

Mute uses the same chain with gain 0 (simple, and avoids a second code path).

### Per-app EQ

Each app has one 10-band graphic EQ (32 Hz–16 kHz, ±12 dB) with built-in presets.
It starts **flat**, which is the same as off. Opening the panel does not create a tap.

**Equalizer** in the settings menu (`MixerStore.showEqualizer`, on by default) hides the buttons and hands
every route `EQSettings.off`. Saved curves stay in settings and apply again when it is turned back on.

The IO callback reads a `vDSP_biquad` setup pointer. Changing a band builds the new setup off the
callback and swaps that pointer in on the tap's queue, between callbacks. Flat (every band within
0.05 dB of 0) skips the filters entirely, so the copy stays bit-identical to unity gain.

That unused state stays inside the unity rule:

- An app at 100% (unmuted, unboosted, default device) is **not** kept routed just because an EQ
  exists and is flat. Playing apps at 100% stay untapped; a leftover warm route's
  callback does not run the filters.
- An EQ that is not flat **does** keep a playing app routed at 100%, because otherwise the
  app would play with no processing. Moving a band only swaps coefficients on the route that is
  already running.
- A silent app is not tapped for EQ. Settings are saved and applied the next time it plays. The
  usual 30 s grace still covers a route that was already up.

When the default output device changes (headphones plugged in, AirPods connect), every active chain is rebuilt
against the new device. When an app quits, its chain is destroyed. On app quit, everything is destroyed
(taps are owned by our process, so the system also cleans them up if we crash).

Permission: a tap created without "System Audio Recording" permission is created fine but delivers
silence, and with `.mutedWhenTapped` would silence the app. So `AudioPermission` preflights TCC
(`kTCCServiceAudioCapture`, SPI resolved with `dlsym`) and the engine creates no tap until it is granted;
it requests the prompt on first use and retries failed routes whenever the menu opens.

## Grouping processes into apps

Core Audio reports **process objects** (`kAudioHardwarePropertyProcessObjectList`), often helpers:
Chrome plays audio from `Google Chrome Helper`, Safari from `com.apple.WebKit.GPU`. We attribute each process
to the user-facing app that is *responsible* for it:

1. `responsibility_get_pid_responsible_for_pid` (resolved with `dlsym`, optional) → owning app pid.
2. Fallback: walk parent pids (`proc_pidinfo` / `sysctl KERN_PROC_PID`) until a pid that
   `NSRunningApplication` reports with `.regular` activation policy.
3. Fallback: bundle ID prefix match (`com.google.Chrome.helper` → `com.google.Chrome`).
4. Otherwise show the process under its own name.

Our own process is always excluded. System daemons with no `.regular` owner are hidden.

Chromium browsers and Electron apps open no audio stream for a video that starts muted, so Core Audio reports
nothing. While the mixer is open, `VideoLocks` reads the system's sleep-lock list (`IOPMCopyAssertionsByProcess`,
no permission) and lists the app holding a playing-video lock. Such an app has `hasVideo` but not `isPlaying`:
its level is only saved, and no tap starts until it makes sound. Safari and AVPlayer keep their audio
stream running while muted, so they need none of this. A muted video that is hidden or small holds no lock.

Per-app granularity is the limit: YouTube in Chrome and Spotify are separate (good), but two Chrome tabs share one slider.

## Module ownership and contracts

```
Sources/OrchardMixCore/EQ.swift    10-band curve, presets, biquad math, unity rule
Sources/OrchardMix/
  App/OrchardMixApp.swift          @main, app delegate, lifecycle
  App/MixerPanel.swift           menu bar icon and mixer window
  Audio/CoreAudioUtils.swift     typed AudioObject property get/set helpers
  Audio/ProcessTap.swift         one tap + aggregate device + IOProc + gain + EQ
  Audio/AudioEngine.swift        key → ProcessTap registry, device-change rebuild
  Audio/OutputDevice.swift       default output device name + system volume
  Audio/CallMicrophone.swift     keeps Bluetooth headphones out of call quality
  Audio/AudioPermission.swift    TCC preflight/request for audio capture
  Audio/AudioProcessMonitor.swift discovery + grouping of process objects
  Audio/VideoLocks.swift         apps playing a video that started muted
  Model/MixerStore.swift         observable state, persistence, glue
  UI/*.swift                     SwiftUI menu content
```

### Engine API (Audio/AudioEngine.swift, Audio/OutputDevice.swift)

```swift
import CoreAudio

@MainActor
final class AudioEngine {
    init()
    /// Apply a volume to an app. `volume` is 0...1 linear UI value (engine maps it to a perceptual gain curve).
    /// volume >= 1 && !muted && boost == 1 && deviceUID == nil && !playing → released after idleGrace.
    /// The same mix while playing at 100% is not given a new tap. A leftover tap is kept only
    /// while it can stay as-is; a process or device change drops it instead of rebuilding.
    /// Otherwise a chain exists with that gain. A flat EQ never changes this decision.
    /// Calling repeatedly with the same processObjectIDs only updates gain and EQ coefficients (no rebuild).
    /// A different processObjectIDs set rebuilds an engaged tap. A failed or stalled key stays untapped
    /// until the mix itself changes.
    func apply(key: String, processObjectIDs: [AudioObjectID], volume: Float, muted: Bool,
               boost: Float, deviceUID: String?, eq: EQSettings, playing: Bool)
    /// Tear down the chain for this key, if any.
    func remove(key: String)
    func removeAll()
    /// Last error per key (e.g. permission denied), for display. Nil when healthy.
    private(set) var errors: [String: String]   // observed via onChange
    var onChange: (() -> Void)?
}

@MainActor
final class OutputDevice {
    init()
    var name: String { get }        // default output device name, e.g. "MacBook Pro Speakers"
    var volume: Float { get set }   // 0...1 system volume of default device (virtual main volume)
    var muted: Bool { get set }
    var canSetVolume: Bool { get }
    var onChange: (() -> Void)?     // fires on device switch or external volume change
}
```

### Discovery API (Audio/AudioProcessMonitor.swift)

```swift
struct AudioApp: Identifiable, Equatable {
    let id: String                  // bundle ID of the owning app, or "pid:<n>"
    let name: String
    let pid: pid_t                  // owning app pid (for icon)
    var processObjectIDs: [AudioObjectID]
    var isPlaying: Bool             // any process has kAudioProcessPropertyIsRunningOutput
}

@MainActor
final class AudioProcessMonitor {
    init()
    private(set) var apps: [AudioApp]
    var onChange: (() -> Void)?     // listener-driven (process list + IsRunningOutput + IsRunning), no polling
}
```

## Lightweight rules

- A drag must redraw only the slider and its percent (`LevelLine`, `OutputTile`). Rows read `store.options(for:)`, which leaves
  the level out; reading `settings(for:)` in a row rebuilds its menus and buttons on every tick (about twice the CPU).
- The system slider never reads the volume back after setting it. That read waits on coreaudiod and was most of its drag cost.
- No polling timers. Everything is driven by Core Audio property listeners and NSWorkspace notifications. With the menu closed, process-list and device-list listeners exist only for apps that are not at 100%. Login status is read when the menu opens.
- No audio work for apps that aren't playing, and none for an app at 100% (a leftover route is released 30 s after playback stops or the mix returns to 100%).
- An app that stops, or is paused or muted from the mixer, keeps its row for 5 minutes of silence or until it quits (`HeldMixerRow`). A one-shot drop is scheduled; there is no repeating timer. Short sounds are not held. Apps playing when the mixer closes count too, since clicking a browser to stop a video closes the mixer first. Music players keep their row while they run. The × removes a row until the app plays again; it shows as soon as the app is paused, while a browser may still hold its audio open.
- Realtime IOProc: no allocation, no locks, no Swift runtime calls that allocate; read gain and the EQ setup from raw pointers.
- Release build with `-Osize`, stripped. Target: < 1 MB binary, ~0% CPU idle, ~15–25 MB RSS.

## Hard-won details (verified on device)

- **Permission is per code signature.** Without a valid System Audio Recording grant, a tap is *not* refused:
  it delivers audio attenuated by ~30 dB, while `.mutedWhenTapped` still mutes the app, so "any volume
  below 100% is silent". Ad-hoc signatures change every build, which silently invalidates the grant.
  `scripts/build-app.sh` therefore signs with the first Apple Development / Developer ID identity it finds.
- **A grant applies to processes launched after it.** Taps created before the grant stay attenuated, so the
  app relaunches itself once when permission is first granted.
- **Bluetooth:** tap drift compensation is off for Bluetooth outputs (tap and output share the BT clock;
  compensation causes periodic crackle). They only share it while that output is also the default, where the
  tapped app itself plays. An app sent to Bluetooth from another default keeps compensation on.
  When the nominal sample rate of a route's output **or of the default output** changes (A2DP ↔ hands-free
  as a call starts/ends) the route is rebuilt, because a running aggregate can't follow a rate change.
  Rate changes come in bursts, so the rebuild waits 0.3 s for them to settle.
- **Call quality is a Bluetooth limit, not a routing bug.** Opening a headset's microphone moves the headset to a
  16–24 kHz profile for every app. No tap or EQ can undo that. The way out is to not open that microphone, so
  `CallMicrophone` can make the Mac's own microphone the default input (opt-in, restored on turn-off, on quit
  and while the lid is closed). A call app with its own microphone choice ignores the default input.
- **A mixdown tap's format is not the callback's rate.** It can report 48 kHz while the device runs at 24 kHz.
  Read the aggregate's nominal rate instead (the EQ needs it).
- **Hardware inputs** of the output device are marked unused (`kAudioDevicePropertyIOProcStreamUsage`) so the
  route never counts as microphone use.
- **Calls:** FaceTime/Phone audio is played by `avconferenced` (Continuity calls may also use `callservicesd`).
  Each of those apps keeps its own mixer row. The live call stays on the app that owns it, even if the other
  call app becomes frontmost. Zoom, Teams, and other call apps play from their own processes and helpers, so
  they already get their own rows. Tapping a call can affect echo cancellation on speakers; with headphones it is fine.
- **Seamless sliders need warm routes.** Building a route mutes the app for ~100–300 ms (tap creation +
  aggregate start). Verified with a gap counter in the IO block: with warm routes, 1 → 0.9 → 0.5 → 0.2 → 0 → 0.7×2
  showed 0 gaps and exact gains. When measuring gain changes on a warm route, reset the peaks ~0.5 s after the
  change, or the gain ramp from the previous value inflates the reading.
- **Never list or tap OrchardMix itself** (or another OrchardMix instance): its output is other apps' re-played audio.
- **Leave a call's audio alone while it restarts.** When the default input or output changes, `avconferenced`
  restarts its audio (about 0.35 s on AirPods). On 2026-12-22 the mixer switched the output to AirPods, macOS
  moved the input there 36 ms later, and 94 ms after that `CallMicrophone` moved it back while the FaceTime
  tap was also being rebuilt. `avconferenced` deadlocked in `AudioDeviceStart` (`AUIOIODevicesChanged`) and was
  killed 11 s later, ending the call. So the call's route moves after 1 s without device changes
  (`MixRoute.callSettle`) and the microphone after 2.5 s (`CallMicrophoneRule.settle`). Quitting restores the
  microphone at once.
- **Ducking (why FaceTime below 100% sounded muted).** While a call (or AirPods hearing features) runs,
  `avconferenced` is a *ducker*: coreaudiod scales every other client on the device to 0.178 (-15 dB), and our
  re-played call audio counts as "other".
  Fix: the private device property `kAudioDevicePropertyProcessDuckOptOut` = `'nodk'`, **output scope**, UInt32 1
  (found by disassembling `HALS_Device::HasProperty`; it is what systemsoundserverd uses). Set on the output
  device and the aggregate when a route starts. Verify with
  `log show --process coreaudiod | grep "ducked with a combined volume scalar"`: our pid should read 1.000000.
  It is per process, so apps routed through OrchardMix are not ducked during calls.
- A process tap can't observe audio that another process re-plays from a tap (feedback protection), so
  verify routes by measuring inside the IO callback, not by tapping OrchardMix itself.
- **Screen shares send the original volume.** For a FaceTime share, `replayd` makes its own process tap on the shared
  apps (`SCAudioCaptureSession newAudioTap… includedPidsList`), and a tap hears an app before our gain. Our replay
  belongs to our pid, which isn't on that list. No public API changes what another process's tap hears.
- **Why not set the app's own volume instead?** It would cost nothing while playing and carry into screen shares; a route
  costs about 2.5% of one core. But only Spotify and Music accept it. Browser tabs would need scripts run in the user's
  pages, and an Apple Event permission check to a running Spotify has been seen to hang. So every app uses the route.
- **`IsRunningOutput` does not notify for Spotify.** The value still flips (about 2.5 s after pause, and
  immediately on play), but a listener on that property never fires, on global or output scope. The app then
  stays on "not playing" and a saved volume never starts a route. `kAudioProcessPropertyIsRunning` does
  notify, and `IsRunningOutput` has already updated inside that callback, so listen to both and keep reading
  `IsRunningOutput` as the playing flag.
- **MediaRemote is send-only and blind for us (macOS 15.4+).** `MRMediaRemoteSendCommand` works but always
  hits the system now-playing app; `MRMediaRemoteSendCommandToApp` ignores its bundle ID. The `GetNowPlaying*`
  calls return nothing and the now-playing notifications never arrive. `MRNowPlayingRequest
  .localNowPlayingPlayerPath` does answer, but only once per process (the value never updates), so
  `MediaControls` reads it from a fresh `OrchardMix --now-playing` child (~20 ms) on menu open and after
  playback changes. Its `localIsPlaying`/`localPlaybackState` are stale; use Core Audio plus Spotify/Music's
  distributed notifications. Web audio's now-playing client is a helper (`com.apple.WebKit.GPU`), so map it
  with the responsible PID. Browsers register as now-playing a few seconds after audio starts, and Chrome
  keeps its output running ~8 s after pause.
- **Spotify/Music Apple Events need `com.apple.security.automation.apple-events`** under the hardened runtime,
  plus `NSAppleEventsUsageDescription`. The first event blocks until the Automation prompt is answered, so send
  off the main thread. Browser tab JavaScript over Apple Events is off by default in Chrome and Safari.
