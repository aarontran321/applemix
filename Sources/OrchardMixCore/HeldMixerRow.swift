import Foundation

/// A row that stops playing, or that the user paused or muted from the mixer, stays long enough to resume,
/// then leaves so the list does not collect every app that went quiet.
public enum HeldMixerRow {
    /// Long enough to come back to a paused video, short enough not to clutter. The row's × is quicker.
    public static let idleTimeout: TimeInterval = 5 * 60

    /// A row that stopped by itself stays too, unless it was only a short sound such as a notification.
    public static let shortSound: TimeInterval = 5

    public static func holdsAfterStop(isMedia: Bool, playedFor: TimeInterval) -> Bool {
        isMedia || playedFor >= shortSound
    }

    /// Browsers keep their audio running for a while after a pause. A row removed during that time stays
    /// hidden this long; if there is still sound after it, the app is really playing.
    public static let lingerLimit: TimeInterval = 15

    /// Apps that exist to play music. Their row is a remote, so it stays while the app is open.
    public static let musicPlayers: Set<String> = ["com.spotify.client", "com.apple.Music"]

    /// `dismissedPID` is the process the user last removed the row of, so a relaunch shows it again.
    public static func keepsPlayer(_ bundleID: String, pid: Int32, dismissedPID: Int32?) -> Bool {
        musicPlayers.contains(bundleID) && pid > 0 && pid != dismissedPID
    }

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
