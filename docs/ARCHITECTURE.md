# AppleMix — architecture

A menu bar per-app volume mixer for macOS 14.4+. No kernel extension, no virtual audio driver:
it uses the public **Core Audio process tap** API (`AudioHardwareCreateProcessTap` + `CATapDescription`).

## How per-app volume works

An app at 100% (unmuted, unboosted, default device, EQ off or flat) is **not tapped**. It plays
straight through, bit-identical, whether or not it is playing. A route exists only while volume, mute,
boost, a chosen output, or a shaping EQ needs one. Moving off 100% while audio is already playing hands
off: the tap starts unmuted, and once the aggregate clocks it mutes the app and ramps from unity, so the
build does not punch a silence gap. A route that is no longer needed (back at 100%, or playback stopped)
stays up for 5 s (`AudioEngine.idleGrace`) so a quick return is only a gain change, then the tap and
aggregate are released.

A route is:

1. Create a process tap on that app's audio process objects with `muteBehavior = .mutedWhenTapped`
   (a handoff from untapped playback starts unmuted, then flips once the route clocks).
   While we read a muted tap, the app's original output is silenced by the system.
2. Create a **private** aggregate device (`kAudioAggregateDeviceIsPrivateKey = 1`) whose main
   sub-device is the current default output device and whose tap list contains the tap
   (`kAudioAggregateDeviceTapListKey`, drift compensation off when the tap and the output share a clock,
   `kAudioAggregateDeviceTapAutoStartKey = 1`).
3. Install an IOProc (`AudioDeviceCreateIOProcIDWithBlock` with a NULL queue, so the block runs on the
   device thread) that copies the tap's input buffers to the output buffers multiplied by a gain
   (smoothed per buffer to avoid zipper noise), then `AudioDeviceStart`. The aggregate asks for 2048
   frames per buffer when the device allows it, so the HAL wakes less often; the ramp is still one
   line across that buffer. If that app's EQ is on and not flat, the same callback runs a 10-band
   peaking EQ on the samples it just wrote.
4. When the route is no longer needed, the chain is torn down after the 5 s idle grace.

Mute uses the same chain with gain 0 (simple, and avoids a second code path).

### Per-app EQ

