import AppKit

/// Menu bar-only app (LSUIElement): a speaker icon in the menu bar that opens the per-app mixer.
@main
enum Main {
    static func main() {
        if CommandLine.arguments.contains(NowPlayingProbe.flag) { NowPlayingProbe.run() }
        MainActor.assumeIsolated {
            let app = NSApplication.shared
            let delegate = AppDelegate()
            app.delegate = delegate
            // The app holds its delegate weakly.
            withExtendedLifetime(delegate) { app.run() }
        }
    }
}

/// Owns the store so it exists from launch (not from first menu open) and is torn down on quit,
/// which destroys every process tap and restores each app's normal output immediately.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let store = MixerStore()
    private var panel: MixerPanelController?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Single instance: a second launch exits, after giving a quitting instance (e.g. our own
        // relaunch after a permission grant) up to two seconds to go away.
        let me = Bundle.main.bundleIdentifier ?? "dev.applemix.AppleMix"
        func others() -> Int {
            NSRunningApplication.runningApplications(withBundleIdentifier: me)
                .filter { $0 != .current && !$0.isTerminated }.count
        }
        for _ in 0..<20 where others() > 0 { Thread.sleep(forTimeInterval: 0.1) }
        if others() > 0 { exit(0) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        panel = MixerPanelController(store: store)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if QuitConfirmation.skip || QuitConfirmation.systemIsEndingSession { return .terminateNow }
        return QuitConfirmation.confirm() ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.shutdown()
    }
}

/// Shared quit prompt for the settings item and Command-Q. Cancel is the default.
enum QuitConfirmation {
    static var skip = false
    private static var prompting = false

    /// Logout, restart and shutdown also ask apps to quit. A prompt then would hold them up.
    /// Those requests carry a reason; Command-Q and the settings item don't.
    @MainActor static var systemIsEndingSession: Bool {
        let reason = AEKeyword(kAEQuitReason)
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return false }
        return event.attributeDescriptor(forKeyword: reason) != nil || event.paramDescriptor(forKeyword: reason) != nil
    }

    @MainActor static func confirm() -> Bool {
        if prompting { return false }
        prompting = true
        defer { prompting = false }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Quit OrchardMixer?"
        alert.informativeText = "App volumes go back to normal."
        alert.alertStyle = .warning
        let cancel = alert.addButton(withTitle: "Cancel")
        cancel.keyEquivalent = "\r"
        let quit = alert.addButton(withTitle: "Quit")
        quit.keyEquivalent = ""
        quit.hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
}
