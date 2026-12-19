import AppleMixCore
import CoreAudio
import Foundation

@MainActor
final class AudioEngine {
    // Keep the requested mix even if a device temporarily disappears during a switch.
    private struct Mix {
        let processes: Set<AudioObjectID>
        let gain: Float
        let deviceUID: String?
        let eq: EQSettings
        var deviceName: String?
        var output = AudioObjectID(kAudioObjectUnknown)
    }

    private var mixes: [String: Mix] = [:]
    private var taps: [String: ProcessTap] = [:]
    /// How many times the current mix has been rebuilt because its output never clocked.
    private var routeAttempts: [String: Int] = [:]
    /// Last IO callback count seen for a running tap. A frozen count means the tap stalled.
    private var lastCallbacks: [String: UInt32] = [:]
    /// Consecutive watchdog ticks with no new callback after the tap had started.
    private var stallTicks: [String: Int] = [:]
    /// Keys whose tap stalled. Held untapped so the app plays directly until a retry.
    private var stalled: Set<String> = []
    private var watchdog: DispatchWorkItem?
    private static let watchdogInterval: TimeInterval = 1
    /// Two missed seconds after the route had been clocking.
    private static let stallLimit = 2
    private let outputs = OutputDevices()
    private var rateListeners: [AudioObjectID: (listener: AudioListener, rate: Double)] = [:]
    private(set) var errors: [String: String] = [:]
    var onChange: (() -> Void)?

    init() {
        outputs.onChange = { [weak self] in self?.outputsChanged() }
    }

    /// Routes kept at unity for playing apps, so the first slider move is a gain change, not a
    /// route build (building mutes the app while a device spins up: an audible pause).
    /// Idle unity routes are dropped after a grace period.
    private var idleRemovals: [String: DispatchWorkItem] = [:]
    private static let idleGrace: TimeInterval = 30

