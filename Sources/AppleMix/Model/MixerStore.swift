import AppKit
import Observation
import ServiceManagement

struct AppSettings: Codable, Equatable {
    var volume: Float = 1
    var muted = false
    var boost: Float = 1
    var deviceUID: String?
    var pinned = false

    static let boostLevels: [Float] = [1, 2, 3, 4]

    /// Unmute while the slider reads 0% would stay silent. Jump to a level the user can hear.
    static let restoredUnmuteLevel: Float = 0.5

    /// True when the percent label rounds to 0. Matches `EditablePercentage` (`Int(round(volume * 100))`).
    static func displaysAsSilent(_ volume: Float) -> Bool {
        Int(round(volume * 100)) == 0
    }

    /// Speaker-slash state: the mute flag and a 0% slider are the same thing to the user.
    static func showsMuted(volume: Float, muted: Bool) -> Bool {
        muted || displaysAsSilent(volume)
    }

    /// Mix controls only — pin alone still needs to persist.
    var isDefaultMix: Bool {
        volume == 1 && !muted && boost == 1 && deviceUID == nil
    }

    var shouldPersist: Bool { !isDefaultMix || pinned }
}

extension AppSettings {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        volume = try values.decodeIfPresent(Float.self, forKey: .volume) ?? 1
        muted = try values.decodeIfPresent(Bool.self, forKey: .muted) ?? false
        let savedBoost = try values.decodeIfPresent(Float.self, forKey: .boost) ?? 1
        boost = Self.boostLevels.contains(savedBoost) ? savedBoost : 1
        deviceUID = try values.decodeIfPresent(String.self, forKey: .deviceUID)
        pinned = try values.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
    }
}

struct IgnoredAppInfo: Codable, Equatable, Identifiable {
    var id: String { key }
    let key: String
    var name: String
}

/// A row in the mixer list: a live audio process group, or a pinned app that isn't producing audio.
struct MixerRow: Identifiable, Equatable {
    var id: String { app.id }
    let app: AudioApp
    /// True when this row exists only because the user pinned it (no process objects right now).
    var isPinnedPlaceholder: Bool { app.processObjectIDs.isEmpty && !app.isPlaying }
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
    private static let ignoredKey = "ignoredApps"

