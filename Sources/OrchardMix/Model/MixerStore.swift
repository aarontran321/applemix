import AppKit
import OrchardMixCore
import Observation
import ServiceManagement

struct AppSettings: Codable, Equatable {
    var volume: Float = 1
    var muted = false
    var boost: Float = 1
    var deviceUID: String?
    var pinned = false
    /// Flat until the user shapes it. Remembered with the rest of the mix.
    var eq = EQSettings.off
    /// The curve last made by hand, so the preset menu can bring it back after a preset.
    var customEQ: EQSettings?

    static let boostLevels: [Float] = [1, 2, 3, 4]

    /// The level a click on the boost button goes to. After the loudest it returns to off.
    var nextBoost: Float { Self.boostLevels.first { $0 > boost } ?? 1 }

    /// Mix controls only — pin alone still needs to persist. An unused EQ is not a mix change.
    var isDefaultMix: Bool {
        volume == 1 && !muted && boost == 1 && deviceUID == nil && eq == .off && customEQ == nil
    }

    var shouldPersist: Bool { !isDefaultMix || pinned }
}

extension AppSettings {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let savedVolume = try values.decodeIfPresent(Float.self, forKey: .volume) ?? 1
        // Out of range is left alone here: the store drops those settings.
        volume = (0...1).contains(savedVolume) ? MixRoute.level(savedVolume) : savedVolume
        muted = try values.decodeIfPresent(Bool.self, forKey: .muted) ?? false
        let savedBoost = try values.decodeIfPresent(Float.self, forKey: .boost) ?? 1
        boost = Self.boostLevels.contains(savedBoost) ? savedBoost : 1
        deviceUID = try values.decodeIfPresent(String.self, forKey: .deviceUID)
        pinned = try values.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        eq = try values.decodeIfPresent(EQSettings.self, forKey: .eq) ?? .off
        // 0.2.1 saved a hand-made curve only as the current one.
        customEQ = try values.decodeIfPresent(EQSettings.self, forKey: .customEQ)
            ?? EQPreset.custom(afterEditing: eq, previous: nil)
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
    var isPinnedPlaceholder: Bool { app.processObjectIDs.isEmpty && !app.isActive }
}

private struct HeldApp {
    var name: String
    var pid: pid_t
}

/// One app's settings, observed on its own, so moving one slider redraws one row.
@Observable @MainActor
private final class SettingsBox {
    private(set) var value: AppSettings
    /// The same settings with the level left out, for views that don't show it.
    private(set) var options: AppSettings

    init(_ value: AppSettings) {
        self.value = value
        options = Self.withoutLevel(value)
    }

    func set(_ next: AppSettings) {
        if value != next { value = next }
        let rest = Self.withoutLevel(next)
        if options != rest { options = rest }
    }

    private static func withoutLevel(_ value: AppSettings) -> AppSettings {
        var value = value
        value.volume = 1
        return value
    }
}

@Observable @MainActor
final class MixerStore {
    private let monitor = AudioProcessMonitor()
    private let engine = AudioEngine()
    private let output = OutputDevice()
    /// Device list is only needed while the menu is open. Keeping it alive registers
    /// a listener per output device for the whole time the menu is closed.
    private var outputDevices: OutputDevices?
    let bluetooth = BluetoothDevices()
    let media = MediaControls()
    let callMicrophone = CallMicrophone()
    private static let settingsKey = "appSettings"
    private static let playingKey = "showOnlyPlaying"
    private static let ignoredKey = "ignoredApps"
    private static let equalizerKey = "showEqualizer"

