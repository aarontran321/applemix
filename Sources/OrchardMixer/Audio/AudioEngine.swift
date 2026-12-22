import OrchardMixerCore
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
        /// True when this mix is a leftover 100% tap kept only through the idle grace.
        var unity = false
        var deviceName: String?
        var output = AudioObjectID(kAudioObjectUnknown)
        /// Default output when the route was built. The app itself plays there, so the tap follows
        /// that device's clock even when the route sends the app somewhere else.
        var source = AudioObjectID(kAudioObjectUnknown)
    }

    private var mixes: [String: Mix] = [:]
    private var taps: [String: ProcessTap] = [:]
    /// Routes being started off the main thread. Starting one waits on coreaudiod, and on the main
    /// thread that froze a slider mid-drag. Gain changes meanwhile go to the new and the old route.
    @MainActor
    private final class Build {
        let tap: ProcessTap
        let old: ProcessTap?
        let mix: Mix
        /// The processes or device changed since the start began. Build again when it ends.
        var outdated = false

        init(tap: ProcessTap, old: ProcessTap?, mix: Mix) {
            self.tap = tap
            self.old = old
            self.mix = mix
        }

        func setGain(_ gain: Float) {
            tap.setGain(gain)
            old?.setGain(gain)
        }
    }
    private var builds: [String: Build] = [:]
    /// The app is muted while its route starts. Give up after this and let it play directly.
    private static let buildLimit: TimeInterval = 5
    /// How many times the current mix has been rebuilt because its output never clocked.
    private var routeAttempts: [String: Int] = [:]
    /// Last IO callback count seen for a running tap. A frozen count means the tap stalled.
    private var lastCallbacks: [String: UInt32] = [:]
    /// Last successful tap-copy count. Callbacks can keep moving while the copy writes silence.
    private var lastCopies: [String: UInt32] = [:]
    /// Consecutive watchdog ticks with no new callback, or with callbacks that wrote silence.
    private var stallTicks: [String: Int] = [:]
    /// Keys whose tap failed or stalled, and when. Held untapped so the app plays directly until the
    /// mix changes, or the device change that broke the route finishes (`releaseRecentHold`).
    private var stalled: [String: TimeInterval] = [:]
    private var watchdog: DispatchWorkItem?
    private static let watchdogInterval: TimeInterval = 1
    /// Two missed seconds after the route had been clocking.
    private static let stallLimit = 2
    private let outputs = OutputDevices()
    private var rateListeners: [AudioObjectID: (listener: AudioListener, rate: Double)] = [:]
    /// Devices whose rate moved since the last rebuild. A call starting on Bluetooth changes the rate
    /// several times in a row; rebuilding once it settles avoids a mute per step.
    private var changedRates: Set<AudioObjectID> = []
    private var rateRebuild: DispatchWorkItem?
    private static let rateSettle: TimeInterval = 0.3
    /// FaceTime restarts its own audio when a device changes. Building or dropping its tap during that
    /// restart can deadlock it, which ends the call, so its route waits for the devices to go quiet.
    private var callSettle: DispatchWorkItem?
    private var callNeedsRebuild = false
    /// Kept even while no call has a route: a call can start right after a switch, or OrchardMixer can.
    private var lastDeviceChange = ProcessInfo.processInfo.systemUptime
    /// Held keys whose mix changed too soon after the hold. Each gets one retry when the wait is over.
    private var heldRetries: [String: DispatchWorkItem] = [:]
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
        if MixRoute.defersNewTapUntilPlayback(playing: playing, hasTap: hasRoute(key)) {
            remove(key: key)
            return
        }
        if stalled[key] != nil {
            // A failed or stalled tap already dropped. Leave the app playing directly until
            // the user changes this row's mix. Helper churn, unrelated device changes, and menu-open
            // retry must not mute the app again.
            if plan == .unity {
                remove(key: key)
                return
            }
            let value = min(1, max(0, volume))
            var mix = Mix(processes: Set(processObjectIDs), gain: muted ? 0 : value * value * boost,
                          deviceUID: deviceUID, eq: eq)
            if let previous = mixes[key], previous.gain == mix.gain,
               previous.deviceUID == mix.deviceUID, previous.eq == mix.eq {
                keepHeld(key: key, mix: &mix, previous: previous)
                return
            }
            // A drag changes the mix many times a second. Retrying on each step would mute the app
            // over and over, so space the retries out and finish with the level the drag ended on.
            let heldFor = ProcessInfo.processInfo.systemUptime - (stalled[key] ?? 0)
            let wait = MixRoute.heldRetryDelay(heldFor: heldFor)
            if let previous = mixes[key], previous.deviceUID == mix.deviceUID, wait > 0 {
                keepHeld(key: key, mix: &mix, previous: previous)
                scheduleHeldRetry(key, after: wait)
                return
            }
            clearHold(key)
        }
        if plan == .unity {
            if !playing {
                // Keep a warm route through short gaps (track changes), then let the app play directly.
                // No new tap for a silent app, including one whose EQ is on.
                guard hasRoute(key) else {
                    remove(key: key)
                    return
                }
                keepUnityLeftover(key: key, processes: Set(processObjectIDs), eq: eq)
                return
            }
            // Apps at 100% play straight to the device. A leftover warm route is kept only
            // while the same tap can stay up; a process or device change drops it instead of
            // rebuilding a mute.
            guard hasRoute(key) else {
                remove(key: key)
                return
            }
            keepUnityLeftover(key: key, processes: Set(processObjectIDs), eq: eq)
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

    /// Build the route at the current mix before a slider drag, so the drag only changes gain.
    /// A stalled key stays untapped: grabbing the slider is not a mix change.
    func prepare(key: String, processObjectIDs: [AudioObjectID], volume: Float, muted: Bool,
                 boost: Float, deviceUID: String?, eq: EQSettings, playing: Bool) {
        guard playing, !hasRoute(key), !processObjectIDs.isEmpty else { return }
        guard stalled[key] == nil else { return }
        let value = min(1, max(0, volume))
        idleRemovals.removeValue(forKey: key)?.cancel()
        route(key: key, mix: Mix(processes: Set(processObjectIDs),
                                 gain: muted ? 0 : value * value * boost,
                                 deviceUID: deviceUID, eq: eq))
    }

    private func hasRoute(_ key: String) -> Bool { taps[key] != nil || builds[key] != nil }

    private func keepHeld(key: String, mix: inout Mix, previous: Mix) {
        mix.deviceName = previous.deviceName
        mix.output = previous.output
        mix.source = previous.source
        mixes[key] = mix
    }

    private func scheduleHeldRetry(_ key: String, after delay: TimeInterval) {
        guard heldRetries[key] == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.heldRetries[key] = nil
            guard self.stalled[key] != nil, let mix = self.mixes[key] else { return }
            self.clearHold(key)
            let oldError = self.errors[key]
            self.route(key: key, mix: mix)
            if self.errors[key] != oldError { self.onChange?() }
        }
        heldRetries[key] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func clearHold(_ key: String) {
        stalled[key] = nil
        heldRetries.removeValue(forKey: key)?.cancel()
    }

    /// Keep a leftover 100% tap only when it can stay as-is. Never rebuild it.
    private func keepUnityLeftover(key: String, processes: Set<AudioObjectID>, eq: EQSettings) {
        guard hasRoute(key), let previous = mixes[key] else {
            remove(key: key)
            return
        }
        let output = previous.deviceUID.flatMap { uid in outputs.devices.first { $0.uid == uid }?.id }
            ?? outputs.defaultID
        let settling = callSettle != nil && Self.isCall(key)
        if settling {
            // Dropping the tap now would disturb the call as much as building one.
            if previous.processes != processes { callNeedsRebuild = true }
        } else if previous.processes != processes || previous.output != output {
            remove(key: key)
            return
        }
        var mix = Mix(processes: processes, gain: 1, deviceUID: nil, eq: eq, unity: true)
        mix.output = previous.output
        mix.source = previous.source
        mix.deviceName = previous.deviceName
        mixes[key] = mix
        setGain(1, key: key)
        if previous.eq != eq { taps[key]?.setEQ(eq) }
        if idleRemovals[key] == nil {
            let work = DispatchWorkItem { [weak self] in self?.remove(key: key) }
            idleRemovals[key] = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleGrace, execute: work)
        }
    }

    private func setGain(_ gain: Float, key: String) {
        taps[key]?.setGain(gain)
        builds[key]?.setGain(gain)
    }

    private static func isCall(_ key: String) -> Bool {
        CallAttribution.isCallApp(key) || CallAttribution.isCallService(key)
    }

    private func route(key: String, mix: Mix, rebuild: Bool = false) {
        if stalled[key] != nil { return }
        var mix = mix
        if Self.isCall(key), callSettle == nil,
           ProcessInfo.processInfo.systemUptime - lastDeviceChange < MixRoute.callSettle {
            waitForCallToSettle()
        }
        if callSettle != nil, Self.isCall(key) {
            // Follow the slider on the route that is up. `settleCalls` moves or builds it.
            let previous = mixes[key]
            mix.deviceName = previous?.deviceName
            mix.output = previous?.output ?? AudioObjectID(kAudioObjectUnknown)
            mix.source = previous?.source ?? AudioObjectID(kAudioObjectUnknown)
            mixes[key] = mix
            if rebuild || previous?.processes != mix.processes { callNeedsRebuild = true }
            setGain(mix.gain, key: key)
            if previous?.eq != mix.eq { taps[key]?.setEQ(mix.eq) }
            if previous == nil { syncRateListeners() }
            return
        }
        let selected = outputs.devices.first { $0.uid == mix.deviceUID }
        mix.output = selected?.id ?? outputs.defaultID
        mix.source = outputs.defaultID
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
        if previous?.output != mix.output || previous?.source != mix.source { syncRateListeners() }
        guard mix.output != kAudioObjectUnknown else {
            // Mid-switch the default can be missing for a moment. Let the app play directly and
            // build the route when the device list settles, instead of failing it for good.
            dropTap(key: key)
            errors[key] = nil
            return
        }
        if let build = builds[key] {
            build.setGain(mix.gain)
            // Two starts at once would tap the app twice. The running one goes round again if needed.
            build.outdated = rebuild || build.outdated || build.mix.processes != mix.processes
                || build.mix.output != mix.output || build.mix.source != mix.source
            errors[key] = warning
            return
        }
        if !rebuild, let previous, previous.processes == mix.processes, previous.output == mix.output,
           previous.source == mix.source,
           let tap = taps[key] {
            if previous.gain != mix.gain { tap.setGain(mix.gain) }
            if previous.eq != mix.eq { tap.setEQ(mix.eq) }
            errors[key] = warning
            if tap.isRunning { routeAttempts[key] = 0 }
            return
        }
        // Keep the old tap muting the app until its replacement starts.
        start(key: key, mix: mix, old: taps.removeValue(forKey: key), warning: warning)
    }

    func remove(key: String) {
        idleRemovals.removeValue(forKey: key)?.cancel()
        routeAttempts[key] = nil
        lastCallbacks[key] = nil
        lastCopies[key] = nil
        stallTicks[key] = nil
        clearHold(key)
        builds.removeValue(forKey: key).map(cancel)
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
        builds.values.forEach(cancel)
        builds.removeAll()
        heldRetries.values.forEach { $0.cancel() }
        heldRetries.removeAll()
        callSettle?.cancel()
        callSettle = nil
        callNeedsRebuild = false
        lastCallbacks.removeAll()
        lastCopies.removeAll()
        stallTicks.removeAll()
        stalled.removeAll()
        rateRebuild?.cancel()
        rateRebuild = nil
        changedRates.removeAll()
        stopWatchdog()
        if !errors.isEmpty {
            errors.removeAll()
            onChange?()
        }
    }

    private func outputsChanged() {
        let oldErrors = errors
        lastDeviceChange = ProcessInfo.processInfo.systemUptime
        if mixes.keys.contains(where: Self.isCall) { waitForCallToSettle() }
        for (key, mix) in mixes where !Self.isCall(key) {
            if stalled[key] != nil {
                let output = outputs.devices.first { $0.uid == mix.deviceUID }?.id ?? outputs.defaultID
                let moved = output != mix.output || outputs.defaultID != mix.source
                guard moved, output != kAudioObjectUnknown, releaseRecentHold(key) else { continue }
            }
            if mix.unity {
                // A leftover 100% tap must not be rebuilt onto the new device.
                dropTap(key: key)
                mixes[key] = nil
                continue
            }
            route(key: key, mix: mix)
        }
        syncRateListeners()
        if !taps.isEmpty { armWatchdog() } else { stopWatchdog() }
        if errors != oldErrors { onChange?() }
    }

    private func waitForCallToSettle() {
        callSettle?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.settleCalls() }
        callSettle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + MixRoute.callSettle, execute: work)
    }

    /// The devices have been quiet for a while: move the call's route to them once.
    private func settleCalls() {
        callSettle = nil
        let rebuild = callNeedsRebuild
        callNeedsRebuild = false
        let oldErrors = errors
        for (key, mix) in mixes where Self.isCall(key) {
            if stalled[key] != nil, !releaseRecentHold(key) { continue }
            let output = outputs.devices.first { $0.uid == mix.deviceUID }?.id ?? outputs.defaultID
            if mix.unity {
                guard rebuild || output != mix.output || outputs.defaultID != mix.source else { continue }
                dropTap(key: key)
                mixes[key] = nil
                continue
            }
            route(key: key, mix: mix, rebuild: rebuild)
        }
        syncRateListeners()
        if errors != oldErrors { onChange?() }
    }

    /// Every device a call's route plays on now or is about to move to.
    private var callDevices: Set<AudioObjectID> {
        let calls = mixes.filter { Self.isCall($0.key) }.values
        guard !calls.isEmpty else { return [] }
        let chosen = calls.compactMap { mix in outputs.devices.first { $0.uid == mix.deviceUID }?.id }
        return Set(calls.flatMap { [$0.output, $0.source] } + chosen + [outputs.defaultID])
    }

    private func syncRateListeners() {
        let used = Set(mixes.values.flatMap { [$0.output, $0.source] }).union(callDevices)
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
        lastDeviceChange = ProcessInfo.processInfo.systemUptime
        if callDevices.contains(id) {
            callNeedsRebuild = true
            waitForCallToSettle()
        }
        changedRates.insert(id)
        rateRebuild?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.rebuildAfterRateChange() }
        rateRebuild = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.rateSettle, execute: work)
    }

    /// Rebuild every route that plays to, or is captured from, a device whose rate moved. Music sent
    /// to the speakers is still captured on the headphones' clock when those are the default.
    private func rebuildAfterRateChange() {
        rateRebuild = nil
        let changed = changedRates
        changedRates.removeAll()
        let oldErrors = errors
        for (key, mix) in mixes
        where !Self.isCall(key) && (changed.contains(mix.output) || changed.contains(mix.source)) {
            if stalled[key] != nil, !releaseRecentHold(key) { continue }
            if mix.unity {
                dropTap(key: key)
                mixes[key] = nil
                continue
            }
            route(key: key, mix: mix, rebuild: true)
        }
        if errors != oldErrors { onChange?() }
    }

    /// A route that broke just before its device changed was broken by that change, so give it one
    /// fresh start. Older holds stay: retrying those would mute the app again for nothing.
    private func releaseRecentHold(_ key: String) -> Bool {
        guard let since = stalled[key],
              MixRoute.retriesHeldRoute(heldFor: ProcessInfo.processInfo.systemUptime - since) else { return false }
        clearHold(key)
        routeAttempts[key] = nil
        return true
    }

    private var requestingPermission = false

    private func start(key: String, mix: Mix, old: ProcessTap?, warning: String?) {
        // Without permission a tap delivers silence while still muting the app, so never
        // create one until access is confirmed.
        switch AudioPermission.status {
        case .authorized, .unavailable:
            break
        case .denied:
            errors[key] = "System Audio Recording permission is off for OrchardMixer"
            return
        case .undetermined:
            errors[key] = "Waiting for System Audio Recording permission"
            requestPermission()
            return
        }
        errors[key] = warning
        let build = Build(tap: ProcessTap(gain: mix.gain), old: old, mix: mix)
        builds[key] = build
        let tap = build.tap
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var failure: String?
            do {
                try tap.start(processes: mix.processes, output: mix.output,
                              sharesClock: mix.output == mix.source && mix.output.isBluetooth, eq: mix.eq)
            } catch {
                failure = error.localizedDescription
            }
            // Here rather than on main: until the old route stops, the app plays through both.
            old?.stop()
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.finish(key: key, build: build, failure: failure) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.buildLimit) { [weak self, weak build] in
            guard let self, let build, self.builds[key] === build else { return }
            self.hold(key: key, error: MixRoute.routeNotApplied)
        }
    }

    private func cancel(_ build: Build) {
        build.tap.stop()
        build.old?.stop()
    }

    private func finish(key: String, build: Build, failure: String?) {
        guard builds[key] === build else { return }
        builds[key] = nil
        guard let mix = mixes[key] else {
            build.tap.stop()
            return
        }
        if failure == nil {
            taps[key] = build.tap
            build.tap.setGain(mix.gain)
            if mix.eq != build.mix.eq { build.tap.setEQ(mix.eq) }
        }
        if build.outdated, mix.unity {
            // Back at 100%: nothing to rebuild for. A settling call's tap is dropped by `settleCalls`.
            guard callSettle != nil, Self.isCall(key) else {
                remove(key: key)
                return
            }
            callNeedsRebuild = true
        } else if build.outdated {
            let oldErrors = errors
            route(key: key, mix: mix, rebuild: true)
            if errors != oldErrors { onChange?() }
            return
        }
        if let failure {
            hold(key: key, error: failure)
            return
        }
        lastCallbacks[key] = build.tap.callbackCount
        lastCopies[key] = build.tap.copiedCount
        stallTicks[key] = 0
        verify(key: key, tap: build.tap)
        armWatchdog()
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
            self.hold(key: key, error: MixRoute.routeNotApplied)
        }
    }

    /// A tap that started and then stopped clocking, or that keeps clocking while writing
    /// silence, leaves the app muted with no replacement audio. Drop it so the app plays
    /// directly. Do not rebuild immediately: the same stall would mute the app again.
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
            if callSettle != nil, Self.isCall(key) {
                // Expected to stall while its device goes away. `settleCalls` replaces it.
                stallTicks[key] = 0
                continue
            }
            let current = tap.callbackCount
            let previous = lastCallbacks[key] ?? current
            let copies = tap.copiedCount
            let previousCopies = lastCopies[key] ?? copies
            let frozen = MixRoute.tapStalled(started: tap.isRunning, previous: previous, current: current)
            let silent = MixRoute.tapSilent(started: tap.isRunning, previousCallbacks: previous,
                                            currentCallbacks: current, previousCopies: previousCopies,
                                            currentCopies: copies)
            if frozen || silent {
                let ticks = stallTicks[key, default: 0] + 1
                stallTicks[key] = ticks
                if ticks >= Self.stallLimit {
                    hold(key: key, error: MixRoute.routeStalled)
                }
            } else {
                stallTicks[key] = 0
                lastCallbacks[key] = current
                lastCopies[key] = copies
            }
        }
        if errors != oldErrors { onChange?() }
        if !taps.isEmpty { armWatchdog() }
    }

    /// Drop the tap and keep the mix held so the next refresh cannot mute the app again.
    private func hold(key: String, error: String) {
        dropTap(key: key)
        stalled[key] = ProcessInfo.processInfo.systemUptime
        errors[key] = error
        if taps.isEmpty { stopWatchdog() }
        onChange?()
    }

    private func dropTap(key: String) {
        taps[key] = nil
        builds.removeValue(forKey: key).map(cancel)
        lastCallbacks[key] = nil
        lastCopies[key] = nil
        stallTicks[key] = nil
        idleRemovals.removeValue(forKey: key)?.cancel()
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
            for key in self.mixes.keys where !self.hasRoute(key) {
                self.errors[key] = "System Audio Recording permission is off for OrchardMixer"
            }
            if self.errors != oldErrors { self.onChange?() }
        }
    }

    /// Re-attempt routes that failed for permission. A stall or failed start stays held
    /// so opening the mixer cannot mute the app again.
    func retryFailed() {
        let oldErrors = errors
        for (key, mix) in mixes where !hasRoute(key) && stalled[key] == nil {
            route(key: key, mix: mix)
        }
        if errors != oldErrors { onChange?() }
    }
}
