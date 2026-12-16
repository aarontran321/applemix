import CoreAudio
import Foundation

@MainActor
final class AudioEngine {
    // Keep the requested mix even if a device temporarily disappears during a switch.
    private struct Mix {
        let processes: Set<AudioObjectID>
        let gain: Float
        let deviceUID: String?
        var deviceName: String?
        var output = AudioObjectID(kAudioObjectUnknown)
    }

    private var mixes: [String: Mix] = [:]
    private var taps: [String: ProcessTap] = [:]
    private let outputs = OutputDevices()
    private var rateListeners: [AudioObjectID: (listener: AudioListener, rate: Double)] = [:]
    private(set) var errors: [String: String] = [:]
    var onChange: (() -> Void)?

    init() {
        outputs.onChange = { [weak self] in self?.outputsChanged() }
    }

    func apply(key: String, processObjectIDs: [AudioObjectID], volume: Float, muted: Bool,
               boost: Float, deviceUID: String?) {
        guard !processObjectIDs.isEmpty, muted || volume < 1 || boost != 1 || deviceUID != nil else {
            remove(key: key)
            return
        }
        let value = min(1, max(0, volume))
        let mix = Mix(processes: Set(processObjectIDs), gain: muted ? 0 : value * value * boost,
                      deviceUID: deviceUID)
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
            errors[key] = warning
            return
        }
        // Keep the old tap muting the app until its replacement starts.
        let old = taps.removeValue(forKey: key)
        withExtendedLifetime(old) { start(key: key, mix: mix, warning: warning) }
    }

    func remove(key: String) {
        if mixes.removeValue(forKey: key) != nil { syncRateListeners() }
        taps[key] = nil
        if errors.removeValue(forKey: key) != nil { onChange?() }
    }

    func removeAll() {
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
            let tap = try ProcessTap(processes: mix.processes, output: mix.output, gain: mix.gain)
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
            guard let self, let tap, self.taps[key] === tap, !tap.isRunning else { return }
            self.taps[key] = nil
            self.errors[key] = "Audio route didn't start on this output device; volume left at 100%"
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