    /// Saved settings by app. Views read them through `boxes` and `pinnedKeys`; change them only with `store`.
    @ObservationIgnored private var settings: [String: AppSettings] = [:]
    @ObservationIgnored private var boxes: [String: SettingsBox] = [:]
    private var pinnedKeys: Set<String> = []
    /// A drag changes the level many times a second. It is saved once it rests.
    @ObservationIgnored private var pendingSave: DispatchWorkItem?
    private static let saveDelay: TimeInterval = 0.4
    /// True once the open mixer has its first list, so filling that list doesn't count as a change.
    @ObservationIgnored private var menuListReady = false
    /// Looking up the name of an app that isn't running reads the disk.
    @ObservationIgnored private var placeholderNames: [String: String] = [:]
    private var ignored: [String: IgnoredAppInfo] = [:]
    private var sortedApps: [AudioApp] = []
    /// Apps that stopped, or that the user paused or muted from the mixer. Session-only, so a relaunch starts clean.
    private var held: [String: HeldApp] = [:]
    /// Rows the user removed, by the process they were. Until the app plays again.
    private var dismissed: [String: (pid: pid_t, date: Date)] = [:]
    /// Since when each app has been playing, as far as the mixer has seen.
    @ObservationIgnored private var activeSince: [String: Date] = [:]
    /// What was playing when the mixer closed. Clicking a browser to stop its video closes the mixer first.
    @ObservationIgnored private var playingAtClose: (date: Date, apps: [AudioApp])?
    @ObservationIgnored private var recency: [String: Int] = [:]
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var holdIdleSince: [String: Date] = [:]
    @ObservationIgnored private var holdDrops: [String: DispatchWorkItem] = [:]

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
    /// Counts login status reads, so a slow one can't overwrite a newer one.
    @ObservationIgnored private var loginRead = 0
    var showOnlyPlaying = UserDefaults.standard.bool(forKey: playingKey) {
        didSet { UserDefaults.standard.set(showOnlyPlaying, forKey: Self.playingKey) }
    }

