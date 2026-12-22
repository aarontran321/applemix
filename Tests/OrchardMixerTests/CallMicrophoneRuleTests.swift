import OrchardMixerCore
import Testing

private func action(enabled: Bool = true, bluetooth: Bool = false, builtIn: Bool = false,
                    hasBuiltIn: Bool = true, lidClosed: Bool = false, tookOver: Bool = false) -> CallMicrophoneRule.Action {
    CallMicrophoneRule.action(enabled: enabled, currentIsBluetooth: bluetooth, currentIsBuiltIn: builtIn,
                              hasBuiltIn: hasBuiltIn, lidClosed: lidClosed, tookOver: tookOver)
}

@Test func bluetoothMicrophoneIsReplacedOnlyWhenTurnedOn() {
    #expect(action(bluetooth: true) == .useBuiltIn)
    #expect(action(enabled: false, bluetooth: true) == .none)
    // A USB microphone is the user's choice and doesn't lower the headphones.
    #expect(action() == .none)
    #expect(action(bluetooth: true, hasBuiltIn: false) == .none)
}

@Test func closedLidNeverLeavesACallOnADeadMicrophone() {
    #expect(action(bluetooth: true, lidClosed: true) == .none)
    #expect(action(builtIn: true, lidClosed: true, tookOver: true) == .restore)
}

@Test func turningOffRestoresOnlyOurOwnSwitch() {
    #expect(action(enabled: false, builtIn: true, tookOver: true) == .restore)
    #expect(action(enabled: false, builtIn: true) == .none)
    #expect(action(enabled: false, tookOver: true) == .none)
    #expect(action(builtIn: true, tookOver: true) == .none)
}

@Test func callProfilesReadAsCallQuality() {
    #expect(CallMicrophoneRule.isCallQuality(sampleRate: 16_000))
    #expect(CallMicrophoneRule.isCallQuality(sampleRate: 24_000))
    #expect(!CallMicrophoneRule.isCallQuality(sampleRate: 44_100))
    #expect(!CallMicrophoneRule.isCallQuality(sampleRate: 48_000))
    #expect(!CallMicrophoneRule.isCallQuality(sampleRate: 0))
}

@Test func onlyARecentlyHeldRouteIsRetriedAfterADeviceChange() {
    #expect(MixRoute.retriesHeldRoute(heldFor: 2))
    #expect(!MixRoute.retriesHeldRoute(heldFor: 60))
}
