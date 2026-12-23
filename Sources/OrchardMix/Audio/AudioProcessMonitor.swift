import AppKit
import OrchardMixCore
import CoreAudio
import Darwin

struct AudioApp: Identifiable, Equatable {
    let id: String
    let name: String
    let pid: pid_t
    var processObjectIDs: [AudioObjectID]
    /// Producing audio right now. Only this may start a tap.
    var isPlaying: Bool
    /// Playing a video that may be muted at its source, so there can be no audio to tap yet.
    var hasVideo = false
    /// Belongs with the playing apps in the list.
    var isActive: Bool { isPlaying || hasVideo }
}

/// The running apps as one refresh sees them. Every fact about an app (pid, bundle ID, policy) is a call
/// to another process, and reading them for all running apps took longer than the rest of the refresh.
/// So apps are looked up one at a time, once each, and the whole list is read only when that fails.
@MainActor
private final class RunningApps {
    private lazy var all = NSWorkspace.shared.runningApplications.compactMap { app in
        app.bundleIdentifier.map { (id: $0, app: app) }
    }
    /// Regular apps by pid. A stored nil means the pid was looked up and isn't one.
    private var regular: [pid_t: NSRunningApplication?] = [:]

    func regularApp(_ pid: pid_t) -> NSRunningApplication? {
        if let known = regular[pid] { return known }
        let app = NSRunningApplication(processIdentifier: pid)
        let found = app?.activationPolicy == .regular ? app : nil
        regular.updateValue(found, forKey: pid)
        return found
    }

    func regularApps(where matches: (String) -> Bool) -> [NSRunningApplication] {
        all.filter { matches($0.id) && $0.app.activationPolicy == .regular }.map(\.app)
    }
}

@MainActor
final class AudioProcessMonitor {
    private(set) var apps: [AudioApp] = []

    /// System audio services → the user-facing apps they play for. FaceTime and Phone calls
    /// (including Continuity calls) are played by avconferenced, never by the app itself.
    private static let serviceOwners = CallAttribution.serviceOwners
    var onChange: (() -> Void)?
    /// An app opened or quit, even one with no audio. Only while the menu is open.
    var onRunningAppsChange: (() -> Void)?
    /// Last FaceTime or Phone that was frontmost. Used when a call starts in the background.
    private var lastActiveCallApp: String?
    /// Call app that owns the live shared service. Held so focusing the other call app
    /// does not move the row or apply that app's saved volume mid-call.
    private var heldCallOwner: String?

    private var listListener: AudioListener?
    /// Finds media that started muted. Only while the menu is open.
    private var videoLocks: VideoLocks?
    /// IsRunningOutput is the playing flag, but it does not notify for every client.
    /// IsRunning does, and the output flag has already flipped when that callback runs.
    private var outputListeners: [AudioObjectID: [AudioListener]] = [:]
    /// A process keeps its bundle ID for life. The pid is still read each time, so an object ID that
    /// comes back for another process is never mistaken for the old one.
    private var bundleIDs: [AudioObjectID: (pid: pid_t, bundleID: String)] = [:]
    private var observers: [NSObjectProtocol] = []
    private var refreshPending = false
    private var accepting = true
    /// False from launch until the menu opens. Closed means no process-list walk unless
    /// some app is below 100% and actually needs a tap.
    private var menuOpen = false
    /// Bundle ids and `pid:` keys that are not unity. Empty while every app is at 100%.
    private var idleWatch: Set<String> = []

    /// Menu open lists every app. Menu closed lists only `idleWatch`.
    func setMenuOpen(_ open: Bool) {
        guard open != menuOpen else {
            if open { refresh() }
            return
        }
        menuOpen = open
        configureObservers()
        refresh()
    }

    /// Apps whose saved mix is not 100% on the default device. Ignored while the menu is open.
    func setIdleWatch(_ keys: Set<String>) {
        let changed = keys != idleWatch
        idleWatch = keys
        guard !menuOpen else { return }
        if changed { configureObservers() }
        if changed { refresh() }
    }