    /// Off hides the equalizer and plays every app without it. Saved curves are kept for when it's back on.
    var showEqualizer = UserDefaults.standard.object(forKey: equalizerKey) as? Bool ?? true {
        didSet {
            guard showEqualizer != oldValue else { return }
            UserDefaults.standard.set(showEqualizer, forKey: Self.equalizerKey)
            for app in sortedApps { apply(settings(for: app), to: app) }
            monitor.setIdleWatch(keysNeedingTap())
        }
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.settingsKey),
           let saved = try? JSONDecoder().decode([String: AppSettings].self, from: data) {
            settings = saved.filter {
                (0...1).contains($0.value.volume) && $0.value.shouldPersist && !$0.key.hasPrefix("pid:")
            }
            pinnedKeys = Set(settings.filter(\.value.pinned).keys)
        }
        if let data = UserDefaults.standard.data(forKey: Self.ignoredKey),
           let saved = try? JSONDecoder().decode([String: IgnoredAppInfo].self, from: data) {
            ignored = saved.filter { !$0.key.hasPrefix("pid:") }
        }
        monitor.onChange = { [weak self] in self?.syncApps() }
        monitor.onRunningAppsChange = { [weak self] in self?.refreshHolds() }
        engine.onChange = { [weak self] in
            guard let self else { return }
            self.errors = self.engine.errors
        }
        output.onChange = { [weak self] in self?.syncOutput() }
        media.onPlayerStarted = { [weak self] in self?.dismissed[$0] = nil }
        // Menu starts closed: no device-list walk, no process-list listeners, no login
        // check. Apps saved below 100% are the only ones watched, so they still get a tap
        // when they play.
        monitor.setIdleWatch(keysNeedingTap())
        syncOutput()
        syncApps()
    }

    /// True when this mix must keep a tap while the app is playing. 100% on the default
    /// device does not.
    private func needsTap(_ value: AppSettings) -> Bool {
        MixRoute.plan(volume: value.volume, muted: value.muted, boost: value.boost,
                      deviceUID: value.deviceUID, eq: routeEQ(value), playing: true) == .engaged
    }

    /// The curve the route hears: none while the equalizer is off in settings.
    private func routeEQ(_ value: AppSettings) -> EQSettings {
        showEqualizer ? value.eq : .off
    }

    private func keysNeedingTap() -> Set<String> {
        Set(settings.compactMap { key, value in
            guard !isIgnored(key), needsTap(value) else { return nil }
            return key
        })
    }

    /// Playing apps, then pinned silent ones, then open music players, then apps that stopped a moment ago.
    /// Ignored apps are excluded.
    var rows: [MixerRow] {
        var result: [MixerRow] = []
        let live = sortedApps.filter { !isIgnored($0.id) && !($0.isActive && isDismissed($0)) }
        let playing = live.filter(\.isActive)
        result.append(contentsOf: playing.map { MixerRow(app: $0) })

        var seen = Set(playing.map(\.id))
        let callPlaying = playing.contains { CallAttribution.isCallApp($0.id) || CallAttribution.isCallService($0.id) }
        if callPlaying {
            for app in live where !app.isActive && CallAttribution.isCallApp(app.id) && !seen.contains(app.id) {
                result.append(MixerRow(app: app))
                seen.insert(app.id)
            }
        }
        for app in live where !app.isActive && pinnedKeys.contains(app.id) {
            result.append(MixerRow(app: app))
            seen.insert(app.id)
        }
        for key in pinnedKeys.sorted() where !seen.contains(key) && ignored[key] == nil {
            if key.hasPrefix("pid:") { continue }
            let name = sortedApps.first { $0.id == key }?.name ?? placeholderName(key)
            let placeholder = AudioApp(id: key, name: name, pid: 0, processObjectIDs: [], isPlaying: false)
            result.append(MixerRow(app: placeholder))
            seen.insert(key)
        }

        for app in live where !app.isActive && !seen.contains(app.id) && keepsPlayer(app) {
            result.append(MixerRow(app: app))
            seen.insert(app.id)
        }

        for key in held.keys.sorted() where !seen.contains(key) && ignored[key] == nil {
            guard let info = held[key] else { continue }
            if let app = live.first(where: { $0.id == key }) {
                result.append(MixerRow(app: app))
            } else if let placeholder = heldPlaceholder(key: key, info: info) {
                result.append(MixerRow(app: placeholder))
            } else {
                continue
            }
            seen.insert(key)
        }

        if !showOnlyPlaying {
            for app in live where !app.isActive && !seen.contains(app.id) {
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
        settings(forKey: app.id)
    }

    /// Everything but the level: `volume` is always 1 here. A row that reads this isn't rebuilt while
    /// its slider moves.
    func options(for app: AudioApp) -> AppSettings {
        box(app.id).options
    }

    func settings(forKey key: String) -> AppSettings {
        box(key).value
    }

    private func box(_ key: String) -> SettingsBox {
        if let box = boxes[key] { return box }
        let box = SettingsBox(settings[key] ?? AppSettings())
        boxes[key] = box
        return box
    }

    private func store(_ value: AppSettings, for key: String) {
        settings[key] = value.shouldPersist ? value : nil
        boxes[key]?.set(value)
        if value.pinned != pinnedKeys.contains(key) {
            if value.pinned { pinnedKeys.insert(key) } else { pinnedKeys.remove(key) }
        }
    }

    private func placeholderName(_ key: String) -> String {
        if let name = placeholderNames[key] { return name }
        let name = NSWorkspace.shared.urlForApplication(withBundleIdentifier: key)
            .map { FileManager.default.displayName(atPath: $0.path) } ?? key
        placeholderNames[key] = name
        return name
    }

    func isIgnored(_ key: String) -> Bool {
        ignored[key] != nil
    }

    func isPinned(_ app: AudioApp) -> Bool {
        pinnedKeys.contains(app.id)
    }

    /// A quiet app that keeps its place among the playing ones without being pinned.
    func isHeld(_ app: AudioApp) -> Bool {
        held[app.id] != nil || keepsPlayer(app)
    }

    private func keepsPlayer(_ app: AudioApp) -> Bool {
        HeldMixerRow.keepsPlayer(app.id, pid: app.pid, dismissedPID: dismissed[app.id]?.pid)
    }

    /// Take a quiet row off the list until the app plays again.
    func dismiss(_ app: AudioApp) {
        let live = sortedApps.first { $0.id == app.id } ?? app
        dropHold(app.id)
        guard live.isActive || HeldMixerRow.musicPlayers.contains(app.id) else { return }
        let date = Date()
        dismissed[app.id] = (live.pid, date)
        guard live.isActive else { return }
        // Paused, but the app hasn't let go of its audio yet. Never hide one that keeps making sound.
        DispatchQueue.main.asyncAfter(deadline: .now() + HeldMixerRow.lingerLimit) { [weak self] in
            // It may have been removed again since, with a wait of its own.
            guard let self, self.dismissed[app.id]?.date == date,
                  self.sortedApps.contains(where: { $0.id == app.id && $0.isActive }) else { return }
            self.dismissed[app.id] = nil
        }
    }

    private func isDismissed(_ app: AudioApp) -> Bool {
        dismissed[app.id]?.pid == app.pid
    }

    /// A removed app started playing again. Reopening the mixer lists every playing app as new, including
    /// one that is only slow to let go of its audio, so that alone doesn't count.
    private func restoreIfRestarted(_ app: AudioApp, wasActive: Bool?) {
        guard app.isActive, wasActive != true, let removed = dismissed[app.id] else { return }
        if wasActive == false || menuListReady || Date().timeIntervalSince(removed.date) > HeldMixerRow.lingerLimit {
            dismissed[app.id] = nil
        }
    }

    /// True as soon as the app is paused, even while a browser still holds its audio open.
    func canDismiss(_ app: AudioApp) -> Bool {
        guard !isPinned(app), isHeld(app) else { return false }
        return !app.isActive || media.supports(app) && !media.isPlaying(app)
    }

    private func staysAfterStop(_ app: AudioApp) -> Bool {
        guard !app.id.hasPrefix("pid:"), !isDismissed(app),
              !CallAttribution.isCallApp(app.id), !CallAttribution.isCallService(app.id) else { return false }
        let playedFor = activeSince[app.id].map { Date().timeIntervalSince($0) } ?? 0
        return HeldMixerRow.holdsAfterStop(isMedia: media.supports(app), playedFor: playedFor)
    }

    /// Hold the rows of `playing` that `apps` no longer has playing. `refreshHolds` drops them later.
    private func holdStopped(_ playing: [AudioApp], in apps: [AudioApp], since: Date) {
        let active = Set(apps.filter(\.isActive).map(\.id))
        for app in playing where !active.contains(app.id) && !isIgnored(app.id) && held[app.id] == nil {
            held[app.id] = HeldApp(name: app.name, pid: app.pid)
            holdIdleSince[app.id] = since
        }
    }

    /// Play or pause from the mixer. Pausing keeps the row so Play stays reachable.
    func togglePlayback(_ app: AudioApp) {
        let pausing = media.isPlaying(app)
        media.send(.togglePlayPause, to: app)
        if pausing { hold(app) }
    }

    /// Called when a drag starts. Builds the route before the level moves, so the drag is a gain
    /// change. The unavoidable mute-to-first-buffer gap (about 30 ms) lands on the grab.
    func sliderGrabbed(_ app: AudioApp) {
        guard !isIgnored(app.id) else { return }
        let value = settings(for: app)
        let live = sortedApps.first(where: { $0.id == app.id }) ?? app
        engine.prepare(key: live.id, processObjectIDs: live.processObjectIDs,
                       volume: value.volume, muted: value.muted, boost: value.boost,
                       deviceUID: value.deviceUID, eq: routeEQ(value),
                       playing: live.isPlaying)
    }

    /// A grab that ends back at 100% keeps the route only for the idle grace, then releases it.
    func sliderReleased(_ app: AudioApp) {
        guard !isIgnored(app.id) else { return }
        let live = sortedApps.first(where: { $0.id == app.id }) ?? app
        apply(settings(for: live), to: live)
    }

    func setVolume(_ volume: Float, for app: AudioApp) {
        var value = settings(for: app)
        value.volume = MixRoute.level(volume)
        if value.muted && volume > 0 { value.muted = false }
        update(app, value)
    }

    func adjustVolume(step: Float, for app: AudioApp) {
        let current = settings(for: app)
        let next = MixRoute.level(current.volume + step)
        var value = current
        value.volume = next
        if step > 0 && value.muted { value.muted = false }
        if step < 0 && !value.muted && next <= 0.001 { value.muted = true }
        update(app, value)
        if value.muted { hold(app) }
    }

    func toggleMute(_ app: AudioApp) {
        var value = settings(for: app)
        value.muted.toggle()
        update(app, value)
        if value.muted { hold(app) }
    }

    func setMute(_ muted: Bool, for app: AudioApp) {
        var value = settings(for: app)
        value.muted = muted
        update(app, value)
        if muted { hold(app) }
    }

    func setBoost(_ boost: Float, for app: AudioApp) {
        guard AppSettings.boostLevels.contains(boost) else { return }
        var value = settings(for: app)
        value.boost = boost
        update(app, value)
    }

    func setEQBand(_ index: Int, _ gain: Float, for app: AudioApp) {
        var value = settings(for: app)
        let next = EQSettings.snapped(gain)
        guard value.eq.bands.indices.contains(index), value.eq.bands[index] != next else { return }
        value.eq.bands[index] = next
        value.customEQ = EQPreset.custom(afterEditing: value.eq, previous: value.customEQ)
        update(app, value)
    }

    /// A preset, or the app's own Custom curve.
    func applyEQ(_ eq: EQSettings, for app: AudioApp) {
        var value = settings(for: app)
        guard value.eq != eq else { return }
        value.eq = eq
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
        dropHold(app.id)
        engine.remove(key: app.id)
        errors[app.id] = nil
        // Keep volume settings so un-ignore restores them; drop pin since it's hidden.
        if var value = settings[app.id] {
            value.pinned = false
            store(value, for: app.id)
            saveSettings()
        }
        monitor.setIdleWatch(keysNeedingTap())
        syncApps()
    }

    func unignore(_ key: String) {
        ignored[key] = nil
        persistIgnored()
        monitor.setIdleWatch(keysNeedingTap())
        syncApps()
    }

    private func update(_ app: AudioApp, _ value: AppSettings) {
        guard !isIgnored(app.id) else { return }
        let live = sortedApps.first(where: { $0.id == app.id }) ?? app
        store(value, for: app.id)
        apply(value, to: live)
        if !app.id.hasPrefix("pid:") { saveSoon() }
        monitor.setIdleWatch(keysNeedingTap())
    }

    private func saveSoon() {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveSettings() }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.saveDelay, execute: work)
    }

    private func saveSettings() {
        pendingSave?.cancel()
        pendingSave = nil
        let persistable = settings.filter { !$0.key.hasPrefix("pid:") && $0.value.shouldPersist }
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
                     boost: value.boost, deviceUID: value.deviceUID,
                     eq: routeEQ(value), playing: app.isPlaying)
    }

    private func syncApps() {
        let apps = monitor.apps
        let previous = Dictionary(uniqueKeysWithValues: sortedApps.map { ($0.id, $0.isActive) })
        let current = Set(apps.map(\.id))
        for key in previous.keys where !current.contains(key) {
            engine.remove(key: key)
            recency[key] = nil
            if key.hasPrefix("pid:"), let pid = pid_t(key.dropFirst(4)), kill(pid, 0) != 0, errno == ESRCH {
                store(AppSettings(), for: key)
                boxes[key] = nil
            }
        }
        revision += 1
        for app in apps {
            if previous[app.id] != app.isActive { recency[app.id] = revision }
            restoreIfRestarted(app, wasActive: previous[app.id])
            if isIgnored(app.id) {
                engine.remove(key: app.id)
                continue
            }
            apply(settings[app.id] ?? AppSettings(), to: app)
        }
        if menuListReady {
            holdStopped(sortedApps.filter { $0.isActive && staysAfterStop($0) }, in: apps, since: Date())
        }
        // Already playing when the mixer opened: there is no telling since when, so not a short sound.
        let now = menuListReady ? Date() : .distantPast
        activeSince = Dictionary(uniqueKeysWithValues: apps.filter(\.isActive).map { ($0.id, activeSince[$0.id] ?? now) })
        sortedApps = apps.sorted { lhs, rhs in
            if lhs.isActive != rhs.isActive { return lhs.isActive }
            let left = recency[lhs.id, default: 0]
            let right = recency[rhs.id, default: 0]
            if left != right { return left > right }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        refreshHolds()
        // An app that just started playing may also become the now-playing app.
        if menuListReady, Set(previous.filter(\.value).keys) != Set(apps.filter(\.isActive).map(\.id)) {
            media.refreshAfterPlaybackChange()
        }
    }

    private func deviceList() -> OutputDevices {
        if let outputDevices { return outputDevices }
        let list = OutputDevices()
        list.onChange = { [weak self] in self?.syncDevices() }
        outputDevices = list
        return list
    }

    private func syncDevices() {
        let list = deviceList()
        let defaultUID = list.defaultUID
        let routed = Set(settings.values.compactMap(\.deviceUID))
        outputs = list.devices.filter { device in
            guard device.isVirtualLoopback else { return true }
            return device.uid == defaultUID || routed.contains(device.uid)
        }
        self.defaultUID = defaultUID
    }

    func setDefaultOutput(_ uid: String) {
        bluetooth.clearErrors()
        deviceList().setDefault(uid: uid)
    }

    private func syncOutput() {
        let name = output.name, volume = output.volume, muted = output.muted, settable = output.canSetVolume
        if deviceName != name { deviceName = name }
        // Devices round the level they were given. That echo isn't a move, so don't redraw for it.
        if abs(systemVolume - volume) > 0.004 || (volume == 0) != (systemVolume == 0) { systemVolume = volume }
        if systemMuted != muted { systemMuted = muted }
        if canSetVolume != settable { canSetVolume = settable }
    }

    func setSystemVolume(_ volume: Float) {
        // Reading it back would wait on coreaudiod every tick. If the device rounds it, its listener says so.
        let volume = min(1, max(0, volume))
        output.volume = volume
        systemVolume = volume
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

    /// Called when the menu opens: picks up a permission granted in System Settings meanwhile.
    func menuOpened() {
        monitor.setMenuOpen(true)
        menuListReady = true
        if let last = playingAtClose { holdStopped(last.apps, in: sortedApps, since: last.date) }
        playingAtClose = nil
        syncDevices()
        bluetooth.setMenuOpen(true)
        callMicrophone.setMenuOpen(true)
        bluetooth.refresh()
        media.refresh()
        // A browser can take a few seconds to register after its audio starts.
        media.refreshLater { [weak self] in
            guard let self else { return false }
            return self.sortedApps.contains { $0.isActive && !self.media.supports($0) }
        }
        refreshHolds()
        refreshLoginStatus()
        if !errors.isEmpty { engine.retryFailed() }
    }

    /// Menu closed: drop the device list, stop watching apps that are at 100%,
    /// and drop connect errors.
    func menuClosed() {
        playingAtClose = (Date(), sortedApps.filter { $0.isActive && staysAfterStop($0) })
        menuListReady = false
        media.cancelFollowUps()
        placeholderNames.removeAll()
        if pendingSave != nil { saveSettings() }
        bluetooth.setMenuOpen(false)
        callMicrophone.setMenuOpen(false)
        outputDevices = nil
        monitor.setIdleWatch(keysNeedingTap())
        monitor.setMenuOpen(false)
    }

    /// The status comes from another process, so it is read off the main thread: opening the mixer waited on it.
    private func refreshLoginStatus() {
        loginRead += 1
        let read = loginRead
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let status = SMAppService.mainApp.status
            DispatchQueue.main.async {
                guard let self, self.loginRead == read else { return }
                self.showLoginStatus(status)
            }
        }
    }

    private func showLoginStatus(_ status: SMAppService.Status) {
        launchAtLogin = status == .enabled
        loginNeedsApproval = status == .requiresApproval
    }

    func toggleLaunchAtLogin() {
        loginError = nil
        do {
            // The row may not have the status yet just after the mixer opens, so ask.
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            loginError = error.localizedDescription
        }
        // Read now, not later: a second click must see what the first one did.
        loginRead += 1
        showLoginStatus(SMAppService.mainApp.status)
    }

    func shutdown() {
        if pendingSave != nil { saveSettings() }
        media.cancelFollowUps()
        bluetooth.setMenuOpen(false)
        monitor.stop()
        callMicrophone.stop()
        outputDevices?.onChange = nil
        outputDevices = nil
        output.onChange = nil
        engine.onChange = nil
        engine.removeAll()
        holdDrops.values.forEach { $0.cancel() }
        holdDrops.removeAll()
    }

    private func hold(_ app: AudioApp) {
        guard !isIgnored(app.id) else { return }
        let live = sortedApps.first(where: { $0.id == app.id }) ?? app
        held[app.id] = HeldApp(name: live.name, pid: live.pid)
        refreshHolds()
    }

    private func dropHold(_ key: String) {
        held[key] = nil
        holdIdleSince[key] = nil
        holdDrops[key]?.cancel()
        holdDrops[key] = nil
    }

    /// Keep a held row while the app is open and recently active. Drop it after idle or quit.
    private func refreshHolds() {
        let live = Dictionary(uniqueKeysWithValues: sortedApps.map { ($0.id, $0) })
        for key in Array(held.keys) {
            guard let info = held[key] else { continue }
            if isIgnored(key) {
                dropHold(key)
                continue
            }
            let app = live[key]
            let running = appIsRunning(key: key, pid: app?.pid ?? info.pid)
            let playing = app?.isActive == true
            if playing {
                // Resume after a mixer pause: the row is live again, so stop holding it.
                // Right after Pause, Spotify can still report playing for a couple of seconds.
                if holdIdleSince[key] != nil {
                    dropHold(key)
                    continue
                }
                holdDrops[key]?.cancel()
                holdDrops[key] = nil
                continue
            }
            let idleSince = holdIdleSince[key] ?? Date()
            holdIdleSince[key] = idleSince
            let idleFor = Date().timeIntervalSince(idleSince)
            if HeldMixerRow.shouldDrop(running: running, playing: false, idleFor: idleFor) {
                dropHold(key)
                continue
            }
            scheduleHoldDrop(key, after: HeldMixerRow.idleTimeout - idleFor)
        }
    }

    private func scheduleHoldDrop(_ key: String, after delay: TimeInterval) {
        holdDrops[key]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.refreshHolds()
        }
        holdDrops[key] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.05, delay), execute: work)
    }

    private func heldPlaceholder(key: String, info: HeldApp) -> AudioApp? {
        guard appIsRunning(key: key, pid: info.pid) else { return nil }
        let running = runningApplication(key: key, pid: info.pid)
        let pid = running?.processIdentifier ?? info.pid
        let name = running?.localizedName ?? info.name
        return AudioApp(id: key, name: name, pid: pid, processObjectIDs: [], isPlaying: false)
    }

    private func appIsRunning(key: String, pid: pid_t) -> Bool {
        if runningApplication(key: key, pid: pid) != nil { return true }
        if pid > 0, kill(pid, 0) == 0 { return true }
        return false
    }

    private func runningApplication(key: String, pid: pid_t) -> NSRunningApplication? {
        if !key.hasPrefix("pid:"),
           let app = NSRunningApplication.runningApplications(withBundleIdentifier: key).first {
            return app
        }
        if pid > 0 { return NSRunningApplication(processIdentifier: pid) }
        return nil
    }
}
