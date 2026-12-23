import Accelerate
import OrchardMixCore
import Foundation
import Testing

@Test func defaultsAreFlat() {
    let eq = EQSettings()
    #expect(eq == .off)
    #expect(eq.isFlat)
    #expect(!eq.affectsAudio)
    #expect(eq.bands.count == 10)
}

@Test func flatStaysOnTheUnityPath() {
    let playing = true
    let silent = false
    let off = EQSettings.off
    let shaped = EQSettings(bands: [6, 0, 0, 0, 0, 0, 0, 0, 0, 0])

    #expect(MixRoute.plan(volume: 1, muted: false, boost: 1, deviceUID: nil, eq: off, playing: playing) == .unity)
    // A curve that changes sound keeps a playing app routed even at 100%.
    #expect(MixRoute.plan(volume: 1, muted: false, boost: 1, deviceUID: nil, eq: shaped, playing: playing) == .engaged)
    // A silent app is not tapped, even with that curve.
    #expect(MixRoute.plan(volume: 1, muted: false, boost: 1, deviceUID: nil, eq: shaped, playing: silent) == .unity)
    #expect(MixRoute.plan(volume: 1, muted: false, boost: 1, deviceUID: nil, eq: off, playing: silent) == .unity)
}

@Test func aLevelShownAs100IsNotRouted() {
    #expect(MixRoute.level(0.998) == 1)
    #expect(MixRoute.level(1.4) == 1)
    #expect(MixRoute.level(-1) == 0)
    // Shown as 99%.
    #expect(MixRoute.level(0.99) == 0.99)
}

@Test func silentSavedVolumeWaitsToStartATap() {
    #expect(MixRoute.defersNewTapUntilPlayback(playing: false, hasTap: false))
    #expect(!MixRoute.defersNewTapUntilPlayback(playing: true, hasTap: false))
    // A tap that already clocked stays up through a pause so resume is not a new start.
    #expect(!MixRoute.defersNewTapUntilPlayback(playing: false, hasTap: true))
    #expect(!MixRoute.routeNotApplied.contains("100%"))
}

@Test func frozenTapCallbacksCountAsAStall() {
    #expect(!MixRoute.tapStalled(started: false, previous: 0, current: 0))
    #expect(!MixRoute.tapStalled(started: true, previous: 4, current: 5))
    #expect(MixRoute.tapStalled(started: true, previous: 12, current: 12))
    #expect(!MixRoute.routeStalled.contains("100%"))
}

@Test func clockingTapThatWritesSilenceCountsAsAStall() {
    #expect(!MixRoute.tapSilent(started: false, previousCallbacks: 4, currentCallbacks: 5,
                                previousCopies: 4, currentCopies: 4))
    #expect(!MixRoute.tapSilent(started: true, previousCallbacks: 4, currentCallbacks: 5,
                                previousCopies: 4, currentCopies: 5))
    #expect(!MixRoute.tapSilent(started: true, previousCallbacks: 12, currentCallbacks: 12,
                                previousCopies: 12, currentCopies: 12))
    #expect(MixRoute.tapSilent(started: true, previousCallbacks: 12, currentCallbacks: 13,
                               previousCopies: 12, currentCopies: 12))
}

@Test func volumeAndDeviceStillEngageWithoutEQ() {
    let off = EQSettings.off
    #expect(MixRoute.plan(volume: 0.5, muted: false, boost: 1, deviceUID: nil, eq: off, playing: false) == .engaged)
    #expect(MixRoute.plan(volume: 1, muted: true, boost: 1, deviceUID: nil, eq: off, playing: false) == .engaged)
    #expect(MixRoute.plan(volume: 1, muted: false, boost: 2, deviceUID: nil, eq: off, playing: true) == .engaged)
    #expect(MixRoute.plan(volume: 1, muted: false, boost: 1, deviceUID: "speakers", eq: off, playing: true) == .engaged)
}

@Test func dustGainsCountAsFlat() {
    let dusty = EQSettings(bands: [0.04, -0.04, 0, 0, 0, 0, 0, 0, 0, 0])
    #expect(dusty.isFlat)
    #expect(!dusty.affectsAudio)
    let audible = EQSettings(bands: [0.5, 0, 0, 0, 0, 0, 0, 0, 0, 0])
    #expect(!audible.isFlat)
    #expect(audible.affectsAudio)
}

@Test func bandsMoveInWholeDecibels() {
    #expect(EQSettings.snapped(0.4) == 0)
    #expect(EQSettings.snapped(-0.4) == 0)
    #expect(EQSettings.snapped(-2.6) == -3)
    #expect(EQSettings.snapped(40) == 12)
    #expect(EQSettings.snapped(.nan) == 0)
}

