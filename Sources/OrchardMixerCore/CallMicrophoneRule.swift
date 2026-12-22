import Foundation

/// A Bluetooth headset can't play full-quality stereo while its microphone is on. macOS drops it to a
/// low-rate call profile, and every app playing there drops with it. Recording from the Mac's own
/// microphone leaves the headphones on the full-quality profile.
public enum CallMicrophoneRule {
    public enum Action: Equatable {
        case none
        /// Make the Mac's microphone the default input.
        case useBuiltIn
        /// Give the default input back to the Bluetooth microphone it was taken from.
        case restore
    }

    /// - Parameters:
    ///   - lidClosed: the built-in microphone is off while the lid is closed.
    ///   - tookOver: OrchardMixer switched the input earlier and that Bluetooth microphone is still connected.
    public static func action(enabled: Bool, currentIsBluetooth: Bool, currentIsBuiltIn: Bool,
                              hasBuiltIn: Bool, lidClosed: Bool, tookOver: Bool) -> Action {
        if enabled, !lidClosed {
            return currentIsBluetooth && hasBuiltIn ? .useBuiltIn : .none
        }
        // Only undo our own switch. If the user has since picked another input, leave it.
        return currentIsBuiltIn && tookOver ? .restore : .none
    }

    /// Switching to headphones moves the output, then the microphone, and a call restarts its audio for
    /// each. Changing the microphone again in the middle of that deadlocked FaceTime and ended the call.
    /// Longer than `MixRoute.callSettle`, so the call's route is moved first.
    public static let settle: TimeInterval = 2.5

    /// How much longer to wait before touching the microphone.
    public static func settleDelay(sinceChange: TimeInterval) -> TimeInterval {
        min(settle, max(0, settle - sinceChange))
    }

    /// Music profiles run at 44.1 kHz or more; call profiles at 8 to 32 kHz.
    public static func isCallQuality(sampleRate: Double) -> Bool {
        sampleRate > 0 && sampleRate < 44_100
    }
}
