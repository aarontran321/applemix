/// Chromium browsers and Electron apps open no audio stream for a video that starts muted, so Core
/// Audio cannot tell they are playing. They do hold a display-sleep lock for as long as it plays.
public enum MutedMedia {
    /// Chromium's and Firefox's names for the lock held by a playing video. Matched exactly, because
    /// presentations, calls and keep-awake tools hold the same type of lock with no media playing.
    private static let videoLocks: Set<String> = ["Video Wake Lock", "video-playing"]
    private static let displayLocks: Set<String> = ["NoDisplaySleepAssertion", "PreventUserIdleDisplaySleep"]

    public static func isVideoLock(type: String?, name: String?) -> Bool {
        guard let type, let name else { return false }
        return displayLocks.contains(type) && videoLocks.contains(name)
    }
}
