import CoreAudio
import Foundation

struct AudioOutput: Identifiable, Equatable {
    let id: AudioObjectID
    let uid: String
    let name: String
    let isBluetooth: Bool
    let transport: UInt32
    private(set) var headphones = false

    var symbol: String {
        if name.localizedCaseInsensitiveContains("AirPods Pro") { return "airpodspro" }
        if name.localizedCaseInsensitiveContains("AirPods Max") { return "airpodsmax" }
        if name.localizedCaseInsensitiveContains("AirPods") { return "airpods" }
        if isBluetooth || headphones { return "headphones" }
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: return "laptopcomputer"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return "tv"
        default: return "hifispeaker"
        }
    }

    /// Virtual loopbacks such as Microsoft Teams Audio. Hidden unless they are in use.
    var isVirtualLoopback: Bool {
        transport == kAudioDeviceTransportTypeVirtual
            || name.localizedCaseInsensitiveContains("Microsoft Teams Audio")
    }
}

@MainActor
final class OutputDevices {
    private(set) var devices: [AudioOutput] = []
    private(set) var defaultUID: String?
    private(set) var defaultID = AudioObjectID(kAudioObjectUnknown)
    var onChange: (() -> Void)?

    private var listeners: [AudioListener] = []
    private var aliveListeners: [AudioObjectID: AudioListener] = [:]
    private var sourceListeners: [AudioObjectID: AudioListener] = [:]

    init() {
        listeners = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice].compactMap {
            AudioListener(.systemAudio, $0) { [weak self] in self?.refresh() }
        }
        refresh()
    }

    func setDefault(uid: String) {
        guard let device = devices.first(where: { $0.uid == uid }) else { return }
        try? AudioObjectID.systemAudio.setProperty(kAudioHardwarePropertyDefaultOutputDevice, value: device.id)
        try? AudioObjectID.systemAudio.setProperty(kAudioHardwarePropertyDefaultSystemOutputDevice, value: device.id)
    }

    private func refresh() {
        guard let ids: [AudioObjectID] = try? AudioObjectID.systemAudio.getArray(kAudioHardwarePropertyDevices)
        else { return }
        aliveListeners = aliveListeners.filter { ids.contains($0.key) }
        sourceListeners = sourceListeners.filter { ids.contains($0.key) }
        let scope = kAudioObjectPropertyScopeOutput
        var outputs: [AudioOutput] = []
        for id in ids {
            guard let transport = try? id.getProperty(kAudioDevicePropertyTransportType, default: UInt32(0)),
                  transport != kAudioDeviceTransportTypeAggregate,
                  (try? id.getProperty(kAudioObjectPropertyClass, default: UInt32(0))) != kAudioAggregateDeviceClassID,
                  (try? id.getProperty(kAudioDevicePropertyIsHidden, default: UInt32(0))) != 1,
                  let streams: [AudioObjectID] = try? id.getArray(kAudioDevicePropertyStreams, scope: scope),
                  !streams.isEmpty else { continue }
            if aliveListeners[id] == nil {
                aliveListeners[id] = AudioListener(id, kAudioDevicePropertyDeviceIsAlive) { [weak self] in
                    self?.refresh()
                }
            }
            guard (try? id.getProperty(kAudioDevicePropertyDeviceIsAlive, default: UInt32(0))) != 0,
                  let uid = try? id.getString(kAudioDevicePropertyDeviceUID),
                  let name = try? id.getString(kAudioObjectPropertyName) else { continue }
            let source = try? id.getProperty(kAudioDevicePropertyDataSource, scope: scope, default: UInt32(0))
            if source != nil, sourceListeners[id] == nil {
                sourceListeners[id] = AudioListener(id, kAudioDevicePropertyDataSource, scope: scope) { [weak self] in
                    self?.refresh()
                }
            }
            outputs.append(AudioOutput(id: id, uid: uid, name: name,
                                       isBluetooth: transport == kAudioDeviceTransportTypeBluetooth ||
                                           transport == kAudioDeviceTransportTypeBluetoothLE,
                                       transport: transport, headphones: source == 0x6864706E)) // 'hdpn'
        }
        outputs.sort {
            let builtIn = kAudioDeviceTransportTypeBuiltIn
            if ($0.transport == builtIn) != ($1.transport == builtIn) { return $0.transport == builtIn }
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.uid < $1.uid : order == .orderedAscending
        }
        // The default can briefly refer to a dead device until HAL finishes switching.
        var id = AudioObjectID.defaultOutput
        if !ids.contains(id) || (try? id.getProperty(kAudioDevicePropertyDeviceIsAlive, default: UInt32(0))) == 0 {
            id = AudioObjectID(kAudioObjectUnknown)
        }
        let uid = id == kAudioObjectUnknown ? nil : try? id.getString(kAudioDevicePropertyDeviceUID)
        // Creating or destroying our private aggregates can also trigger the device-list listener.
        guard outputs != devices || id != defaultID || uid != defaultUID else { return }
        devices = outputs
        defaultID = id
        defaultUID = uid
        onChange?()
    }
}
