import OrchardMixCore
import Foundation
import Testing

@Test func mixerPauseOrMuteKeepsASilentRow() {
    #expect(HeldMixerRow.keepSilent(pinned: false, held: true, showOnlyPlaying: true, ignored: false))
    #expect(HeldMixerRow.keepSilent(pinned: true, held: false, showOnlyPlaying: true, ignored: false))
    #expect(HeldMixerRow.keepSilent(pinned: false, held: false, showOnlyPlaying: false, ignored: false))
}

@Test func appsThatStopOnTheirOwnDoNotStayWhenPlayingOnly() {
    #expect(!HeldMixerRow.keepSilent(pinned: false, held: false, showOnlyPlaying: true, ignored: false))
}

@Test func stoppedMediaStaysButShortSoundsDoNot() {
    #expect(HeldMixerRow.holdsAfterStop(isMedia: true, playedFor: 0))
    #expect(HeldMixerRow.holdsAfterStop(isMedia: false, playedFor: 60))
    #expect(!HeldMixerRow.holdsAfterStop(isMedia: false, playedFor: 1))
}

@Test func musicPlayersStayUntilDismissedOrQuit() {
    #expect(HeldMixerRow.keepsPlayer("com.spotify.client", pid: 10, dismissedPID: nil))
    #expect(!HeldMixerRow.keepsPlayer("com.spotify.client", pid: 10, dismissedPID: 10))
    // Reopened after the row was removed.
    #expect(HeldMixerRow.keepsPlayer("com.spotify.client", pid: 11, dismissedPID: 10))
    #expect(!HeldMixerRow.keepsPlayer("com.spotify.client", pid: 0, dismissedPID: nil))
    #expect(!HeldMixerRow.keepsPlayer("com.google.Chrome", pid: 10, dismissedPID: nil))
}

@Test func ignoreStillHidesAHeldRow() {
    #expect(!HeldMixerRow.keepSilent(pinned: false, held: true, showOnlyPlaying: true, ignored: true))
    #expect(!HeldMixerRow.keepSilent(pinned: true, held: true, showOnlyPlaying: false, ignored: true))
}

@Test func heldRowDropsAfterIdleOrQuit() {
    #expect(!HeldMixerRow.shouldDrop(running: true, playing: false, idleFor: 10))
    #expect(HeldMixerRow.shouldDrop(running: true, playing: false, idleFor: HeldMixerRow.idleTimeout))
    #expect(!HeldMixerRow.shouldDrop(running: true, playing: true, idleFor: 120))
    #expect(HeldMixerRow.shouldDrop(running: false, playing: false, idleFor: 0))
}
