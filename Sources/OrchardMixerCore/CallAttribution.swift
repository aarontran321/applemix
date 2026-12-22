import Foundation

/// FaceTime and Phone share system call audio. Each keeps its own mixer row.
/// Zoom, Teams, and other call apps play from their own processes and helpers.
public enum CallAttribution {
    public static let faceTime = "com.apple.FaceTime"
    public static let phone = "com.apple.mobilephone"
    public static let callApps: Set<String> = [faceTime, phone]

    /// System processes that play call audio for a user-facing app.
    public static let serviceOwners: [String: [String]] = [
        "com.apple.avconferenced": [faceTime, phone],
        "com.apple.TelephonyUtilities": [phone, faceTime],
    ]

    public static func isCallApp(_ bundleID: String) -> Bool {
        callApps.contains(bundleID)
    }

    public static func isCallService(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return serviceOwners[bundleID] != nil
    }

    /// Pick the call app that should own the shared service.
    /// A live call keeps its owner while that app is still running, so focusing
    /// the other call app does not move the row or the saved volume.
    public static func owner(
        running: [String],
        active: String?,
        lastActive: String?,
        held: String?
    ) -> String? {
        let live = running.filter { callApps.contains($0) }
        guard !live.isEmpty else { return nil }
        if let held, live.contains(held) { return held }
        if let active, live.contains(active) { return active }
        if let lastActive, live.contains(lastActive) { return lastActive }
        if live.count == 1 { return live[0] }
        // Both are open and neither is frontmost. The other call app still
        // keeps its own row; this only chooses which row owns the live audio.
        return callAppsOrder.first { live.contains($0) }
    }

    /// Stable FaceTime-then-Phone order when both are open and neither owns the call yet.
    private static let callAppsOrder = [faceTime, phone]

    /// Helpers such as `com.microsoft.teams2.helper` belong to the running app
    /// whose bundle ID is the longest matching prefix.
    public static func appBundleID(forProcess bundleID: String, runningAppIDs: [String]) -> String? {
        runningAppIDs
            .filter { bundleID == $0 || bundleID.hasPrefix($0 + ".") }
            .max { $0.count < $1.count }
    }
}
