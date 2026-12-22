import AppKit

/// "System Audio Recording Only" (TCC kTCCServiceAudioCapture) status.
///
/// A process tap created without this permission is created successfully but delivers silence,
/// and with `.mutedWhenTapped` the tapped app would then go silent. So the engine only creates
/// taps once permission is confirmed. There is no public API for this; like Apple's sample-adjacent
/// tools we resolve the TCC SPI at runtime and fall back to `.unknown` (proceed) if it's missing.
enum AudioPermission {
    enum Status { case authorized, denied, undetermined, unavailable }

    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias Request = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void
    private static let service = "kTCCServiceAudioCapture" as CFString
    private static let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)

    private static let preflight: Preflight? = tcc.flatMap { dlsym($0, "TCCAccessPreflight") }
        .map { unsafeBitCast($0, to: Preflight.self) }
    private static let request: Request? = tcc.flatMap { dlsym($0, "TCCAccessRequest") }
        .map { unsafeBitCast($0, to: Request.self) }

    static var status: Status {
        guard let preflight else { return .unavailable }
        switch preflight(service, nil) {
        case 0: return .authorized
        case 1: return .denied
        default: return .undetermined
        }
    }

    /// Shows the system prompt (once); completion runs on the main queue.
    @MainActor static func request(_ completion: @escaping @MainActor (Bool) -> Void) {
        guard let request else {
            completion(true)
            return
        }
        request(service, nil) { granted in
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(granted) } }
        }
    }

    /// Starts a fresh instance of the app and quits this one.
    @MainActor static func relaunch() {
        // Never loop: at most one relaunch per minute.
        let key = "lastPermissionRelaunch"
        let last = UserDefaults.standard.double(forKey: key)
        let now = Date().timeIntervalSince1970
        guard now - last > 60 else { return }
        UserDefaults.standard.set(now, forKey: key)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, _ in
            DispatchQueue.main.async {
                QuitConfirmation.skip = true
                NSApp.terminate(nil)
            }
        }
    }
}
