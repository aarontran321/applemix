import Testing
@testable import OrchardMixCore

@Test func playingVideoLocksCountAsMedia() {
    #expect(MutedMedia.isVideoLock(type: "NoDisplaySleepAssertion", name: "Video Wake Lock"))
    #expect(MutedMedia.isVideoLock(type: "PreventUserIdleDisplaySleep", name: "video-playing"))
}

@Test func otherSleepLocksAreNotMedia() {
    #expect(!MutedMedia.isVideoLock(type: "NoIdleSleepAssertion", name: "Electron"))
    #expect(!MutedMedia.isVideoLock(type: "NoIdleSleepAssertion", name: "Video Wake Lock"))
    #expect(!MutedMedia.isVideoLock(type: "PreventUserIdleDisplaySleep", name: "caffeinate command-line tool"))
    #expect(!MutedMedia.isVideoLock(type: nil, name: nil))
}