@Test func decodeClampsAndDefaultsOff() throws {
    let roundTrip = EQSettings(bands: [1, 2, 3, 4, 5, 6, 7, 8, 9, 10])
    let data = try JSONEncoder().encode(roundTrip)
    let decoded = try JSONDecoder().decode(EQSettings.self, from: data)
    #expect(decoded == roundTrip)

    let short = try JSONDecoder().decode(EQSettings.self, from: Data(#"{"bands":[3],"isEnabled":true}"#.utf8))
    #expect(short.bands == [3, 0, 0, 0, 0, 0, 0, 0, 0, 0])

    let hot = try JSONDecoder().decode(EQSettings.self, from: Data(#"{"bands":[40,-40]}"#.utf8))
    #expect(hot.bands[0] == 12)
    #expect(hot.bands[1] == -12)

    let missing = try JSONDecoder().decode(EQSettings.self, from: Data("{}".utf8))
    #expect(missing == .off)

    // Saved by a version that had an on/off switch.
    let switchedOff = try JSONDecoder().decode(EQSettings.self, from: Data(#"{"bands":[5],"isEnabled":false}"#.utf8))
    #expect(switchedOff == .off)
}

@Test func builtInPresetsHaveExpectedCurves() {
    #expect(EQPreset.flat.settings == .off)
    #expect(EQPreset.bassBoost.settings.bands == [5, 5, 4, 1, 0, 0, 0, 0, 1, 0])
    #expect(EQPreset.vocalClarity.settings.affectsAudio)
    for preset in EQPreset.allCases { #expect(EQPreset.matching(preset.settings) == preset) }
    #expect(EQPreset.matching(EQSettings(bands: [1])) == nil)
}

@Test func customKeepsTheLastHandMadeCurve() {
    let mine = EQSettings(bands: [2])
    #expect(EQPreset.custom(afterEditing: mine, previous: nil) == mine)
    // Dragging a band past a preset's curve is not making that preset.
    #expect(EQPreset.custom(afterEditing: EQPreset.bassBoost.settings, previous: mine) == mine)
    #expect(EQPreset.custom(afterEditing: .off, previous: mine) == nil)
}

@Test func nyquistBandsAreUnityAndZeroGainPeakingIsNormalized() {
    let coeffs = EQMath.coefficients(gains: Array(repeating: 6, count: 10), sampleRate: 8_000)
    #expect(coeffs.count == 50)
    // 4 kHz, 8 kHz, and 16 kHz are at or above 4 kHz Nyquist.
    for index in [7, 8, 9] {
        #expect(Array(coeffs[(index * 5)..<((index + 1) * 5)]) == [1.0, 0.0, 0.0, 0.0, 0.0])
    }
    let flat = EQMath.coefficients(gains: Array(repeating: 0, count: 10), sampleRate: 48_000)
    // 1 kHz section starts at coefficient 25. 0 dB peaking normalizes b0 to 1.
    #expect(abs(flat[25] - 1) < 0.000_001)
}

@Test func oneKilohertzBoostRaisesThatBandAndLimitsPeaks() {
    let sampleRate = 48_000.0
    let frames = 16_384
    let quiet = rms(of: render(frequency: 1_000, sampleRate: sampleRate, frames: frames,
                               amplitude: 0.2, gains: Array(repeating: 0, count: 10)))
    var boostedGains = Array(repeating: Float(0), count: 10)
    boostedGains[5] = 12
    let boosted = rms(of: render(frequency: 1_000, sampleRate: sampleRate, frames: frames,
                                 amplitude: 0.2, gains: boostedGains))
    let ratio = boosted / quiet
    #expect(ratio > 2.5)
    #expect(ratio < 6)

    let elsewhere = rms(of: render(frequency: 8_000, sampleRate: sampleRate, frames: frames,
                                   amplitude: 0.2, gains: boostedGains))
    let elsewhereQuiet = rms(of: render(frequency: 8_000, sampleRate: sampleRate, frames: frames,
                                        amplitude: 0.2, gains: Array(repeating: 0, count: 10)))
    #expect(abs(elsewhere / elsewhereQuiet - 1) < 0.35)

    let hot = render(frequency: 1_000, sampleRate: sampleRate, frames: frames,
                     amplitude: 0.5, gains: boostedGains)
    let tail = hot.suffix(4_096)
    #expect(tail.map { abs($0) }.max() ?? 2 <= 1)
    #expect(tail.map { abs($0) }.max() ?? 0 > 0.9)
}

private func render(frequency: Double, sampleRate: Double, frames: Int, amplitude: Float, gains: [Float]) -> [Float] {
    var samples = [Float](repeating: 0, count: frames)
    for index in 0..<frames {
        samples[index] = amplitude * Float(sin(2 * Double.pi * frequency * Double(index) / sampleRate))
    }
    let setup = EQMath.makeSetup(gains: gains, sampleRate: sampleRate)!
    defer { vDSP_biquad_DestroySetup(setup) }
    var delay = [Float](repeating: 0, count: EQMath.delayCapacity)
    samples.withUnsafeMutableBufferPointer { buffer in
        delay.withUnsafeMutableBufferPointer { state in
            EQMath.process(samples: buffer.baseAddress!, stride: 1, frames: frames,
                           setup: setup, delay: state.baseAddress!)
        }
    }
    return samples
}

private func rms(of samples: [Float]) -> Float {
    let tail = samples.suffix(4_096)
    let energy = tail.reduce(Float(0)) { $0 + $1 * $1 }
    return sqrt(energy / Float(tail.count))
}
