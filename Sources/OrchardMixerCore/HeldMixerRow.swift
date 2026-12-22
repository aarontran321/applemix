import Foundation

/// A row the user paused or muted from the mixer stays long enough to resume,
/// then leaves so the list does not collect every app that went quiet.
public enum HeldMixerRow {
    /// Same grace as a leftover audio route: long enough to press play, short enough not to clutter.
    public static let idleTimeout: TimeInterval = 30

    /// Show a silent row when it is pinned, held after a mixer pause or mute, or the list is not playing-only.
    public static func keepSilent(pinned: Bool, held: Bool, showOnlyPlaying: Bool, ignored: Bool) -> Bool {
        if ignored { return false }
        if pinned || held { return true }
        return !showOnlyPlaying
    }

    /// Drop a held row when the app has quit, or when it has stayed silent for the idle timeout.
    public static func shouldDrop(running: Bool, playing: Bool, idleFor: TimeInterval) -> Bool {
        if !running { return true }
        if playing { return false }
        return idleFor >= idleTimeout
    }
}
