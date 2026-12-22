import Combine
import Foundation
import IOBluetooth
import Observation

struct PairedAudioDevice: Identifiable, Sendable {
    let id: String
    let name: String
}

/// Connect lists this Mac user's headphones. Find My entries and other people's
/// named devices stay off the menu.
enum BluetoothDeviceFilter {
    static func isListed(_ name: String, userName: String = NSFullUserName()) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.localizedCaseInsensitiveContains("find my") { return false }
        guard let owner = possessiveOwner(of: trimmed) else { return true }
        return ownerMatchesCurrentUser(owner, userName: userName)
    }

    static func possessiveOwner(of name: String) -> String? {
        let pattern = #"^(.+?)(?:['’‘]s)\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(name.startIndex..., in: name)
        guard let match = regex.firstMatch(in: name, range: range),
              let ownerRange = Range(match.range(at: 1), in: name) else { return nil }
        let owner = String(name[ownerRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        return owner.isEmpty ? nil : owner
    }

    static func ownerMatchesCurrentUser(_ owner: String, userName: String) -> Bool {
        let ownerNorm = normalize(owner)
        let userNorm = normalize(userName)
        guard !ownerNorm.isEmpty, !userNorm.isEmpty else { return false }
        if ownerNorm == userNorm { return true }
        let parts = userNorm.split(separator: " ").map(String.init)
        if let first = parts.first, ownerNorm == first { return true }
        let initials = parts.compactMap(\.first).map(String.init).joined()
        let ownerCompact = ownerNorm.replacingOccurrences(of: ".", with: "")
            .replacingOccurrences(of: " ", with: "")
        return !initials.isEmpty && ownerCompact == initials
    }

    private static func normalize(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Asynchronous baseband connect. `openConnection()` is synchronous and can sit
/// for the full Bluetooth page timeout, so the menu uses the callback form.
private final class BluetoothConnectSession: NSObject {
    let id: String
    private let device: IOBluetoothDevice
    private let onComplete: (Bool) -> Void
    private var finished = false
    private var timeoutWork: DispatchWorkItem?

    init?(id: String, onComplete: @escaping (Bool) -> Void) {
        guard let device = IOBluetoothDevice(addressString: id) else { return nil }
        self.id = id
        self.device = device
        self.onComplete = onComplete
    }

    func start() {
        if device.isConnected() {
            finish(true)
            return
        }
        let issued = device.openConnection(self)
        if issued != kIOReturnSuccess {
            finish(device.isConnected())
            return
        }
        // Keep the real Bluetooth wait; this only ends a connect whose callback never arrives.
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.finished else { return }
            self.finish(self.device.isConnected())
        }
        timeoutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: work)
    }

    @objc func connectionComplete(_ device: IOBluetoothDevice, status: IOReturn) {
        finish(status == kIOReturnSuccess || device.isConnected())
    }

    private func finish(_ success: Bool) {
        guard !finished else { return }
        finished = true
        timeoutWork?.cancel()
        timeoutWork = nil
        onComplete(success)
    }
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

    /// How long a failed connect stays on the mixer while it is open.
    private static let errorHold: TimeInterval = 4
    private var menuOpen = false
    private var errorClearWork: DispatchWorkItem?
    private var connectSessions: [String: BluetoothConnectSession] = [:]

    // Keep synchronous Bluetooth IPC and the device objects themselves off the main thread.
    private let queue = DispatchQueue(label: "dev.orchardmixer.bluetooth", autoreleaseFrequency: .workItem)

    func setMenuOpen(_ open: Bool) {
        menuOpen = open
        if !open { clearErrors() }
    }

    func clearErrors() {
        cancelErrorClear()
        if !errors.isEmpty { errors = [:] }
    }

    func refresh() {
        queue.async {
            let powered = IOBluetoothHostController.default()?.powerState == kBluetoothHCIPowerStateON
            let devices = powered ? Self.disconnectedDevices() : []
            DispatchQueue.main.async {
                self.isBluetoothOn = powered
                self.pairedDisconnected = devices
                self.errors = self.errors.filter { id, _ in devices.contains { $0.id == id } }
                if self.errors.isEmpty { self.cancelErrorClear() }
            }
        }
    }

    func connect(_ id: String) {
        guard pairedDisconnected.contains(where: { $0.id == id }),
              connecting.insert(id).inserted else { return }
        errors[id] = nil
        if errors.isEmpty { cancelErrorClear() }
        guard let session = BluetoothConnectSession(id: id, onComplete: { [weak self] success in
            self?.finishConnect(id, success: success)
        }) else {
            connecting.remove(id)
            noteConnectFailure(id)
            return
        }
        connectSessions[id] = session
        session.start()
    }

    private func finishConnect(_ id: String, success: Bool) {
        connectSessions[id] = nil
        connecting.remove(id)
        if !success { noteConnectFailure(id) }
        refresh()
    }

    private func noteConnectFailure(_ id: String) {
        errors[id] = "Couldn’t connect"
        scheduleErrorClear()
    }

    /// Keep the line only while the mixer is open, then drop it. No timer while the menu is closed.
    private func scheduleErrorClear() {
        cancelErrorClear()
        guard menuOpen else {
            errors = [:]
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.errors = [:]
            self.errorClearWork = nil
        }
        errorClearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.errorHold, execute: work)
    }

    private func cancelErrorClear() {
        errorClearWork?.cancel()
        errorClearWork = nil
    }

    private nonisolated static func disconnectedDevices() -> [PairedAudioDevice] {
        let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
        return paired.compactMap { device -> PairedAudioDevice? in
            guard !device.isConnected(), let id = device.addressString, !id.isEmpty else { return nil }
            let name = device.name ?? id
            guard device.deviceClassMajor == kBluetoothDeviceClassMajorAudio
                    || name.localizedCaseInsensitiveContains("AirPods")
                    || name.localizedCaseInsensitiveContains("Beats") else { return nil }
            guard BluetoothDeviceFilter.isListed(name) else { return nil }
            return PairedAudioDevice(id: id, name: name)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
