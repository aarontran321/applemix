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
    /// Linear pre-gain peak per app that currently has a route. Not observed: the meter views
    /// poll this while the menu is open, so a level change doesn't redraw the whole row.
    /// Empty while the menu is closed, and missing for an app with no route. Never starts a tap.
    @ObservationIgnored private var peaks: [String: Float] = [:]
    @ObservationIgnored private var metersActive = false
    @ObservationIgnored private var peakTimer: Timer?
    @ObservationIgnored private var meterSawWindow = false
    @ObservationIgnored private var meterStarted = Date()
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
        if muted { return "speaker.slash.fill" }
        if volume == 0 { return "speaker.fill" }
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
        var value = settings(for: app)
        value.volume = min(1, max(0, volume))
        if value.muted && volume > 0 { value.muted = false }
        update(app, value)
    }

    func adjustVolume(step: Float, for app: AudioApp) {
        let current = settings(for: app)
        let next = min(1, max(0, current.volume + step))
        var value = current
        value.volume = next
        if step > 0 && value.muted { value.muted = false }
        if step < 0 && !value.muted && next <= 0.001 { value.muted = true }
        update(app, value)
    }

    func toggleMute(_ app: AudioApp) {
        var value = settings(for: app)
        value.muted.toggle()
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
        output.volume = volume
        systemVolume = output.volume
        if volume > 0 && systemMuted {
            output.muted = false
            systemMuted = false
        }
    }

    func adjustSystemVolume(step: Float) {
        let next = min(1, max(0, systemVolume + step))
        setSystemVolume(next)
        if step < 0 && next <= 0.001 && !systemMuted {
            output.muted = true
            systemMuted = true
        }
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

    /// Called when the menu opens: picks up a permission granted in System Settings meanwhile,
    /// and starts reading peaks from routes that already exist.
    func menuOpened() {
        bluetooth.refresh()
        refreshLoginStatus()
        if !errors.isEmpty { engine.retryFailed() }
        startPeakUpdates()
    }

    /// Menu closed: stop the refresh and tell routes to skip peak work.
    func menuClosed() {
        stopPeakUpdates()
    }

    /// Nil when the menu is closed or this app has no route. Does not create a tap.
    func peak(for key: String) -> Float? {
        guard metersActive else { return nil }
        return peaks[key]
    }

    private func startPeakUpdates() {
        metersActive = true
        meterSawWindow = false
        meterStarted = Date()
        engine.setMetering(true)
        pullPeaks()
        guard peakTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickPeaks() }
        }
        timer.tolerance = 1.0 / 60.0
        RunLoop.main.add(timer, forMode: .common)
        peakTimer = timer
    }

    private func stopPeakUpdates() {
        peakTimer?.invalidate()
        peakTimer = nil
        metersActive = false
        engine.setMetering(false)
        peaks = [:]
    }

    private func tickPeaks() {
        if menuIsVisible {
            meterSawWindow = true
            pullPeaks()
            return
        }
        // onAppear can run before the panel is on screen. Once it has been shown, or it
        // never appears, stop so a closed menu does not keep reading routes.
        let gaveUp = Date().timeIntervalSince(meterStarted) > 0.5
        if meterSawWindow || gaveUp { stopPeakUpdates() }
    }

    private var menuIsVisible: Bool {
        NSApp.windows.contains { $0.isVisible && $0.frame.width >= Layout.width - 1 }
    }

    private func pullPeaks() {
        let next = engine.peakLevels()
        if next != peaks { peaks = next }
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
        stopPeakUpdates()
        monitor.stop()
        outputDevices.onChange = nil
        output.onChange = nil
        engine.onChange = nil
        engine.removeAll()
    }
}
