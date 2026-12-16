import Combine
import Foundation
import IOBluetooth
import Observation

struct PairedAudioDevice: Identifiable, Sendable {
    let id: String
    let name: String
}

@Observable @MainActor
final class BluetoothDevices {
    static let powerChanges = NotificationCenter.default.publisher(for: .IOBluetoothHostControllerPoweredOn)
        .merge(with: NotificationCenter.default.publisher(for: .IOBluetoothHostControllerPoweredOff))
        .receive(on: DispatchQueue.main)

    private(set) var pairedDisconnected: [PairedAudioDevice] = []
    private(set) var isBluetoothOn = false
    private(set) var connecting: Set<String> = []
    private(set) var errors: [String: String] = [:]

    // Keep synchronous Bluetooth IPC and the device objects themselves off the main thread.
    private let queue = DispatchQueue(label: "dev.applemix.bluetooth", autoreleaseFrequency: .workItem)

    func refresh() {
        queue.async {
            let powered = IOBluetoothHostController.default()?.powerState == kBluetoothHCIPowerStateON
            let devices = powered ? Self.disconnectedDevices() : []
            DispatchQueue.main.async {
                self.isBluetoothOn = powered
                self.pairedDisconnected = devices
                self.errors = self.errors.filter { id, _ in devices.contains { $0.id == id } }
            }
        }
    }

    func connect(_ id: String) {
        guard pairedDisconnected.contains(where: { $0.id == id }),
              connecting.insert(id).inserted else { return }
        errors[id] = nil
        queue.async {
            let device = IOBluetoothDevice(addressString: id)
            let success = device?.isConnected() == true || device?.openConnection() == kIOReturnSuccess
            DispatchQueue.main.async {
                self.connecting.remove(id)
                if !success { self.errors[id] = "Couldn’t connect" }
                self.refresh()
            }
        }
    }

    private nonisolated static func disconnectedDevices() -> [PairedAudioDevice] {
        let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
        return paired.compactMap { device -> PairedAudioDevice? in
            guard !device.isConnected(), let id = device.addressString, !id.isEmpty else { return nil }
            let name = device.name ?? id
            guard device.deviceClassMajor == kBluetoothDeviceClassMajorAudio
                    || name.localizedCaseInsensitiveContains("AirPods")
                    || name.localizedCaseInsensitiveContains("Beats") else { return nil }
            return PairedAudioDevice(id: id, name: name)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
