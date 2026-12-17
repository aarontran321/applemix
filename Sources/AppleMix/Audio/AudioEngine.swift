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
    /// Created with the first real route and dropped when nothing is routed, so an idle
    /// menu-closed launch does not sit on the device-list listeners.
    private var outputs: OutputDevices?
    private var rateListeners: [AudioObjectID: (listener: AudioListener, rate: Double)] = [:]
    private(set) var errors: [String: String] = [:]
    var onChange: (() -> Void)?

    /// A route that is no longer needed (back at 100%, or its app stopped playing) is kept for a
    /// grace period so a quick change back is only a gain change, then released. Apps at 100%
    /// are otherwise never tapped: they play straight to their device at zero cost.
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
        let processes = Set(processObjectIDs)
        if plan == .unity {
            // No new tap at 100%. A route that exists plays at unity until the grace ends.
            // Moving back to the default device is a rebuild anyway, so let the app play directly now.
            guard taps[key] != nil, mixes[key]?.processes == processes,
                  mixes[key]?.output == outputs?.defaultID else {
                remove(key: key)
                return
            }
            route(key: key, mix: Mix(processes: processes, gain: 1, deviceUID: nil, eq: eq))
            scheduleRelease(key)
            return
        }
        let value = min(1, max(0, volume))
        let mix = Mix(processes: processes, gain: muted ? 0 : value * value * boost,
                      deviceUID: deviceUID, eq: eq)
        let oldError = errors[key]
        route(key: key, mix: mix)
        // A paused app's route still clocks its output device; release it like a unity route.
        if playing { idleRemovals.removeValue(forKey: key)?.cancel() } else { scheduleRelease(key) }
        if errors[key] != oldError { onChange?() }
    }

    private func scheduleRelease(_ key: String) {
        guard idleRemovals[key] == nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.remove(key: key) }
        idleRemovals[key] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleGrace, execute: work)
    }

    /// Build the route at the current mix before a slider drag, so the drag only changes gain.
    /// Measured alternative: building the tap mid-drag mutes the app for about 30 ms (macOS
    /// applies the mute when the tap is created, and the replacement output starts one aggregate
    /// spin-up later). Grabbing the slider pays that once, up front.
    func prepare(key: String, processObjectIDs: [AudioObjectID], volume: Float, muted: Bool,
                 boost: Float, deviceUID: String?, eq: EQSettings, playing: Bool) {
        guard playing, taps[key] == nil, !processObjectIDs.isEmpty else { return }
        let value = min(1, max(0, volume))
        idleRemovals.removeValue(forKey: key)?.cancel()
        route(key: key, mix: Mix(processes: Set(processObjectIDs),
                                 gain: muted ? 0 : value * value * boost,
                                 deviceUID: deviceUID, eq: eq))
    }

    private func outputList() -> OutputDevices {
        if let outputs { return outputs }
        let created = OutputDevices()
        created.onChange = { [weak self] in self?.outputsChanged() }
        outputs = created
        return created
    }

    private func route(key: String, mix: Mix, rebuild: Bool = false) {
        var mix = mix
        let outputs = outputList()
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
        if mixes.removeValue(forKey: key) != nil { syncRateListeners() }
        taps[key] = nil
        if mixes.isEmpty { outputs = nil }
        if errors.removeValue(forKey: key) != nil { onChange?() }
    }

    func removeAll() {
        idleRemovals.values.forEach { $0.cancel() }
        idleRemovals.removeAll()
        mixes.removeAll()
        rateListeners.removeAll()
        taps.removeAll()
        outputs = nil
        if !errors.isEmpty {
            errors.removeAll()
            onChange?()
        }
    }

    private func outputsChanged() {
        let oldErrors = errors
        // Routes waiting to be released aren't worth rebuilding on a new device.
        for key in idleRemovals.keys { remove(key: key) }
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
        for key in idleRemovals.keys where mixes[key]?.output == id { remove(key: key) }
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
            errors[key] = warning
            verify(key: key, tap: tap)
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
            self.errors[key] = MixRoute.routeNotApplied
            self.onChange?()
        }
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
        for (key, mix) in mixes where taps[key] == nil { route(key: key, mix: mix) }
        if errors != oldErrors { onChange?() }
    }
}