    func stop() {
        accepting = false
        onChange = nil
        onRunningAppsChange = nil
        listListener = nil
        outputListeners.removeAll()
        stopVideoLocks()
        removeWorkspaceObservers()
    }

    private func configureObservers() {
        let trackList = menuOpen || !idleWatch.isEmpty
        if trackList {
            if listListener == nil {
                listListener = listen(systemObject, kAudioHardwarePropertyProcessObjectList)
            }
        } else {
            listListener = nil
            outputListeners.removeAll()
        }
        if menuOpen {
            installWorkspaceObservers()
            if videoLocks == nil {
                videoLocks = VideoLocks { [weak self] in self?.scheduleRefresh() }
            }
        } else {
            stopVideoLocks()
            removeWorkspaceObservers()
        }
    }

    private func stopVideoLocks() {
        videoLocks?.stop()
        videoLocks = nil
    }

    private func installWorkspaceObservers() {
        guard observers.isEmpty else { return }
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            let token = NSWorkspace.shared.notificationCenter.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.scheduleRefresh()
                    self?.onRunningAppsChange?()
                }
            }
            observers.append(token)
        }
    }

    private func removeWorkspaceObservers() {
        guard !observers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        observers.forEach { center.removeObserver($0) }
        observers.removeAll()
    }

    /// Cheap reject for the closed menu: skip parent walks for processes that cannot
    /// belong to an app we would actually tap.
    private func mayBelongToWatch(_ bundleID: String?, pid: pid_t) -> Bool {
        if idleWatch.contains("pid:\(pid)") { return true }
        guard let bundleID else { return true }
        if idleWatch.contains(bundleID) { return true }
        if idleWatch.contains(where: { bundleID.hasPrefix($0 + ".") }) { return true }
        if CallAttribution.isCallApp(bundleID) { return idleWatch.contains(where: CallAttribution.isCallApp) }
        if let owners = Self.serviceOwners[bundleID], owners.contains(where: idleWatch.contains) { return true }
        if bundleID.hasPrefix("com.apple.WebKit") { return true }
        return false
    }

    private func listen(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> AudioListener? {
        AudioListener(id, selector) { [weak self] in self?.scheduleRefresh() }
    }

    private func scheduleRefresh() {
        guard !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.accepting else { return }
            self.refreshPending = false
            self.refresh()
        }
    }

    private func refresh() {
        // Nothing to route and the menu is closed: do not walk the process list or
        // keep per-process listeners. A 100% app must not leave a tap or a wakeup behind.
        if !menuOpen && idleWatch.isEmpty {
            outputListeners.removeAll()
            bundleIDs.removeAll()
            heldCallOwner = nil
            guard !apps.isEmpty else { return }
            apps = []
            onChange?()
            return
        }
        // A failed list read during a process change shouldn't tear down every active tap.
        guard let ids = processObjectIDs() else { return }
        let current = Set(ids)
        outputListeners = outputListeners.filter { current.contains($0.key) }
        bundleIDs = bundleIDs.filter { current.contains($0.key) }
        let running = RunningApps()
        var grouped: [String: AudioApp] = [:]
        var keptListeners = Set<AudioObjectID>()
        if let active = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
           CallAttribution.isCallApp(active) {
            lastActiveCallApp = active
        }
        var sawPlayingCallService = false

        for id in ids.sorted() {
            let pid = readProperty(id, kAudioProcessPropertyPID, initial: pid_t(0))
            guard pid > 0, pid != getpid() else { continue }
            let bundleID = bundleID(of: id, pid: pid)
            // Never list OrchardMix itself (incl. another instance): its audio is other apps' re-played audio.
            if let bundleID, bundleID == Bundle.main.bundleIdentifier { continue }
            if !menuOpen && !mayBelongToWatch(bundleID, pid: pid) { continue }
            let playing = readProperty(id, kAudioProcessPropertyIsRunningOutput, initial: UInt32(0)) == 1
            let owner = owningApp(pid: pid, bundleID: bundleID, running: running)
            if playing && CallAttribution.isCallService(bundleID) { sawPlayingCallService = true }
            // Ownerless processes are shown only while playing, and never macOS services
            // (e.g. avconferenced holding the mic for calls/Continuity): they aren't media.
            // A playing call service with no running FaceTime or Phone still gets a row
            // so the call is not hidden.
            let callServiceFallback = playing && CallAttribution.isCallService(bundleID)
            guard owner != nil || (playing && !isSystemProcess(pid)) || callServiceFallback else { continue }

            let ownerPID = owner?.processIdentifier ?? pid
            let ownerBundleID = owner == nil ? bundleID : owner?.bundleIdentifier
            let key = ownerBundleID ?? "pid:\(ownerPID)"
            // Closed menu: a 100% app is not listed and gets no running listener, so its
            // playback does not wake us and cannot keep a tap.
            if !menuOpen && !idleWatch.contains(key) {
                let watchingCall = idleWatch.contains(where: CallAttribution.isCallApp)
                if !(watchingCall && (CallAttribution.isCallApp(key) || CallAttribution.isCallService(key))) {
                    continue
                }
            }
            if outputListeners[id] == nil {
                let listeners = [
                    listen(id, kAudioProcessPropertyIsRunningOutput),
                    listen(id, kAudioProcessPropertyIsRunning),
                ].compactMap { $0 }
                if !listeners.isEmpty { outputListeners[id] = listeners }
            }
            keptListeners.insert(id)
            var app = grouped[key] ?? AudioApp(
                id: key, name: owner?.localizedName ?? processName(ownerPID), pid: ownerPID,
                processObjectIDs: [], isPlaying: false
            )
            app.processObjectIDs.append(id)
            app.isPlaying = app.isPlaying || playing
            grouped[key] = app
        }

        if let videoLocks {
            videoLocks.update()
            for pid in videoLocks.pids where pid != getpid() {
                guard let owner = owningApp(pid: pid, bundleID: nil, running: running) else { continue }
                let key = owner.bundleIdentifier ?? "pid:\(owner.processIdentifier)"
                var app = grouped[key] ?? AudioApp(
                    id: key, name: owner.localizedName ?? processName(owner.processIdentifier),
                    pid: owner.processIdentifier, processObjectIDs: [], isPlaying: false
                )
                app.hasVideo = true
                grouped[key] = app
            }
        }

        if menuOpen {
            // Listed even before they have made a sound: call apps, and music players for their Play button.
            for app in running.regularApps(where: {
                CallAttribution.isCallApp($0) || HeldMixerRow.musicPlayers.contains($0)
            }) {
                guard let bundleID = app.bundleIdentifier else { continue }
                if grouped[bundleID] == nil {
                    grouped[bundleID] = AudioApp(
                        id: bundleID, name: app.localizedName ?? bundleID, pid: app.processIdentifier,
                        processObjectIDs: [], isPlaying: false
                    )
                }
            }
        }
        if !sawPlayingCallService { heldCallOwner = nil }

        outputListeners = outputListeners.filter { keptListeners.contains($0.key) }
        let updated = grouped.values.sorted { $0.id < $1.id }
        guard updated != apps else { return }
        apps = updated
        onChange?()
    }

    private func bundleID(of id: AudioObjectID, pid: pid_t) -> String? {
        if let known = bundleIDs[id], known.pid == pid { return known.bundleID }
        guard let bundleID = processBundleID(id) else { return nil }
        bundleIDs[id] = (pid, bundleID)
        return bundleID
    }

    private func owningApp(pid: pid_t, bundleID: String?, running: RunningApps) -> NSRunningApplication? {
        // Some apps play through a shared system service rather than their own process.
        if let bundleID, let apps = Self.serviceOwners[bundleID] {
            let candidates = running.regularApps(where: apps.contains)
            let active = candidates.first(where: \.isActive)?.bundleIdentifier
            guard let chosen = CallAttribution.owner(
                running: candidates.compactMap(\.bundleIdentifier), active: active,
                lastActive: lastActiveCallApp, held: heldCallOwner
            ) else { return nil }
            heldCallOwner = chosen
            return candidates.first(where: { $0.bundleIdentifier == chosen })
        }
        if let responsible = responsiblePID?(pid), let app = running.regularApp(responsible) { return app }
        var candidate = pid
        var visited = Set<pid_t>()
        while candidate > 1, visited.insert(candidate).inserted {
            if let app = running.regularApp(candidate) { return app }
            candidate = parentPID(candidate)
        }
        guard let bundleID else { return nil }
        let mayOwn = { (id: String) in bundleID == id || bundleID.hasPrefix(id + ".") }
        // This reads every running app. Closed, only an app being watched is worth that.
        guard menuOpen || idleWatch.contains(where: mayOwn) || CallAttribution.isCallApp(bundleID) else { return nil }
        // Prefer the most specific ID if the user has related apps running.
        let candidates = running.regularApps(where: mayOwn)
        let ownerID = CallAttribution.appBundleID(forProcess: bundleID,
                                                  runningAppIDs: candidates.compactMap(\.bundleIdentifier))
        return candidates.first { $0.bundleIdentifier == ownerID }
    }
}

