import OrchardMixerCore
import Testing

@Test func microphoneWaitsForDevicesToSettle() {
    // The switch that ended a FaceTime call came 94 ms after the headphones took the input.
    #expect(CallMicrophoneRule.settleDelay(sinceChange: 0.094) > 2.4)
    #expect(CallMicrophoneRule.settleDelay(sinceChange: 2.5) == 0)
    #expect(CallMicrophoneRule.settleDelay(sinceChange: 60) == 0)
}

@Test func callRouteMovesBeforeTheMicrophone() {
    #expect(CallMicrophoneRule.settle > MixRoute.callSettle)
}

@Test func heldRouteIsNotRetriedOnEveryDragStep() {
    #expect(MixRoute.heldRetryDelay(heldFor: 0) == 2)
    #expect(MixRoute.heldRetryDelay(heldFor: 1.5) == 0.5)
    #expect(MixRoute.heldRetryDelay(heldFor: 5) == 0)
}