    /// `eq` that is off or flat does not change the unity rule. An EQ that is on and not flat
    /// keeps a playing app routed at 100% so the callback can run it. A silent app is not tapped for EQ.
    func apply(key: String, processObjectIDs: [AudioObjectID], volume: Float, muted: Bool,
               boost: Float, deviceUID: String?, eq: EQSettings = .off, playing: Bool = false) {
        let plan = MixRoute.plan(volume: volume, muted: muted, boost: boost, deviceUID: deviceUID,
                                 eq: eq, playing: playing)
        guard !processObjectIDs.isEmpty else {
            remove(key: key)
            return
        }
        // Spotify at 51% while paused used to start a tap, get no callbacks, and then
        // warn that the volume was "left at 100%" under a slider that still said 51%.
        if MixRoute.defersNewTapUntilPlayback(playing: playing, hasTap: taps[key] != nil) {
            remove(key: key)
            return
        }
        if stalled.contains(key) {
            // A stalled tap already dropped. Leave the app playing directly until retryFailed
            // or the user changes this row's mix.
            if plan == .unity {
                remove(key: key)
                return
            }
            let value = min(1, max(0, volume))
            let mix = Mix(processes: Set(processObjectIDs), gain: muted ? 0 : value * value * boost,
                          deviceUID: deviceUID, eq: eq)
            if let previous = mixes[key], previous.processes == mix.processes, previous.gain == mix.gain,
               previous.deviceUID == mix.deviceUID, previous.eq == mix.eq {
                return
            }
            stalled.remove(key)
        }
        if plan == .unity {
            if !playing {
                // Keep a warm route through short gaps (track changes), then let the app play directly.
                // No new tap for a silent app, including one whose EQ is on.
                guard taps[key] != nil else {
                    remove(key: key)
                    return
                }
                route(key: key, mix: Mix(processes: Set(processObjectIDs), gain: 1, deviceUID: nil, eq: eq))
                if idleRemovals[key] == nil {
                    let work = DispatchWorkItem { [weak self] in self?.remove(key: key) }
                    idleRemovals[key] = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleGrace, execute: work)
                }
                return
            }
            // Apps at 100% play straight to the device. A leftover warm route is released
            // after the idle grace so a stall cannot keep a unity app muted.
            guard taps[key] != nil else {
                remove(key: key)
                return
            }
            route(key: key, mix: Mix(processes: Set(processObjectIDs), gain: 1, deviceUID: nil, eq: eq))
            if idleRemovals[key] == nil {
                let work = DispatchWorkItem { [weak self] in self?.remove(key: key) }
                idleRemovals[key] = work
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleGrace, execute: work)
            }
            return
        }
        idleRemovals.removeValue(forKey: key)?.cancel()
        let value = min(1, max(0, volume))
        let mix = Mix(processes: Set(processObjectIDs), gain: muted ? 0 : value * value * boost,
                      deviceUID: deviceUID, eq: eq)
        let oldError = errors[key]
        route(key: key, mix: mix)
        if errors[key] != oldError { onChange?() }
    }

    private func route(key: String, mix: Mix, rebuild: Bool = false) {
        var mix = mix
        let selected = outputs.devices.first { $0.uid == mix.deviceUID }
        mix.output = selected?.id ?? outputs.defaultID
        var warning: String?
        if let uid = mix.deviceUID {
            if let selected {
                mix.deviceName = selected.name
            } else {
                if mixes[key]?.deviceUID == uid { mix.deviceName = mixes[key]?.deviceName }
                let fallback = outputs.devices.first { $0.id == mix.output }?.name ?? "System Output"
                warning = "\(mix.deviceName ?? "Selected output") isn't connected — using \(fallback)"
            }
        }
        let previous = mixes.updateValue(mix, forKey: key)
        if previous?.output != mix.output { syncRateListeners() }
        if !rebuild, let previous, previous.processes == mix.processes, previous.output == mix.output,
           let tap = taps[key] {
            if previous.gain != mix.gain { tap.setGain(mix.gain) }
            if previous.eq != mix.eq { tap.setEQ(mix.eq) }
            errors[key] = warning
            if tap.isRunning { routeAttempts[key] = 0 }
            return
        }
        // Keep the old tap muting the app until its replacement starts.
        let old = taps.removeValue(forKey: key)
        withExtendedLifetime(old) { start(key: key, mix: mix, warning: warning) }
    }

    func remove(key: String) {
        idleRemovals.removeValue(forKey: key)?.cancel()
        routeAttempts[key] = nil
        lastCallbacks[key] = nil
        stallTicks[key] = nil
        stalled.remove(key)
        if mixes.removeValue(forKey: key) != nil { syncRateListeners() }
        taps[key] = nil
        if taps.isEmpty { stopWatchdog() }
        if errors.removeValue(forKey: key) != nil { onChange?() }
    }

    func removeAll() {
        idleRemovals.values.forEach { $0.cancel() }
        idleRemovals.removeAll()
        mixes.removeAll()
        rateListeners.removeAll()
        taps.removeAll()
        lastCallbacks.removeAll()
        stallTicks.removeAll()
        stalled.removeAll()
        stopWatchdog()
        if !errors.isEmpty {
            errors.removeAll()
            onChange?()
        }
    }

    private func outputsChanged() {
        let oldErrors = errors
        for (key, mix) in mixes { route(key: key, mix: mix) }
        if errors != oldErrors { onChange?() }
    }

    private func syncRateListeners() {
        let used = Set(mixes.values.map(\.output))
        rateListeners = rateListeners.filter { used.contains($0.key) }
        for id in used where id != kAudioObjectUnknown && rateListeners[id] == nil {
            if let listener = AudioListener(id, kAudioDevicePropertyNominalSampleRate, onChange: { [weak self] in
                self?.rateChanged(on: id)
            }) {
                let rate = try? id.getProperty(kAudioDevicePropertyNominalSampleRate, default: 0.0)
                rateListeners[id] = (listener, rate ?? 0)
            }
        }
    }

    // A running aggregate can't follow a rate change (e.g. Bluetooth switching to hands-free).
    private func rateChanged(on id: AudioObjectID) {
        guard let previous = rateListeners[id],
              let rate = try? id.getProperty(kAudioDevicePropertyNominalSampleRate, default: 0.0),
              rate > 0, rate != previous.rate else { return }
        rateListeners[id]?.rate = rate
        let oldErrors = errors
        for (key, mix) in mixes where mix.output == id { route(key: key, mix: mix, rebuild: true) }
        if errors != oldErrors { onChange?() }
    }

    private var requestingPermission = false

    private func start(key: String, mix: Mix, warning: String?) {
        // Without permission a tap delivers silence while still muting the app, so never
        // create one until access is confirmed.
        switch AudioPermission.status {
        case .authorized, .unavailable:
            break
        case .denied:
            errors[key] = "System Audio Recording permission is off for AppleMix"
            return
        case .undetermined:
            errors[key] = "Waiting for System Audio Recording permission"
            requestPermission()
            return
        }
        do {
            let tap = try ProcessTap(processes: mix.processes, output: mix.output, gain: mix.gain, eq: mix.eq)
            taps[key] = tap
            lastCallbacks[key] = tap.callbackCount
            stallTicks[key] = 0
            errors[key] = warning
            verify(key: key, tap: tap)
            armWatchdog()
        } catch {
            errors[key] = error.localizedDescription
        }
    }

    /// The tapped app is muted as soon as the tap exists. If our replacement output never starts,
    /// drop the route so the app plays normally again rather than staying silent.
    private func verify(key: String, tap: ProcessTap) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self, weak tap] in
            guard let self, let tap, self.taps[key] === tap, !tap.isRunning else {
                if tap?.isRunning == true { self?.routeAttempts[key] = 0 }
                return
            }
            // AirPods (and Spotify's audio client) sometimes miss the first start.
            // One rebuild before giving up, otherwise the app is left playing at full level
            // while the slider still shows the requested volume.
            if self.routeAttempts[key, default: 0] < 1, let mix = self.mixes[key] {
                self.routeAttempts[key] = self.routeAttempts[key, default: 0] + 1
                self.route(key: key, mix: mix, rebuild: true)
                return
            }
            self.routeAttempts[key] = nil
            self.taps[key] = nil
            self.lastCallbacks[key] = nil
            self.stallTicks[key] = nil
            if self.taps.isEmpty { self.stopWatchdog() }
            self.errors[key] = MixRoute.routeNotApplied
            self.onChange?()
        }
    }

    /// A tap that started and then stopped clocking leaves the app muted with no replacement
    /// audio. Drop it so the app plays directly. Do not rebuild immediately: the same stall
    /// would mute the app again.
    private func armWatchdog() {
        guard watchdog == nil, !taps.isEmpty else { return }
        let work = DispatchWorkItem { [weak self] in self?.checkStalls() }
        watchdog = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.watchdogInterval, execute: work)
    }

    private func stopWatchdog() {
        watchdog?.cancel()
        watchdog = nil
    }

    private func checkStalls() {
        watchdog = nil
        let oldErrors = errors
        for (key, tap) in taps {
            let current = tap.callbackCount
            let previous = lastCallbacks[key] ?? current
            if MixRoute.tapStalled(started: tap.isRunning, previous: previous, current: current) {
                let ticks = stallTicks[key, default: 0] + 1
                stallTicks[key] = ticks
                if ticks >= Self.stallLimit {
                    taps[key] = nil
                    lastCallbacks[key] = nil
                    stallTicks[key] = nil
                    stalled.insert(key)
                    errors[key] = MixRoute.routeStalled
                    if taps.isEmpty { stopWatchdog() }
                }
            } else {
                stallTicks[key] = 0
                lastCallbacks[key] = current
            }
        }
        if errors != oldErrors { onChange?() }
        if !taps.isEmpty { armWatchdog() }
    }

    private func requestPermission() {
        guard !requestingPermission else { return }
        requestingPermission = true
        AudioPermission.request { [weak self] granted in
            guard let self else { return }
            self.requestingPermission = false
            if granted {
                // A grant only applies to processes launched after it; taps made now would
                // still receive attenuated audio. Relaunch once (saved settings re-apply).
                AudioPermission.relaunch()
                return
            }
            let oldErrors = self.errors
            for key in self.mixes.keys where self.taps[key] == nil {
                self.errors[key] = "System Audio Recording permission is off for AppleMix"
            }
            if self.errors != oldErrors { self.onChange?() }
        }
    }

    /// Re-attempt routes that failed (e.g. after the user enables permission in System Settings).
    func retryFailed() {
        let oldErrors = errors
        stalled.removeAll()
        for (key, mix) in mixes where taps[key] == nil { route(key: key, mix: mix) }
        if errors != oldErrors { onChange?() }
    }
}
