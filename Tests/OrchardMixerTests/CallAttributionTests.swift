import OrchardMixerCore
import Testing

@Test func phoneKeepsTheCallWhenItIsTheOnlyCallApp() {
    #expect(CallAttribution.owner(
        running: [CallAttribution.phone],
        active: nil,
        lastActive: nil,
        held: nil
    ) == CallAttribution.phone)
}

@Test func faceTimeKeepsTheCallWhenItIsTheOnlyCallApp() {
    #expect(CallAttribution.owner(
        running: [CallAttribution.faceTime],
        active: nil,
        lastActive: nil,
        held: nil
    ) == CallAttribution.faceTime)
}

@Test func liveCallDoesNotMoveWhenTheOtherAppBecomesFrontmost() {
    #expect(CallAttribution.owner(
        running: [CallAttribution.faceTime, CallAttribution.phone],
        active: CallAttribution.phone,
        lastActive: CallAttribution.faceTime,
        held: CallAttribution.faceTime
    ) == CallAttribution.faceTime)
    #expect(CallAttribution.owner(
        running: [CallAttribution.faceTime, CallAttribution.phone],
        active: CallAttribution.faceTime,
        lastActive: CallAttribution.phone,
        held: CallAttribution.phone
    ) == CallAttribution.phone)
}

@Test func phoneCallIsNotPinnedToFaceTimeWhenBothAreOpen() {
    #expect(CallAttribution.owner(
        running: [CallAttribution.faceTime, CallAttribution.phone],
        active: CallAttribution.phone,
        lastActive: nil,
        held: nil
    ) == CallAttribution.phone)
    #expect(CallAttribution.owner(
        running: [CallAttribution.faceTime, CallAttribution.phone],
        active: nil,
        lastActive: CallAttribution.phone,
        held: nil
    ) == CallAttribution.phone)
}

@Test func bothOpenAndNeitherFrontmostKeepsAStableOwner() {
    #expect(CallAttribution.owner(
        running: [CallAttribution.phone, CallAttribution.faceTime],
        active: nil,
        lastActive: nil,
        held: nil
    ) == CallAttribution.faceTime)
}

@Test func teamsAndZoomHelpersBelongToTheirOwnApp() {
    let running = ["com.microsoft.teams2", "us.zoom.xos", "com.apple.FaceTime"]
    #expect(CallAttribution.appBundleID(forProcess: "com.microsoft.teams2.helper", runningAppIDs: running) == "com.microsoft.teams2")
    #expect(CallAttribution.appBundleID(forProcess: "com.microsoft.teams2.modulehost", runningAppIDs: running) == "com.microsoft.teams2")
    #expect(CallAttribution.appBundleID(forProcess: "us.zoom.xos.helper", runningAppIDs: running) == "us.zoom.xos")
    #expect(CallAttribution.appBundleID(forProcess: "com.apple.FaceTime", runningAppIDs: running) == "com.apple.FaceTime")
    #expect(CallAttribution.appBundleID(forProcess: "com.apple.mobilephone", runningAppIDs: running + [CallAttribution.phone]) == CallAttribution.phone)
}

@Test func callServicesAreNotFaceTimeOnly() {
    #expect(CallAttribution.serviceOwners["com.apple.avconferenced"] == [CallAttribution.faceTime, CallAttribution.phone])
    #expect(CallAttribution.isCallService("com.apple.avconferenced"))
    #expect(CallAttribution.isCallApp(CallAttribution.phone))
}
