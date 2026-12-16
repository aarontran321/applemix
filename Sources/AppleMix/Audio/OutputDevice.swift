import AudioToolbox
import CoreAudio

@MainActor
final class OutputDevice {
    private let volumeProperty = kAudioHardwareServiceDeviceProperty_VirtualMainVolume
    private let output = kAudioObjectPropertyScopeOutput
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var defaultListener: AudioListener?
    private var deviceListeners: [AudioListener] = []
    var onChange: (() -> Void)?

    init() {
        defaultListener = AudioListener(.systemAudio, kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in
            self?.selectDefaultDevice()
        }
        selectDefaultDevice()
    }

    var name: String {
        (try? device.getString(kAudioObjectPropertyName)) ?? "System Output"
    }

    var volume: Float {
        get { (try? device.getProperty(volumeProperty, scope: output, default: Float(1))) ?? 1 }
        set { try? device.setProperty(volumeProperty, scope: output, value: min(1, max(0, newValue))) }
    }

    var muted: Bool {
        get { (try? device.getProperty(kAudioDevicePropertyMute, scope: output, default: UInt32(0))) == 1 }
        set { try? device.setProperty(kAudioDevicePropertyMute, scope: output, value: UInt32(newValue ? 1 : 0)) }
    }

    var canSetVolume: Bool {
        var address = AudioObjectPropertyAddress(mSelector: volumeProperty, mScope: output,
                                                 mElement: kAudioObjectPropertyElementMain)
        var settable = DarwinBoolean(false)
        return AudioObjectIsPropertySettable(device, &address, &settable) == noErr && settable.boolValue
    }

    private func selectDefaultDevice() {
        deviceListeners.removeAll()
        device = .defaultOutput
        if device != kAudioObjectUnknown {
            deviceListeners = [volumeProperty, kAudioDevicePropertyMute].compactMap { selector in
                AudioListener(device, selector, scope: output) { [weak self] in self?.onChange?() }
            }
        }
        onChange?()
    }
}
