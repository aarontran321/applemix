import AppKit
import CoreAudio
import Darwin

struct AudioApp: Identifiable, Equatable {
    let id: String
    let name: String
    let pid: pid_t
    var processObjectIDs: [AudioObjectID]
    var isPlaying: Bool
}

@MainActor
final class AudioProcessMonitor {
    private(set) var apps: [AudioApp] = []

    /// System audio services → the user-facing apps they play for. FaceTime and Phone calls
    /// (including Continuity calls) are played by avconferenced, never by the app itself.
    private static let serviceOwners: [String: [String]] = [
        "com.apple.avconferenced": ["com.apple.FaceTime", "com.apple.mobilephone"],
    ]
    var onChange: (() -> Void)?

    private var listListener: AudioListener?
    /// IsRunningOutput is the playing flag, but it does not notify for every client.
    /// IsRunning does, and the output flag has already flipped when that callback runs.
    private var outputListeners: [AudioObjectID: [AudioListener]] = [:]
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
        listListener = nil
        outputListeners.removeAll()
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
        } else {
            removeWorkspaceObservers()
        }
    }

    private func installWorkspaceObservers() {
        guard observers.isEmpty else { return }
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            let token = NSWorkspace.shared.notificationCenter.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleRefresh() }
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
            guard !apps.isEmpty else { return }
            apps = []
            onChange?()
            return
        }
        // A failed list read during a process change shouldn't tear down every active tap.
        guard let ids = processObjectIDs() else { return }
        let current = Set(ids)
        outputListeners = outputListeners.filter { current.contains($0.key) }
        var regularCache: [NSRunningApplication]?
        func regularApps() -> [NSRunningApplication] {
            if regularCache == nil {
                regularCache = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
            }
            return regularCache ?? []
        }
        var grouped: [String: AudioApp] = [:]
        var keptListeners = Set<AudioObjectID>()

        for id in ids.sorted() {
            let pid = readProperty(id, kAudioProcessPropertyPID, initial: pid_t(0))
            guard pid > 0, pid != getpid() else { continue }
            let bundleID = processBundleID(id)
            // Never list AppleMix itself (incl. another instance): its audio is other apps' re-played audio.
            if let bundleID, bundleID == Bundle.main.bundleIdentifier { continue }
            if !menuOpen && !mayBelongToWatch(bundleID, pid: pid) { continue }
            let running = readProperty(id, kAudioProcessPropertyIsRunningOutput, initial: UInt32(0))
            let playing = running == 1
            let owner = owningApp(pid: pid, bundleID: bundleID, regular: regularApps())
            // Ownerless processes are shown only while playing, and never macOS services
            // (e.g. avconferenced holding the mic for calls/Continuity): they aren't media.
            guard owner != nil || (playing && !isSystemProcess(pid)) else { continue }

            let ownerPID = owner?.processIdentifier ?? pid
            let ownerBundleID = owner == nil ? bundleID : owner?.bundleIdentifier
            let key = ownerBundleID ?? "pid:\(ownerPID)"
            // Closed menu: a 100% app is not listed and gets no running listener, so its
            // playback does not wake us and cannot keep a tap.
            if !menuOpen && !idleWatch.contains(key) { continue }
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

        outputListeners = outputListeners.filter { keptListeners.contains($0.key) }
        let updated = grouped.values.sorted { $0.id < $1.id }
        guard updated != apps else { return }
        apps = updated
        onChange?()
    }

    private func owningApp(pid: pid_t, bundleID: String?, regular: [NSRunningApplication]) -> NSRunningApplication? {
        // Some apps play through a shared system service rather than their own process.
        if let bundleID, let apps = Self.serviceOwners[bundleID] {
            let candidates = regular.filter { apps.contains($0.bundleIdentifier ?? "") }
            return candidates.first(where: \.isActive) ?? candidates.first
        }
        if let responsible = responsiblePID?(pid),
           let app = regular.first(where: { $0.processIdentifier == responsible }) {
            return app
        }
        var candidate = pid
        var visited = Set<pid_t>()
        while candidate > 1, visited.insert(candidate).inserted {
            if let app = regular.first(where: { $0.processIdentifier == candidate }) { return app }
            candidate = parentPID(candidate)
        }
        guard let bundleID else { return nil }
        // Prefer the most specific ID if the user has related apps running.
        return regular.filter {
            guard let prefix = $0.bundleIdentifier else { return false }
            return bundleID == prefix || bundleID.hasPrefix(prefix + ".")
        }.max { ($0.bundleIdentifier?.count ?? 0) < ($1.bundleIdentifier?.count ?? 0) }
    }
}

fileprivate typealias ResponsiblePID = @convention(c) (pid_t) -> pid_t
fileprivate let responsiblePID: ResponsiblePID? = {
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
