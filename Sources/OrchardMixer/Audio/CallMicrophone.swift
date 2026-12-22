import AppKit
import OrchardMixerCore
import CoreAudio
import IOKit
import Observation

/// Keeps Bluetooth headphones at full quality during calls by making the Mac's own microphone the
/// default input. Off until the user turns it on. Listens only while it is on or the menu is open.
@Observable @MainActor
final class CallMicrophone {
    private struct Input {
        let id: AudioObjectID
        let uid: String
        let transport: UInt32

        var isBuiltIn: Bool { transport == kAudioDeviceTransportTypeBuiltIn }
    }

    private static let enabledKey = "useMacMicrophone"
    /// The Bluetooth microphone the default input was taken from, so it can be given back.
    private static let replacedKey = "replacedInputUID"

    private(set) var enabled = UserDefaults.standard.bool(forKey: enabledKey)
    /// This Mac has a microphone of its own.
    private(set) var available = false
    /// Headphones are at call quality right now because their microphone is the input.
    private(set) var suggested = false

    @ObservationIgnored private var menuOpen = false
    @ObservationIgnored private var inputListener: AudioListener?
    @ObservationIgnored private var rateListeners: [AudioObjectID: AudioListener] = [:]
    @ObservationIgnored private var screenObserver: NSObjectProtocol?
    @ObservationIgnored private var outputListener: AudioListener?
    /// While a switch is waiting: the Bluetooth devices still changing profile.
    @ObservationIgnored private var settleListeners: [AudioListener] = []
    @ObservationIgnored private var settleWork: DispatchWorkItem?
    /// Also covers launch: OrchardMixer may start in the middle of a switch.
    @ObservationIgnored private var lastChange = ProcessInfo.processInfo.systemUptime

