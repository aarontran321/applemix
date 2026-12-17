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
    private let outputs = OutputDevices()
    private var rateListeners: [AudioObjectID: (listener: AudioListener, rate: Double)] = [:]
    private(set) var errors: [String: String] = [:]
    var onChange: (() -> Void)?

    init() {
        outputs.onChange = { [weak self] in self?.outputsChanged() }
    }

    /// A route that is no longer needed (back at 100%, or playback stopped) stays up briefly so a
    /// quick return is only a gain change, then its tap and aggregate are released. Five seconds
    /// covers a track gap without leaving an idle aggregate clocking the output. Apps at 100% are
    /// otherwise never tapped: they play straight through, bit-identical, at no route cost.
    private var idleRemovals: [String: DispatchWorkItem] = [:]
    private static let idleGrace: TimeInterval = 5
    /// Apps last observed playing at 100% with no tap. The next engage hands off so the app is
    /// not muted while the aggregate starts.
    private var playingAtUnity: Set<String> = []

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
        let hadTap = taps[key] != nil
        // Handoff only from audio the listener is already hearing untapped. Starting playback
        // at a saved level still begins muted, so the first sound is not a burst at 100%.
        let handoff = playing && playingAtUnity.contains(key) && !hadTap
        if plan == .unity && playing {
            playingAtUnity.insert(key)
        } else {
            playingAtUnity.remove(key)
        }
        // Spotify at 51% while paused used to start a tap, get no callbacks, and then
        // warn that the volume was "left at 100%" under a slider that still said 51%.
        if MixRoute.defersNewTapUntilPlayback(playing: playing, hasTap: hadTap) {
            remove(key: key)
            return
        }
        let processes = Set(processObjectIDs)
        if plan == .unity {
            // No new tap at 100%. A route that is already up plays at unity until the grace ends.
            // A different device or process set would be a new aggregate, so drop it and play directly.
            guard hadTap, let existing = mixes[key], existing.processes == processes,
                  existing.output == outputs.defaultID else {
                releaseUntapped(key)
                if playing { playingAtUnity.insert(key) }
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
        route(key: key, mix: mix, handoff: handoff)
        // A paused app's aggregate still clocks the output device. Release it like a unity route.
        if playing { idleRemovals.removeValue(forKey: key)?.cancel() } else { scheduleRelease(key) }
        if errors[key] != oldError { onChange?() }
    }

    private func scheduleRelease(_ key: String) {
        guard idleRemovals[key] == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.remove(key: key, keepUnityFlag: self.playingAtUnity.contains(key))
        }
        idleRemovals[key] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleGrace, execute: work)
    }

    /// Drop a tap that unity does not need, without forgetting a playing app at 100%.
    private func releaseUntapped(_ key: String) {
        idleRemovals.removeValue(forKey: key)?.cancel()
        routeAttempts[key] = nil
        if mixes.removeValue(forKey: key) != nil { syncRateListeners() }
        taps[key] = nil
        if errors.removeValue(forKey: key) != nil { onChange?() }
    }

    private func route(key: String, mix: Mix, rebuild: Bool = false, handoff: Bool = false) {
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
        // A retry of a handoff that never muted the app must stay unmuted until it clocks.
        let handoffThis = handoff && (old == nil || old?.awaitingHandoff == true)
        withExtendedLifetime(old) { start(key: key, mix: mix, warning: warning, handoff: handoffThis) }
    }

    func remove(key: String, keepUnityFlag: Bool = false) {
        idleRemovals.removeValue(forKey: key)?.cancel()
        routeAttempts[key] = nil
        if !keepUnityFlag { playingAtUnity.remove(key) }
        if mixes.removeValue(forKey: key) != nil { syncRateListeners() }
        taps[key] = nil
        if errors.removeValue(forKey: key) != nil { onChange?() }
    }

    func removeAll() {
        idleRemovals.values.forEach { $0.cancel() }
        idleRemovals.removeAll()
        playingAtUnity.removeAll()
        mixes.removeAll()
        rateListeners.removeAll()
        taps.removeAll()
        if !errors.isEmpty {
            errors.removeAll()
            onChange?()
        }
    }

    private func outputsChanged() {
        let oldErrors = errors
        // A route already waiting to be released is not worth a new aggregate on the new device.
        for key in Array(idleRemovals.keys) {
            remove(key: key, keepUnityFlag: playingAtUnity.contains(key))
        }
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
        for key in Array(idleRemovals.keys) where mixes[key]?.output == id {
            remove(key: key, keepUnityFlag: playingAtUnity.contains(key))
        }
        for (key, mix) in mixes where mix.output == id { route(key: key, mix: mix, rebuild: true) }
        if errors != oldErrors { onChange?() }
    }

    private var requestingPermission = false

    private func start(key: String, mix: Mix, warning: String?, handoff: Bool = false) {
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
            let tap = try ProcessTap(processes: mix.processes, output: mix.output, gain: mix.gain, eq: mix.eq,
                                     handoff: handoff)
            taps[key] = tap
            errors[key] = warning
            if handoff { finishHandoff(key: key, tap: tap) }
            verify(key: key, tap: tap)
        } catch {
            errors[key] = error.localizedDescription
        }
    }

    /// The app keeps playing directly until a handoff route clocks; then the tap mutes it and the
    /// route takes over, ramping from unity. Checks only while a route is starting.
    private func finishHandoff(key: String, tap: ProcessTap, tries: Int = 0) {
        guard taps[key] === tap, tap.awaitingHandoff else { return }
        if tap.isRunning {
            tap.completeHandoff()
            return
        }
        guard tries < 150 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { [weak self, weak tap] in
            guard let self, let tap else { return }
            self.finishHandoff(key: key, tap: tap, tries: tries + 1)
        }
    }

    /// The tapped app is muted as soon as a non-handoff tap exists. If our replacement output never
    /// starts, drop the route so the app plays normally again rather than staying silent.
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
                let stillHandoff = tap.awaitingHandoff
                self.routeAttempts[key] = self.routeAttempts[key, default: 0] + 1
                self.route(key: key, mix: mix, rebuild: true, handoff: stillHandoff)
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