Each app has one 10-band graphic EQ (32 Hz–16 kHz, ±12 dB, the same curves as Fine Tune's presets).
It starts **off and flat**. The panel only stores a curve; it does not create a tap by itself.

The IO callback reads a `vDSP_biquad` setup pointer. Changing a band builds the new setup off the
callback and publishes the pointer with an atomic swap; the old setup is freed only once the callback
has left. Flat (every band within 0.05 dB of 0) or off skips the filters entirely, so a unity copy
stays bit-identical.

That unused state stays inside the unity rule:

- An app at 100% (unmuted, unboosted, default device) is **not** tapped just because an EQ exists
  and is off or flat. It plays straight through.
- An EQ that is on and not flat **does** keep a playing app routed at 100%, because otherwise the
  app would play with no processing. Moving a band only swaps coefficients on the route that is
  already running.
- A silent app is not tapped for EQ. Settings are saved and applied the next time it plays. The
  5 s grace still covers a route that was already up.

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

Per-app granularity is the limit: YouTube in Chrome and Spotify are separate (good), but two Chrome tabs share one slider.

## Module ownership and contracts

```
Sources/AppleMixCore/EQ.swift    10-band curve, presets, biquad math, unity rule
Sources/AppleMix/
  App/AppleMixApp.swift          @main, MenuBarExtra(.window), lifecycle      (lead)
  Audio/CoreAudioUtils.swift     typed AudioObject property get/set helpers    (Engine worker)
  Audio/ProcessTap.swift         one tap + aggregate device + IOProc + gain + EQ (Engine worker)
  Audio/AudioEngine.swift        key → ProcessTap registry, device-change rebuild (Engine worker)
  Audio/OutputDevice.swift       default output device name + system volume    (Engine worker)
  Audio/AudioPermission.swift    TCC preflight/request for audio capture       (lead)
  Audio/AudioProcessMonitor.swift discovery + grouping of process objects      (UI worker)
  Model/MixerStore.swift         observable state, persistence, glue           (UI worker)
  UI/*.swift                     SwiftUI menu content                           (UI worker)
```

### Engine API (Audio/AudioEngine.swift, Audio/OutputDevice.swift)

```swift
import CoreAudio

@MainActor
final class AudioEngine {
    init()
    /// Apply a volume to an app. `volume` is 0...1 linear UI value (engine maps it to a perceptual gain curve).
    /// volume >= 1 && !muted && boost == 1 && deviceUID == nil → not tapped (an existing route
    /// plays at unity until idleGrace, then drops), unless `eq` is on and not flat while playing.
    /// Otherwise a chain exists with that gain. Off or flat EQ never changes this decision.
    /// Calling repeatedly with the same processObjectIDs only updates gain and EQ coefficients (no rebuild).
    /// A different processObjectIDs set rebuilds the tap.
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

- No polling timers. Everything is driven by Core Audio property listeners and NSWorkspace notifications.
- No audio work at 100%. A route that playback has left is released 5 s later.
- Realtime IOProc: no allocation, no locks, no Swift runtime calls that allocate; read gain and the EQ setup from raw pointers.
- Release build with `-Osize`, stripped. Target: < 1 MB binary, ~0% CPU idle, ~15–25 MB RSS.

## Hard-won details (verified on device)

- **Permission is per code signature.** Without a valid System Audio Recording grant, a tap is *not* refused:
  it delivers audio attenuated by ~30 dB, while `.mutedWhenTapped` still mutes the app, so "any volume
  below 100% is silent". Ad-hoc signatures change every build, which silently invalidates the grant.
  `scripts/build-app.sh` therefore signs with the first Apple Development / Developer ID identity it finds.
- **A grant applies to processes launched after it.** Taps created before the grant stay attenuated, so the
  app relaunches itself once when permission is first granted.
- **Shared clocks:** tap drift compensation is off for built-in and Bluetooth outputs (the tap already
  shares that clock; on Bluetooth, compensation inserts samples against a false offset and crackles).
  USB and HDMI keep it. When the output's nominal sample rate changes (A2DP ↔ hands-free
  as a call starts/ends) every route is rebuilt, because a running aggregate can't follow a rate change.
- **Hardware inputs** of the output device are marked unused (`kAudioDevicePropertyIOProcStreamUsage`) so the
  route never counts as microphone use.
- **Calls:** FaceTime/Phone audio is played by `avconferenced`, which is attributed to whichever call app is
  running. Tapping a call can affect echo cancellation on speakers; with headphones it is fine.
- **Building a route mutes the app for ~100–300 ms** (tap creation + aggregate start) if the tap is created
  already muted. A slider move from an untapped 100% uses a handoff instead: the tap starts unmuted, and
  the first clocked buffer ramps from unity to the new gain. Gain changes on a route that is already
  running are a per-buffer ramp (click-free). When measuring a gain change, reset the peaks ~0.5 s after
  the change, or the ramp from the previous value inflates the reading.
- **Never list or tap AppleMix itself** (or another AppleMix instance): its output is other apps' re-played audio.
- **Ducking (why FaceTime below 100% sounded muted).** While a call (or AirPods hearing features) runs,
  `avconferenced` is a *ducker*: coreaudiod scales every other client on the device to 0.178 (-15 dB), and our
  re-played call audio counts as "other". FineTune has the same problem (its docs say to exclude call apps).
  Fix: the private device property `kAudioDevicePropertyProcessDuckOptOut` = `'nodk'`, **output scope**, UInt32 1
  (found by disassembling `HALS_Device::HasProperty`; it is what systemsoundserverd uses). Set on the output
  device and the aggregate when a route starts. Verify with
  `log show --process coreaudiod | grep "ducked with a combined volume scalar"`: our pid should read 1.000000.
  It is per process, so apps routed through AppleMix are not ducked during calls.
- A process tap can't observe audio that another process re-plays from a tap (feedback protection), so
  verify routes by measuring inside the IO callback, not by tapping AppleMix itself.
- **`IsRunningOutput` does not notify for Spotify.** The value still flips (about 2.5 s after pause, and
  immediately on play), but a listener on that property never fires, on global or output scope. The app then
  stays on "not playing" and a saved volume never starts a route. `kAudioProcessPropertyIsRunning` does
  notify, and `IsRunningOutput` has already updated inside that callback, so listen to both and keep reading
  `IsRunningOutput` as the playing flag.