    init() {
        configure()
        refresh()
    }

    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        configure()
        refresh()
    }

    func setMenuOpen(_ open: Bool) {
        menuOpen = open
        configure()
        refresh()
    }

    /// Quitting puts the input back, like every other change OrchardMixer makes. The setting itself stays.
    func stop() {
        inputListener = nil
        outputListener = nil
        cancelSettle()
        rateListeners.removeAll()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        let inputs = Self.inputs()
        perform(action(enabled: false, inputs: inputs), enabled: false, inputs: inputs)
    }

    private func configure() {
        if enabled || menuOpen {
            if inputListener == nil {
                inputListener = AudioListener(.systemAudio, kAudioHardwarePropertyDefaultInputDevice) { [weak self] in
                    self?.devicesChanged()
                }
                outputListener = AudioListener(.systemAudio, kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in
                    self?.devicesChanged()
                }
            }
        } else {
            inputListener = nil
            outputListener = nil
        }
        // Closing the lid turns the built-in microphone off and changes the screen layout.
        if enabled, screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        } else if !enabled, let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer)
            screenObserver = nil
        }
    }

    private func devicesChanged() {
        lastChange = ProcessInfo.processInfo.systemUptime
        refresh()
    }

    /// Switch now if the devices have been quiet long enough, else look again once they have.
    private func applyWhenSettled(inputs: [Input]) {
        let next = action(enabled: enabled, inputs: inputs)
        guard next != .none else {
            cancelSettle()
            perform(next, enabled: enabled, inputs: inputs)
            return
        }
        let delay = CallMicrophoneRule.settleDelay(sinceChange: ProcessInfo.processInfo.systemUptime - lastChange)
        guard delay > 0 else {
            cancelSettle()
            perform(next, enabled: enabled, inputs: inputs)
            return
        }
        if settleListeners.isEmpty {
            settleListeners = Self.bluetoothDevices().compactMap { id in
                AudioListener(id, kAudioDevicePropertyNominalSampleRate) { [weak self] in self?.devicesChanged() }
            }
        }
        settleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refresh() }
        settleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func cancelSettle() {
        settleWork?.cancel()
        settleWork = nil
        settleListeners.removeAll()
    }

    private func refresh() {
        guard enabled || menuOpen || UserDefaults.standard.string(forKey: Self.replacedKey) != nil else {
            rateListeners.removeAll()
            cancelSettle()
            if suggested { suggested = false }
            return
        }
        let inputs = Self.inputs()
        let hasBuiltIn = inputs.contains(where: \.isBuiltIn)
        if available != hasBuiltIn { available = hasBuiltIn }
        applyWhenSettled(inputs: inputs)

        let headphones = menuOpen && !enabled ? Self.bluetoothOutputs() : []
        rateListeners = rateListeners.filter { headphones.contains($0.key) }
        for id in headphones where rateListeners[id] == nil {
            rateListeners[id] = AudioListener(id, kAudioDevicePropertyNominalSampleRate) { [weak self] in
                self?.refresh()
            }
        }
        let suggest = hasBuiltIn && !headphones.isEmpty && Self.defaultInput.isBluetooth && !Self.lidClosed
            && headphones.contains { id in
                let rate = (try? id.getProperty(kAudioDevicePropertyNominalSampleRate, default: 0.0)) ?? 0
                return CallMicrophoneRule.isCallQuality(sampleRate: rate)
            }
        if suggested != suggest { suggested = suggest }
    }

    private func action(enabled: Bool, inputs: [Input]) -> CallMicrophoneRule.Action {
        let currentID = Self.defaultInput
        return CallMicrophoneRule.action(
            enabled: enabled, currentIsBluetooth: currentID.isBluetooth,
            currentIsBuiltIn: inputs.first { $0.id == currentID }?.isBuiltIn == true,
            hasBuiltIn: Self.builtIn(inputs) != nil, lidClosed: Self.lidClosed, tookOver: Self.replaced(inputs) != nil
        )
    }

    private func perform(_ action: CallMicrophoneRule.Action, enabled: Bool, inputs: [Input]) {
        switch action {
        case .useBuiltIn:
            let currentID = Self.defaultInput
            guard let builtIn = Self.builtIn(inputs), let current = inputs.first(where: { $0.id == currentID })
            else { return }
            UserDefaults.standard.set(current.uid, forKey: Self.replacedKey)
            Self.setDefaultInput(builtIn.id)
        case .restore:
            guard let replaced = Self.replaced(inputs) else { return }
            UserDefaults.standard.removeObject(forKey: Self.replacedKey)
            Self.setDefaultInput(replaced.id)
        case .none:
            if !enabled { UserDefaults.standard.removeObject(forKey: Self.replacedKey) }
        }
    }

    /// A headset plugged into the jack is also "built in", so prefer the real one by UID.
    private static func builtIn(_ inputs: [Input]) -> Input? {
        inputs.first { $0.uid == "BuiltInMicrophoneDevice" } ?? inputs.first(where: \.isBuiltIn)
    }

    private static func replaced(_ inputs: [Input]) -> Input? {
        UserDefaults.standard.string(forKey: replacedKey).flatMap { uid in inputs.first { $0.uid == uid } }
    }

    private static var defaultInput: AudioObjectID {
        (try? AudioObjectID.systemAudio.getProperty(kAudioHardwarePropertyDefaultInputDevice,
                                                    default: AudioObjectID(0))) ?? 0
    }

    private static func setDefaultInput(_ id: AudioObjectID) {
        try? AudioObjectID.systemAudio.setProperty(kAudioHardwarePropertyDefaultInputDevice, value: id)
    }

    private static func devices(scope: AudioObjectPropertyScope) -> [AudioObjectID] {
        let ids: [AudioObjectID] = (try? AudioObjectID.systemAudio.getArray(kAudioHardwarePropertyDevices)) ?? []
        return ids.filter { id in
            let streams: [AudioObjectID] = (try? id.getArray(kAudioDevicePropertyStreams, scope: scope)) ?? []
            return !streams.isEmpty
        }
    }

    private static func inputs() -> [Input] {
        devices(scope: kAudioObjectPropertyScopeInput).compactMap { id in
            guard let uid = try? id.getString(kAudioDevicePropertyDeviceUID),
                  let transport = try? id.getProperty(kAudioDevicePropertyTransportType, default: UInt32(0))
            else { return nil }
            return Input(id: id, uid: uid, transport: transport)
        }
    }

    private static func bluetoothOutputs() -> Set<AudioObjectID> {
        Set(devices(scope: kAudioObjectPropertyScopeOutput).filter(\.isBluetooth))
    }

    private static func bluetoothDevices() -> [AudioObjectID] {
        let ids: [AudioObjectID] = (try? AudioObjectID.systemAudio.getArray(kAudioHardwarePropertyDevices)) ?? []
        return ids.filter(\.isBluetooth)
    }

    /// False on Macs without a lid.
    private static var lidClosed: Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        let state = IORegistryEntryCreateCFProperty(service, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)
        return state?.takeRetainedValue() as? Bool ?? false
    }
}
