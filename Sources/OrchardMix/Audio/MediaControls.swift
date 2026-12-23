import AppKit
import Observation

enum MediaCommand {
    case togglePlayPause, next, previous
}

/// Previous / play-pause / next for app rows.
///
/// - The system now-playing app (browsers, Podcasts, Spotify, …) is driven through MediaRemote, which
///   only ever targets that one app: commands addressed to another bundle still reach it.
/// - Spotify and Music also take Apple Events, so they work when another app is now-playing. The
///   Automation prompt appears on the first such click, never before.
///
/// MediaRemote only lets unentitled processes read the now-playing app once per process (the value
/// never updates afterwards), so each read runs a fresh copy of this binary with `--now-playing`.
/// Reads happen on menu open and after a command, never on a timer.
@Observable @MainActor
final class MediaControls {
    private struct Owner: Equatable {
        let bundleID: String?
        let pid: pid_t
    }

    private struct Optimistic {
        let playing: Bool
        let wasActive: Bool
        let date: Date
    }

    private struct Scripted {
        let playing: Bool
        let pid: pid_t
    }

    private struct ScriptCodes {
        let suite: String
        let playPause: String
        let next: String
        let previous: String
        let notification: String
    }

    private static let scriptable: [String: ScriptCodes] = [
        "com.spotify.client": ScriptCodes(suite: "spfy", playPause: "PlPs", next: "Next", previous: "Prev",
                                          notification: "com.spotify.client.PlaybackStateChanged"),
        "com.apple.Music": ScriptCodes(suite: "hook", playPause: "PlPs", next: "Next", previous: "Back",
                                       notification: "com.apple.Music.playerInfo"),
    ]

    /// A music player started playing. Arrives even while the mixer is closed.
    @ObservationIgnored var onPlayerStarted: ((String) -> Void)?
    private var nowPlaying: Owner?
    private var scripted: [String: Scripted] = [:]
    private var optimistic: [String: Optimistic] = [:]
    private var denied: Set<String> = []
    @ObservationIgnored private var reading = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var followUps: [DispatchWorkItem] = []

    init() {
        let center = DistributedNotificationCenter.default()
        for (bundleID, codes) in Self.scriptable {
            let token = center.addObserver(forName: Notification.Name(codes.notification), object: nil,
                                           queue: .main) { [weak self] note in
                let state = note.userInfo?["Player State"] as? String
                MainActor.assumeIsolated { self?.scriptedStateChanged(bundleID, playing: state == "Playing") }
            }
            observers.append(token)
        }
    }

    func supports(_ app: AudioApp) -> Bool {
        guard app.pid > 0 else { return false }
        return isNowPlaying(app) || Self.scriptable[app.id] != nil && !denied.contains(app.id)
    }

    func isPlaying(_ app: AudioApp) -> Bool {
        if let guess = optimistic[app.id], guess.wasActive == app.isActive, guess.date.timeIntervalSinceNow > -15 {
            return guess.playing
        }
        if let state = scripted[app.id], state.pid == app.pid { return state.playing }
        return app.isActive
    }

    func send(_ command: MediaCommand, to app: AudioApp) {
        if command == .togglePlayPause {
            optimistic[app.id] = Optimistic(playing: !isPlaying(app), wasActive: app.isActive, date: Date())
        }
        if isNowPlaying(app) {
            MediaRemote.send(command)
        } else if let codes = Self.scriptable[app.id] {
            sendAppleEvent(command, codes: codes, to: app.id)
        }
        refreshAfterPlaybackChange()
    }

    /// Browsers register as now-playing up to a few seconds after their audio starts.
    func refreshAfterPlaybackChange() {
        cancelFollowUps()
        followUps = [1.0, 4.0].map { delay in
            let work = DispatchWorkItem { [weak self] in self?.refresh() }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            return work
        }
    }