    private var settings: [String: AppSettings] = [:]
    private var ignored: [String: IgnoredAppInfo] = [:]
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
    private(set) var capturePermission = AudioPermission.status
    private(set) var launchAtLogin = false
    private(set) var loginNeedsApproval = false
    private(set) var loginError: String?
    var showOnlyPlaying = UserDefaults.standard.bool(forKey: playingKey) {
        didSet { UserDefaults.standard.set(showOnlyPlaying, forKey: Self.playingKey) }
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.settingsKey),
           let saved = try? JSONDecoder().decode([String: AppSettings].self, from: data) {
            settings = saved.filter {
                (0...1).contains($0.value.volume) && $0.value.shouldPersist && !$0.key.hasPrefix("pid:")
            }
        }
        if let data = UserDefaults.standard.data(forKey: Self.ignoredKey),
           let saved = try? JSONDecoder().decode([String: IgnoredAppInfo].self, from: data) {
            ignored = saved.filter { !$0.key.hasPrefix("pid:") }
        }
        monitor.onChange = { [weak self] in self?.syncApps() }
        engine.onChange = { [weak self] in
            guard let self else { return }
            self.errors = self.engine.errors
            self.capturePermission = AudioPermission.status
        }
        output.onChange = { [weak self] in self?.syncOutput() }
        outputDevices.onChange = { [weak self] in self?.syncDevices() }
        syncDevices()
        syncOutput()
        syncApps()
        refreshLoginStatus()
    }

    /// Playing apps, then pinned silent ones. Ignored apps are excluded.
    var rows: [MixerRow] {
        var result: [MixerRow] = []
        let live = sortedApps.filter { !isIgnored($0.id) }
        let playing = live.filter(\.isPlaying)
        result.append(contentsOf: playing.map { MixerRow(app: $0) })

        var seen = Set(playing.map(\.id))
        for app in live where !app.isPlaying && settings(for: app).pinned {
            result.append(MixerRow(app: app))
            seen.insert(app.id)
        }
        for (key, value) in settings where value.pinned && !seen.contains(key) && ignored[key] == nil {
            if key.hasPrefix("pid:") { continue }
            let name = sortedApps.first { $0.id == key }?.name
                ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: key)
                    .map { FileManager.default.displayName(atPath: $0.path) }
                ?? key
            let placeholder = AudioApp(id: key, name: name, pid: 0, processObjectIDs: [], isPlaying: false)
            result.append(MixerRow(app: placeholder))
            seen.insert(key)
        }

        if !showOnlyPlaying {
            for app in live where !app.isPlaying && !settings(for: app).pinned {
                result.append(MixerRow(app: app))
            }
        }
        return result
    }

    var ignoredApps: [IgnoredAppInfo] {
        ignored.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var permissionNeeded: Bool {
        errors.values.contains { $0.localizedCaseInsensitiveContains("permission") }
    }

    var menuBarSymbol: String {
        Self.speakerSymbol(volume: systemVolume, muted: systemMuted)
    }

    static func speakerSymbol(volume: Float, muted: Bool) -> String {
        if AppSettings.showsMuted(volume: volume, muted: muted) { return "speaker.slash.fill" }
        if volume < 1.0 / 3 { return "speaker.wave.1.fill" }
        if volume < 2.0 / 3 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    func settings(for app: AudioApp) -> AppSettings {
        settings[app.id] ?? AppSettings()
    }

    func settings(forKey key: String) -> AppSettings {
        settings[key] ?? AppSettings()
    }

    func isIgnored(_ key: String) -> Bool {
        ignored[key] != nil
    }

    func isPinned(_ app: AudioApp) -> Bool {
        settings(for: app).pinned
    }

    func setVolume(_ volume: Float, for app: AudioApp) {
        let previous = settings(for: app)
        writeVolume(min(1, max(0, volume)), previous: previous, unmuteIfAudible: true, for: app)
    }

    func adjustVolume(step: Float, for app: AudioApp) {
        let previous = settings(for: app)
        let next = min(1, max(0, previous.volume + step))
        // A step up unmutes even when the slider is already at the top. A step down does not.
        writeVolume(next, previous: previous, unmuteIfAudible: step > 0, for: app)
    }

    /// 0% sets mute. An audible write clears it when `unmuteIfAudible` (slider, percent, scroll).
    private func writeVolume(_ next: Float, previous: AppSettings, unmuteIfAudible: Bool, for app: AudioApp) {
        var value = previous
        value.volume = next
        if AppSettings.displaysAsSilent(next) {
            value.muted = true
        } else if previous.muted && (unmuteIfAudible || next > previous.volume) {
            value.muted = false
        }
        guard value != previous else { return }
        update(app, value)
    }

    func toggleMute(_ app: AudioApp) {
        var value = settings(for: app)
        if AppSettings.showsMuted(volume: value.volume, muted: value.muted) {
            if AppSettings.displaysAsSilent(value.volume) { value.volume = AppSettings.restoredUnmuteLevel }
            value.muted = false
        } else {
            value.muted = true
        }
        update(app, value)
    }

    func setMute(_ muted: Bool, for app: AudioApp) {
        var value = settings(for: app)
        value.muted = muted
        update(app, value)
    }

    func setBoost(_ boost: Float, for app: AudioApp) {
        guard AppSettings.boostLevels.contains(boost) else { return }
        var value = settings(for: app)
        value.boost = boost
        update(app, value)
    }

    /// 1× → 2× → 3× → 4× → 1×, through the same `setBoost` path as the options menu.
    func cycleBoost(for app: AudioApp) {
        let levels = AppSettings.boostLevels
        let current = settings(for: app).boost
        let index = levels.firstIndex(of: current) ?? 0
        setBoost(levels[(index + 1) % levels.count], for: app)
    }

    /// Bring the app forward. `activate` covers a running app; AppleScript `reopen` restores a
    /// minimized window. A pinned app that isn't running is launched instead.
    func open(_ app: AudioApp) {
        let bundleID = Self.scriptableBundleID(app.id)
        let runningByPID = app.pid > 0 ? NSRunningApplication(processIdentifier: app.pid) : nil
        let running = runningByPID ?? bundleID.flatMap {
            NSRunningApplication.runningApplications(withBundleIdentifier: $0).first { !$0.isTerminated }
        }
        if let running {
            running.activate()
            if let bundleID { reopen(bundleID) }
            return
        }
        guard let bundleID,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }

    private static func scriptableBundleID(_ id: String) -> String? {
        guard id.range(of: #"^[A-Za-z0-9][A-Za-z0-9.-]*$"#, options: .regularExpression) != nil else { return nil }
        return id
    }

    private func reopen(_ bundleID: String) {
        let source = """
        tell application id "\(bundleID)"
            reopen
            activate
        end tell
        """
        DispatchQueue.main.async {
            NSAppleScript(source: source)?.executeAndReturnError(nil)
        }
    }

    func setDevice(_ uid: String?, for app: AudioApp) {
        var value = settings(for: app)
        value.deviceUID = uid
        update(app, value)
    }

    func reset(_ app: AudioApp) {
        let pinned = settings(for: app).pinned
        var value = AppSettings()
        value.pinned = pinned
        update(app, value)
    }

    func pin(_ app: AudioApp) {
        var value = settings(for: app)
        value.pinned = true
        update(app, value)
    }

    func unpin(_ app: AudioApp) {
        var value = settings(for: app)
        value.pinned = false
        update(app, value)
    }

    func togglePin(_ app: AudioApp) {
        if isPinned(app) { unpin(app) } else { pin(app) }
    }

    /// Hide the app from the mixer and tear its tap down so Core Audio plays it normally again.
    func ignore(_ app: AudioApp) {
        guard !app.id.hasPrefix("pid:") else { return }
        ignored[app.id] = IgnoredAppInfo(key: app.id, name: app.name)
        persistIgnored()
        engine.remove(key: app.id)
        errors[app.id] = nil
        // Keep volume settings so un-ignore restores them; drop pin since it's hidden.
        if var value = settings[app.id] {
            value.pinned = false
            settings[app.id] = value.shouldPersist ? value : nil
            persistSettings()
        }
        syncApps()
    }

    func unignore(_ key: String) {
        ignored[key] = nil
        persistIgnored()
        syncApps()
    }

    private func update(_ app: AudioApp, _ value: AppSettings) {
        guard !isIgnored(app.id) else { return }
        let live = sortedApps.first(where: { $0.id == app.id }) ?? app
        settings[app.id] = value.shouldPersist ? value : nil
        apply(value, to: live)
        persistSettings(including: app.id)
    }

    private func persistSettings(including key: String? = nil) {
        let persistable = settings.filter { !$0.key.hasPrefix("pid:") && $0.value.shouldPersist }
        if let key, key.hasPrefix("pid:") { return }
        if let data = try? JSONEncoder().encode(persistable) {
            UserDefaults.standard.set(data, forKey: Self.settingsKey)
        }
    }

    private func persistIgnored() {
        if let data = try? JSONEncoder().encode(ignored) {
            UserDefaults.standard.set(data, forKey: Self.ignoredKey)
        }
    }

    private func apply(_ value: AppSettings, to app: AudioApp) {
        guard !isIgnored(app.id) else {
            engine.remove(key: app.id)
            return
        }
        // Pinned silent apps stay settable in the UI but must not grow a warm route.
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
            if key.hasPrefix("pid:"), let pid = pid_t(key.dropFirst(4)), kill(pid, 0) != 0, errno == ESRCH {
                settings[key] = nil
            }
        }
        revision += 1
        for app in apps {
            if previous[app.id] != app.isPlaying { recency[app.id] = revision }
            if isIgnored(app.id) {
                engine.remove(key: app.id)
                continue
            }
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
        writeSystemVolume(min(1, max(0, volume)), unmuteIfAudible: true)
    }

    func adjustSystemVolume(step: Float) {
        let next = min(1, max(0, systemVolume + step))
        writeSystemVolume(next, unmuteIfAudible: step > 0)
    }

    /// Same mute edges as per-app volume: 0% mutes, a raise (or any audible slider write) unmutes.
    private func writeSystemVolume(_ volume: Float, unmuteIfAudible: Bool) {
        guard canSetVolume else { return }
        let previousVolume = systemVolume
        let silent = AppSettings.displaysAsSilent(volume)
        let changesMute = silent
            ? !systemMuted
            : systemMuted && (unmuteIfAudible || volume > previousVolume)
        guard abs(volume - previousVolume) > 0.000_5 || changesMute else { return }
        output.volume = volume
        systemVolume = output.volume
        if AppSettings.displaysAsSilent(systemVolume) {
            if !systemMuted {
                output.muted = true
                systemMuted = output.muted
            }
        } else if systemMuted && (unmuteIfAudible || systemVolume > previousVolume) {
            output.muted = false
            systemMuted = output.muted
        }
    }

    func toggleSystemMute() {
        guard canSetVolume else { return }
        if AppSettings.showsMuted(volume: systemVolume, muted: systemMuted) {
            if AppSettings.displaysAsSilent(systemVolume) {
                writeSystemVolume(AppSettings.restoredUnmuteLevel, unmuteIfAudible: true)
            } else {
                output.muted = false
                systemMuted = output.muted
            }
        } else {
            output.muted = true
            systemMuted = output.muted
        }
    }

    func openAudioPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Permission banner: ask for System Audio Recording without leaving the menu for Settings.
    /// A grant relaunches (a tap created before the grant stays quiet). A denial leaves the banner up.
    func requestAudioPermission() {
        engine.requestCapturePermission()
        capturePermission = AudioPermission.status
    }

    /// Called when the menu opens: picks up a permission granted in System Settings meanwhile.
    func menuOpened() {
        capturePermission = AudioPermission.status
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
