import Foundation
import IOKit.pwr_mgt
import OrchardMixCore
import notify

/// Processes holding a playing-video lock, read from the system's public list of sleep locks (what
/// `pmset -g assertions` prints). Needs no permission. Exists only while the mixer is open.
@MainActor
final class VideoLocks {
    private(set) var pids: Set<pid_t>
    private let onChange: () -> Void
    private var token = NOTIFY_TOKEN_INVALID
    private var readPending = false
    /// Unrelated locks come and go in bursts, so a burst costs one read.
    private static let settle: TimeInterval = 0.2

    private static let changed = "com.apple.system.powermanagement.assertions.anychange"
    private typealias Notify = @convention(c) (UnsafePointer<CChar>, Int32) -> Int32
    /// The change notification is only posted for clients that ask. Without this SPI the list is
    /// still read each time the mixer opens or an audio process changes.
    private static let requestNotify: Notify? = {
        // Darwin's RTLD_DEFAULT macro ((void *) -2) isn't imported into Swift.
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "IOPMAssertionNotify") else { return nil }
        return unsafeBitCast(symbol, to: Notify.self)
    }()
    private static let register: Int32 = 1
    private static let deregister: Int32 = 2

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
        pids = Self.read()
        guard let requestNotify = Self.requestNotify else { return }
        let status = notify_register_dispatch(Self.changed, &token, .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.readSoon() }
        }
        guard status == NOTIFY_STATUS_OK else {
            token = NOTIFY_TOKEN_INVALID
            return
        }
        _ = requestNotify(Self.changed, Self.register)
    }

    func stop() {
        guard token != NOTIFY_TOKEN_INVALID else { return }
        _ = Self.requestNotify?(Self.changed, Self.deregister)
        notify_cancel(token)
        token = NOTIFY_TOKEN_INVALID
    }

    func update() {
        pids = Self.read()
    }

    private func readSoon() {
        guard !readPending else { return }
        readPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settle) { [weak self] in
            guard let self else { return }
            self.readPending = false
            guard self.token != NOTIFY_TOKEN_INVALID, Self.read() != self.pids else { return }
            self.onChange()
        }
    }

    private static func read() -> Set<pid_t> {
        var unmanaged: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&unmanaged) == kIOReturnSuccess,
              let locks = unmanaged?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
        return Set(locks.compactMap { pid, held in
            held.contains {
                MutedMedia.isVideoLock(type: $0[kIOPMAssertionTypeKey] as? String,
                                       name: $0[kIOPMAssertionNameKey] as? String)
            } ? pid.int32Value : nil
        })
    }
}
