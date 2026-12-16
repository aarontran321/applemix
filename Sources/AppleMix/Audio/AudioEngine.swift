import CoreAudio
import Foundation

@MainActor
final class AudioEngine {
    // Keep the requested mix even if a device temporarily disappears during a switch.
    private struct Mix {
        let processes: Set<AudioObjectID>
        let gain: Float
    }

    private var mixes: [String: Mix] = [:]
    private var taps: [String: ProcessTap] = [:]
    private var deviceListener: AudioListener?
    /// Bluetooth outputs change rate when a call starts or ends (A2DP ↔ hands-free); a running
    /// aggregate can't follow that and goes silent, so every route is rebuilt at the new rate.
    private var rateListener: AudioListener?
    private var output = AudioObjectID(kAudioObjectUnknown)
    private(set) var errors: [String: String] = [:]
    var onChange: (() -> Void)?

    init() {
        deviceListener = AudioListener(.systemAudio, kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in
            self?.outputChanged()
        }
        output = .defaultOutput
        watchRate()
    }

    private func watchRate() {
        rateListener = AudioListener(output, kAudioDevicePropertyNominalSampleRate) { [weak self] in
            self?.rebuildAll()
        }
    }

    private func rebuildAll() {
        taps.removeAll()
        let oldErrors = errors
        for (key, mix) in mixes { start(key: key, mix: mix) }
        if errors != oldErrors { onChange?() }
    }

    func apply(key: String, processObjectIDs: [AudioObjectID], volume: Float, muted: Bool) {
        guard !processObjectIDs.isEmpty, muted || volume < 1 else {
            remove(key: key)
            return
        }
        let value = muted ? 0 : max(0, volume)
        let mix = Mix(processes: Set(processObjectIDs), gain: value * value)
        let previous = mixes.updateValue(mix, forKey: key)
        if let previous, previous.processes == mix.processes, let tap = taps[key] {
            if previous.gain != mix.gain { tap.setGain(mix.gain) }
            return
        }
        // Build the replacement before releasing the old chain so the app never
        // briefly plays at full volume while its process set changes (e.g. a new browser helper).
        let old = taps.removeValue(forKey: key)
        let oldError = errors[key]
        withExtendedLifetime(old) { start(key: key, mix: mix) }
        if errors[key] != oldError { onChange?() }
    }

    func remove(key: String) {
        mixes[key] = nil
        taps[key] = nil
        if errors.removeValue(forKey: key) != nil { onChange?() }
    }

    func removeAll() {
        mixes.removeAll()
        taps.removeAll()
        if !errors.isEmpty {
            errors.removeAll()
            onChange?()
        }
    }

    private func outputChanged() {
        let device = AudioObjectID.defaultOutput
        guard device != output else { return }
        output = device
        watchRate()
        rebuildAll()
    }

    private var requestingPermission = false

    private func start(key: String, mix: Mix) {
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
            let tap = try ProcessTap(processes: mix.processes, output: output, gain: mix.gain)
            taps[key] = tap
            errors[key] = nil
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
        for (key, mix) in mixes where taps[key] == nil { start(key: key, mix: mix) }
        if errors != oldErrors { onChange?() }
    }
}
