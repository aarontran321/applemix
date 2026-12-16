import AppKit
import Observation
import ServiceManagement

struct AppSettings: Codable, Equatable {
    var volume: Float = 1
    var muted = false
    var boost: Float = 1
    var deviceUID: String?

    static let boostLevels: [Float] = [1, 2, 3, 4]
}

extension AppSettings {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        volume = try values.decodeIfPresent(Float.self, forKey: .volume) ?? 1
        muted = try values.decodeIfPresent(Bool.self, forKey: .muted) ?? false
        let savedBoost = try values.decodeIfPresent(Float.self, forKey: .boost) ?? 1
        boost = Self.boostLevels.contains(savedBoost) ? savedBoost : 1
        deviceUID = try values.decodeIfPresent(String.self, forKey: .deviceUID)
    }
}

@Observable @MainActor
final class MixerStore {
    private let monitor = AudioProcessMonitor()
    private let engine = AudioEngine()
    private let output = OutputDevice()
    private let outputDevices = OutputDevices()
    let bluetooth = BluetoothDevices()
    private static let settingsKey = "appSettings"
    private static let playingKey = "showOnlyPlaying"

    private var settings: [String: AppSettings] = [:]
    private var sortedApps: [AudioApp] = []
    @ObservationIgnored private var recency: [String: Int] = [:]
    @ObservationIgnored private var revision = 0

    private(set) var errors: [String: String] = [:]
    private(set) var deviceName = ""
    private(set) var outputs: [AudioOutput] = []
    private(set) var defaultUID: String?
    private(set) var systemVolume: Float = 1
    private(set) var systemMuted = false
    private(set) var canSetVolume = false
    private(set) var launchAtLogin = false
    private(set) var loginNeedsApproval = false
    private(set) var loginError: String?
    var showOnlyPlaying = UserDefaults.standard.bool(forKey: playingKey) {
        didSet { UserDefaults.standard.set(showOnlyPlaying, forKey: Self.playingKey) }
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.settingsKey),
           let saved = try? JSONDecoder().decode([String: AppSettings].self, from: data) {
            settings = saved.filter { (0...1).contains($0.value.volume) && $0.value != AppSettings() }
        }
        monitor.onChange = { [weak self] in self?.syncApps() }
        engine.onChange = { [weak self] in
            guard let self else { return }
            self.errors = self.engine.errors
        }
        output.onChange = { [weak self] in self?.syncOutput() }
        outputDevices.onChange = { [weak self] in self?.syncDevices() }
        syncDevices()
        syncOutput()
        syncApps()
        refreshLoginStatus()
    }

    var rows: [AudioApp] {
        showOnlyPlaying ? sortedApps.filter(\.isPlaying) : sortedApps
    }

    var permissionNeeded: Bool {
        errors.values.contains { $0.localizedCaseInsensitiveContains("permission") }
    }

    var menuBarSymbol: String {
        Self.speakerSymbol(volume: systemVolume, muted: systemMuted)
    }

    static func speakerSymbol(volume: Float, muted: Bool) -> String {
        if muted { return "speaker.slash.fill" }
        if volume == 0 { return "speaker.fill" }
        if volume < 1.0 / 3 { return "speaker.wave.1.fill" }
        if volume < 2.0 / 3 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    func settings(for app: AudioApp) -> AppSettings {
        settings[app.id] ?? AppSettings()
    }

    func setVolume(_ volume: Float, for app: AudioApp) {
        var value = settings(for: app)
        value.volume = min(1, max(0, volume))
        update(app, value)
    }

    func toggleMute(_ app: AudioApp) {
        var value = settings(for: app)
        value.muted.toggle()
        update(app, value)
    }

    func setBoost(_ boost: Float, for app: AudioApp) {
        guard AppSettings.boostLevels.contains(boost) else { return }
        var value = settings(for: app)
        value.boost = boost
        update(app, value)
    }

    func setDevice(_ uid: String?, for app: AudioApp) {
        var value = settings(for: app)
        value.deviceUID = uid
        update(app, value)
    }

    func reset(_ app: AudioApp) {
        update(app, AppSettings())
    }

    private func update(_ app: AudioApp, _ value: AppSettings) {
        guard let current = sortedApps.first(where: { $0.id == app.id }) else { return }
        settings[app.id] = value == AppSettings() ? nil : value
        apply(value, to: current)
        // PIDs can be reused by unrelated processes. Never persist them across launches.
        if !app.id.hasPrefix("pid:"),
           let data = try? JSONEncoder().encode(settings.filter { !$0.key.hasPrefix("pid:") }) {
            UserDefaults.standard.set(data, forKey: Self.settingsKey)
        }
    }

    private func apply(_ value: AppSettings, to app: AudioApp) {
        engine.apply(key: app.id, processObjectIDs: app.processObjectIDs,
                     volume: value.volume, muted: value.muted,
                     boost: value.boost, deviceUID: value.deviceUID, playing: app.isPlaying)
    }

    private func syncApps() {
        let apps = monitor.apps
        let previous = Dictionary(uniqueKeysWithValues: sortedApps.map { ($0.id, $0.isPlaying) })
        let current = Set(apps.map(\.id))
        for key in previous.keys where !current.contains(key) {
            engine.remove(key: key)
            recency[key] = nil
            // An ownerless process vanishes from the list when it goes quiet; keep its
            // setting until the process actually exits so it re-applies when it plays again.
            if key.hasPrefix("pid:"), let pid = pid_t(key.dropFirst(4)), kill(pid, 0) != 0, errno == ESRCH {
                settings[key] = nil
            }
        }
        // Apps discovered together share a rank. Unrelated list changes preserve the order.
        revision += 1
        for app in apps {
            if previous[app.id] != app.isPlaying { recency[app.id] = revision }
            // Every app goes to the engine: playing apps get a warm unity route (seamless first move).
            apply(settings[app.id] ?? AppSettings(), to: app)
        }
        sortedApps = apps.sorted { lhs, rhs in
            if lhs.isPlaying != rhs.isPlaying { return lhs.isPlaying }
            let left = recency[lhs.id, default: 0]
            let right = recency[rhs.id, default: 0]
            if left != right { return left > right }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private func syncDevices() {
        outputs = outputDevices.devices
        defaultUID = outputDevices.defaultUID
    }

    func setDefaultOutput(_ uid: String) {
        outputDevices.setDefault(uid: uid)
    }

    private func syncOutput() {
        deviceName = output.name
        systemVolume = output.volume
        systemMuted = output.muted
        canSetVolume = output.canSetVolume
    }

    func setSystemVolume(_ volume: Float) {
        output.volume = volume
        systemVolume = output.volume
    }

    func toggleSystemMute() {
        output.muted.toggle()
        systemMuted = output.muted
    }

    func openAudioPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Called when the menu opens: picks up a permission granted in System Settings meanwhile.
    func menuOpened() {
        bluetooth.refresh()
        refreshLoginStatus()
        if !errors.isEmpty { engine.retryFailed() }
    }

    func refreshLoginStatus() {
        let status = SMAppService.mainApp.status
        launchAtLogin = status == .enabled
        loginNeedsApproval = status == .requiresApproval
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        loginError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            loginError = error.localizedDescription
        }
        refreshLoginStatus()
    }

    func shutdown() {
        monitor.stop()
        outputDevices.onChange = nil
        output.onChange = nil
        engine.onChange = nil
        engine.removeAll()
    }
}
