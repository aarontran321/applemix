import AppKit
import SwiftUI

@main
enum Main {
    static func main() {
        if CommandLine.arguments.contains(NowPlayingProbe.flag) { NowPlayingProbe.run() }
        AppleMixApp.main()
    }
}

/// Menu bar-only app (LSUIElement): a speaker icon in the menu bar that opens the per-app mixer.
struct AppleMixApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            MixerView(store: delegate.store)
        } label: {
            Image(systemName: delegate.store.menuBarSymbol)
                .accessibilityLabel("AppleMix volume mixer")
        }
        .menuBarExtraStyle(.window)
    }
}

/// Owns the store so it exists from launch (not from first menu open) and is torn down on quit,
/// which destroys every process tap and restores each app's normal output immediately.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let store = MixerStore()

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

    func applicationWillTerminate(_ notification: Notification) {
        store.shutdown()
    }
}