typealias ResponsiblePID = @convention(c) (pid_t) -> pid_t
let responsiblePID: ResponsiblePID? = {
    // Darwin's RTLD_DEFAULT macro ((void *) -2) isn't imported into Swift.
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
    else { return nil }
    return unsafeBitCast(symbol, to: ResponsiblePID.self)
}()

fileprivate func parentPID(_ pid: pid_t) -> pid_t {
    var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    var info = kinfo_proc()
    var size = MemoryLayout.size(ofValue: info)
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return 0 }
    return info.kp_eproc.e_ppid
}

fileprivate func isSystemProcess(_ pid: pid_t) -> Bool {
    var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
    guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return true }
    let path = String(cString: buffer)
    return ["/System/", "/usr/libexec/", "/usr/sbin/", "/Library/Apple/"].contains { path.hasPrefix($0) }
}

fileprivate func processName(_ pid: pid_t) -> String {
    var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return "Process \(pid)" }
    return String(cString: buffer)
}

fileprivate let systemObject = AudioObjectID(kAudioObjectSystemObject)

fileprivate func processAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                               mElement: kAudioObjectPropertyElementMain)
}

fileprivate func processObjectIDs() -> [AudioObjectID]? {
    var address = processAddress(kAudioHardwarePropertyProcessObjectList)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(systemObject, &address, 0, nil, &size) == noErr else { return nil }
    guard size > 0 else { return [] }
    let stride = MemoryLayout<AudioObjectID>.stride
    guard Int(size).isMultiple(of: stride) else { return nil }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / stride)
    let result = ids.withUnsafeMutableBytes {
        AudioObjectGetPropertyData(systemObject, &address, 0, nil, &size, $0.baseAddress!)
    }
    guard result == noErr else { return nil }
    return Array(ids.prefix(Int(size) / stride))
}

fileprivate func readProperty<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector, initial: T) -> T {
    var address = processAddress(selector)
    var value = initial
    var size = UInt32(MemoryLayout<T>.size)
    let result = withUnsafeMutablePointer(to: &value) {
        AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0)
    }
    return result == noErr && size == MemoryLayout<T>.size ? value : initial
}

fileprivate func processBundleID(_ id: AudioObjectID) -> String? {
    guard let string = readProperty(id, kAudioProcessPropertyBundleID,
                                    initial: Optional<Unmanaged<CFString>>.none) else { return nil }
    let bundle = string.takeRetainedValue() as String
    return bundle.isEmpty ? nil : bundle
}