    /// One more read shortly after the mixer opens, only if `needed` still says so by then.
    func refreshLater(needed: @escaping @MainActor () -> Bool) {
        cancelFollowUps()
        let work = DispatchWorkItem { [weak self] in
            if needed() { self?.refresh() }
        }
        followUps = [work]
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    /// Each read starts a process, so none should run for a mixer that has closed.
    func cancelFollowUps() {
        followUps.forEach { $0.cancel() }
        followUps.removeAll()
    }

    /// Re-reads the now-playing app with one short-lived child process; call on menu open.
    func refresh() {
        guard !reading, let executable = Bundle.main.executableURL else { return }
        reading = true
        let process = Process()
        let pipe = Pipe()
        process.executableURL = executable
        process.arguments = [NowPlayingProbe.flag]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] _ in
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let owner = Self.parse(output)
            DispatchQueue.main.async {
                guard let self else { return }
                self.reading = false
                if self.nowPlaying != owner { self.nowPlaying = owner }
            }
        }
        do {
            try process.run()
        } catch {
            reading = false
        }
    }

    private func isNowPlaying(_ app: AudioApp) -> Bool {
        guard let nowPlaying else { return false }
        return nowPlaying.pid == app.pid || nowPlaying.bundleID == app.id
    }

    private func scriptedStateChanged(_ bundleID: String, playing: Bool) {
        let pid = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.processIdentifier ?? 0
        scripted[bundleID] = Scripted(playing: playing, pid: pid)
        optimistic[bundleID] = nil
        if playing { onPlayerStarted?(bundleID) }
    }

    private func sendAppleEvent(_ command: MediaCommand, codes: ScriptCodes, to bundleID: String) {
        let eventID = switch command {
        case .togglePlayPause: codes.playPause
        case .next: codes.next
        case .previous: codes.previous
        }
        let suite = codes.suite
        // Blocks until the user answers the first-use Automation prompt, so never on the main thread.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let event = NSAppleEventDescriptor(
                eventClass: fourCharCode(suite), eventID: fourCharCode(eventID),
                targetDescriptor: NSAppleEventDescriptor(bundleIdentifier: bundleID),
                returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID)
            )
            do {
                _ = try event.sendEvent(options: [.waitForReply], timeout: 60)
            } catch let error as NSError where error.code == Int(errAEEventNotPermitted) {
                DispatchQueue.main.async {
                    self?.denied.insert(bundleID)
                    self?.optimistic[bundleID] = nil
                }
            } catch {
                DispatchQueue.main.async { self?.optimistic[bundleID] = nil }
            }
        }
    }

    nonisolated private static func parse(_ output: String) -> Owner? {
        let parts = output.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ", maxSplits: 1)
        guard let first = parts.first, let pid = pid_t(first), pid > 0 else { return nil }
        return Owner(bundleID: parts.count > 1 ? String(parts[1]) : nil, pid: pid)
    }
}

/// Runs in the `--now-playing` child: prints "<owner pid> <owner bundle ID>" and exits.
enum NowPlayingProbe {
    static let flag = "--now-playing"

    static func run() -> Never {
        let pathSelector = Selector(("localNowPlayingPlayerPath"))
        guard Bundle(path: MediaRemote.path)?.load() == true,
              let request = NSClassFromString("MRNowPlayingRequest") as? NSObject.Type,
              request.responds(to: pathSelector),
              let path = request.perform(pathSelector)?.takeUnretainedValue() as? NSObject,
              path.responds(to: Selector(("client"))),
              let client = path.value(forKey: "client") as? NSObject,
              client.responds(to: Selector(("processIdentifier"))),
              let clientPID = (client.value(forKey: "processIdentifier") as? NSNumber)?.int32Value, clientPID > 0
        else { exit(0) }
        // Web content plays from helper processes (e.g. com.apple.WebKit.GPU for Safari).
        let owner = responsiblePID?(clientPID) ?? clientPID
        let bundleID = NSRunningApplication(processIdentifier: owner)?.bundleIdentifier
            ?? (client.responds(to: Selector(("bundleIdentifier"))) ? client.value(forKey: "bundleIdentifier") as? String : nil)
        print("\(owner) \(bundleID ?? "")")
        exit(0)
    }
}

private enum MediaRemote {
    static let path = "/System/Library/PrivateFrameworks/MediaRemote.framework"

    private typealias SendCommand = @convention(c) (UInt32, CFDictionary?) -> Bool
    private static let sendCommand: SendCommand? = {
        guard let handle = dlopen(path + "/MediaRemote", RTLD_LAZY),
              let symbol = dlsym(handle, "MRMediaRemoteSendCommand") else { return nil }
        return unsafeBitCast(symbol, to: SendCommand.self)
    }()

    static func send(_ command: MediaCommand) {
        let code: UInt32 = switch command {
        case .togglePlayPause: 2
        case .next: 4
        case .previous: 5
        }
        _ = sendCommand?(code, nil)
    }
}

private func fourCharCode(_ string: String) -> FourCharCode {
    string.utf8.reduce(0) { $0 << 8 | FourCharCode($1) }
}
