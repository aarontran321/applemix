import OrchardMixerCore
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
