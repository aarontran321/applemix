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

    init() {
        listListener = listen(systemObject, kAudioHardwarePropertyProcessObjectList)
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            let token = NSWorkspace.shared.notificationCenter.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleRefresh() }
            }
            observers.append(token)
        }
        refresh()
    }

    func stop() {
        onChange = nil
        listListener = nil
        outputListeners.removeAll()
        let center = NSWorkspace.shared.notificationCenter
        observers.forEach { center.removeObserver($0) }
        observers.removeAll()
    }

    private func listen(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> AudioListener? {
        AudioListener(id, selector) { [weak self] in self?.scheduleRefresh() }
    }

    private func scheduleRefresh() {
        guard !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.observers.isEmpty else { return }
            self.refreshPending = false
            self.refresh()
        }
    }

    private func refresh() {
        // A failed list read during a process change shouldn't tear down every active tap.
        guard let ids = processObjectIDs() else { return }
        let current = Set(ids)
        outputListeners = outputListeners.filter { current.contains($0.key) }
        let regular = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        var grouped: [String: AudioApp] = [:]

        for id in ids.sorted() {
            let pid = readProperty(id, kAudioProcessPropertyPID, initial: pid_t(0))
            guard pid > 0, pid != getpid() else { continue }
            if outputListeners[id] == nil {
                let listeners = [
                    listen(id, kAudioProcessPropertyIsRunningOutput),
                    listen(id, kAudioProcessPropertyIsRunning),
                ].compactMap { $0 }
                if !listeners.isEmpty { outputListeners[id] = listeners }
            }
            let running = readProperty(id, kAudioProcessPropertyIsRunningOutput, initial: UInt32(0))
            let playing = running == 1
            let bundleID = processBundleID(id)
            // Never list AppleMix itself (incl. another instance): its audio is other apps' re-played audio.
            if let bundleID, bundleID == Bundle.main.bundleIdentifier { continue }
            let owner = owningApp(pid: pid, bundleID: bundleID, regular: regular)
            // Ownerless processes are shown only while playing, and never macOS services
            // (e.g. avconferenced holding the mic for calls/Continuity): they aren't media.
            guard owner != nil || (playing && !isSystemProcess(pid)) else { continue }

            let ownerPID = owner?.processIdentifier ?? pid
            let ownerBundleID = owner == nil ? bundleID : owner?.bundleIdentifier
            let key = ownerBundleID ?? "pid:\(ownerPID)"
            var app = grouped[key] ?? AudioApp(
                id: key, name: owner?.localizedName ?? processName(ownerPID), pid: ownerPID,
                processObjectIDs: [], isPlaying: false
            )
            app.processObjectIDs.append(id)
            app.isPlaying = app.isPlaying || playing
            grouped[key] = app
        }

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
