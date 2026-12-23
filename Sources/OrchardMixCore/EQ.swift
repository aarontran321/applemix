import Accelerate
import Foundation

/// Per-app 10-band graphic EQ. Flat is off: it does not change audio and must not keep a route alive.
public struct EQSettings: Codable, Equatable {
    public static let bandCount = 10
    public static let minGainDB: Float = -12
    public static let maxGainDB: Float = 12
    /// Gains closer than this to 0 dB are silence-flat (slider dust, not a curve).
    public static let flatThreshold: Float = 0.05

    /// ISO centers. Labels in the panel round 31.25 → 32 and 62.5 → 64.
    public static let frequencies: [Double] = [
        31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000,
    ]
    public static let frequencyLabels = ["32", "64", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]

    public var bands: [Float]

    public static let off = EQSettings()

    public init(bands: [Float] = Array(repeating: 0, count: bandCount)) {
        self.bands = Self.normalize(bands)
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let decoded = try values.decodeIfPresent([Float].self, forKey: .bands) ?? []
        // Early versions could save a curve that was switched off. There is no switch now, so it loads flat.
        let on = try values.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        bands = Self.normalize(on ? decoded : [])
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(clampedBands, forKey: .bands)
    }

    private enum CodingKeys: String, CodingKey {
        case bands, isEnabled
    }

    public var clampedBands: [Float] { Self.normalize(bands) }

    /// Every band within `flatThreshold` of 0 dB.
    public var isFlat: Bool {
        clampedBands.allSatisfy { abs($0) < Self.flatThreshold }
    }

    /// The curve actually changes sound.
    public var affectsAudio: Bool { !isFlat }

    public static func clamp(_ gain: Float) -> Float {
        guard gain.isFinite else { return 0 }
        return min(maxGainDB, max(minGainDB, gain))
    }

    /// Nearest whole dB, in range. A band moves in these steps, so its readout is exact and 0 is easy to hit.
    public static func snapped(_ gain: Float) -> Float {
        let step = clamp(gain).rounded()
        return step == 0 ? 0 : step
    }

    public static func normalize(_ gains: [Float]) -> [Float] {
        var values = gains.prefix(bandCount).map(clamp)
        if values.count < bandCount {
            values.append(contentsOf: Array(repeating: 0, count: bandCount - values.count))
        }
        return values
    }
}

/// Whether this app needs a tap. 100% on the default device does not.
public enum MixRoute: Equatable {
    /// 100%, unmuted, unboosted, default device, and the EQ is unused.
    /// A silent app whose EQ would shape sound is also unity. A playing app at 100% is not tapped.
    case unity
    /// Volume, mute, boost, a chosen output, or an EQ that is not flat while the app is playing.
    /// A saved volume still counts while the app is silent; the tap itself waits until playback.
    case engaged

    /// Anything the mixer shows as 100% is 100%. A drag that ends a hair short would otherwise keep a route
    /// running for a difference nobody can hear.
    public static func level(_ volume: Float) -> Float {
        let level = min(1, max(0, volume))
        return level >= 0.995 ? 1 : level
    }

    /// Shown when a playing app's tap never clocks. The slider is left alone, so the wording
    /// must not claim the level was forced back to 100%.
    public static let routeNotApplied =
        "Audio route didn't start on this output device, so the volume slider isn't applied."

    /// Shown when a running tap stops clocking. The app is unmuted so it plays directly.
    public static let routeStalled =
        "Audio route stopped on this output device, so the app is playing directly."

    /// A tap that has started must keep receiving IO callbacks. A frozen counter means the
    /// app is still muted while nothing is being replayed.
    public static func tapStalled(started: Bool, previous: UInt32, current: UInt32) -> Bool {
        started && current == previous
    }

    /// Callbacks can keep moving while the tap input is missing and the IO block writes
    /// silence. That still leaves the app muted.
    public static func tapSilent(started: Bool, previousCallbacks: UInt32, currentCallbacks: UInt32,
                                 previousCopies: UInt32, currentCopies: UInt32) -> Bool {
        started && currentCallbacks != previousCallbacks && currentCopies == previousCopies
    }

    /// A Bluetooth call switch takes a few seconds and can stall a route before the new rate or
    /// device is announced. Only a route held that recently is worth starting again.
    public static let heldRouteRetryWindow: TimeInterval = 10

    public static func retriesHeldRoute(heldFor: TimeInterval) -> Bool {
        heldFor >= 0 && heldFor <= heldRouteRetryWindow
    }

    /// Wait at least this long between starts of a held route while its slider moves.
    public static let heldRetrySpacing: TimeInterval = 2

    public static func heldRetryDelay(heldFor: TimeInterval) -> TimeInterval {
        min(heldRetrySpacing, max(0, heldRetrySpacing - heldFor))
    }

    /// How long the devices must be quiet before a call's route is moved. FaceTime took about 0.35 s to
    /// restart its audio on AirPods.
    public static let callSettle: TimeInterval = 1

    public static func plan(volume: Float, muted: Bool, boost: Float, deviceUID: String?,
                            eq: EQSettings, playing: Bool) -> MixRoute {
        let volumeUnity = !muted && volume >= 1 && boost == 1 && deviceUID == nil
        // A silent app is not tapped for EQ. Flat never counts as a reason to route.
        if volumeUnity && !(playing && eq.affectsAudio) { return .unity }
        return .engaged
    }

    /// A new tap only starts once audio is playing. One started while the app is silent
    /// never gets an IO callback, and the checker then reports a device failure.
    public static func defersNewTapUntilPlayback(playing: Bool, hasTap: Bool) -> Bool {
        !playing && !hasTap
    }
}

/// Built-in curves. A short list on purpose: the bands cover the rest.
public enum EQPreset: String, CaseIterable, Identifiable {
    case flat, bassBoost, bassCut, trebleBoost, vocalClarity

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .flat: "Flat"
        case .bassBoost: "Bass Boost"
        case .bassCut: "Bass Cut"
        case .trebleBoost: "Treble Boost"
        case .vocalClarity: "Vocal Clarity"
        }
    }

    /// Bands: 32, 64, 125, 250, 500, 1k, 2k, 4k, 8k, 16k.
    public var settings: EQSettings {
        switch self {
        case .flat: .off
        case .bassBoost: EQSettings(bands: [5, 5, 4, 1, 0, 0, 0, 0, 1, 0])
        case .bassCut: EQSettings(bands: [-5, -4, -3, -1, 0, 0, 0, 0, 0, 0])
        case .trebleBoost: EQSettings(bands: [0, 0, 0, 0, 0, 1, 2, 3, 4, 5])
        case .vocalClarity: EQSettings(bands: [-3, -2, 0, -2, 1, 3, 4, 3, 1, 0])
        }
    }

    public static func matching(_ eq: EQSettings) -> EQPreset? {
        allCases.first { $0.settings == eq }
    }

    /// The app's Custom curve after a band was moved: the curve itself, unless it is a preset's. Moving every
    /// band back to 0 by hand clears it. Picking a preset doesn't come through here, so Custom survives that.
    public static func custom(afterEditing eq: EQSettings, previous: EQSettings?) -> EQSettings? {
        if eq.isFlat { return nil }
        return matching(eq) == nil ? eq : previous
    }
}

/// Peaking biquads (Audio EQ Cookbook, Q = 1.4) packed for `vDSP_biquad`.
/// `makeSetup` runs off the IO thread. `process` is what the existing callback calls
/// after it has swapped in the setup pointer — no allocation, no locks.
public enum EQMath {
    public static let graphicEQQ: Double = 1.4
    public static let delayCapacity = (2 * EQSettings.bandCount) + 2
    public static var delayBytes: Int { delayCapacity * MemoryLayout<Float>.size }
    /// Same knee as the route's boost limiter.
    public static let limiterKnee: Float = 0.95

    public static func coefficients(gains: [Float], sampleRate: Double) -> [Double] {
        let bands = EQSettings.normalize(gains)
        guard sampleRate >= 2 else {
            return Array(repeating: [1.0, 0.0, 0.0, 0.0, 0.0], count: EQSettings.bandCount).flatMap { $0 }
        }
        var all: [Double] = []
        all.reserveCapacity(EQSettings.bandCount * 5)
        for (index, frequency) in EQSettings.frequencies.enumerated() {
            // At or above Nyquist the band cannot exist. Unity, or the poles go unstable.
            if frequency >= sampleRate / 2 {
                all.append(contentsOf: [1.0, 0.0, 0.0, 0.0, 0.0])
                continue
            }
            all.append(contentsOf: peaking(frequency: frequency, gainDB: bands[index],
                                           q: graphicEQQ, sampleRate: sampleRate))
        }
        return all
    }

    public static func makeSetup(gains: [Float], sampleRate: Double) -> vDSP_biquad_Setup? {
        let coeffs = coefficients(gains: gains, sampleRate: sampleRate)
        return coeffs.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return nil }
            return vDSP_biquad_CreateSetup(base, vDSP_Length(EQSettings.bandCount))
        }
    }

    /// In-place graphic EQ for one strided channel. Realtime-safe.
    public static func process(samples: UnsafeMutablePointer<Float>, stride: Int, frames: Int,
                               setup: vDSP_biquad_Setup, delay: UnsafeMutablePointer<Float>) {
        guard frames > 0, stride > 0 else { return }
        let length = vDSP_Length(frames)
        vDSP_biquad(setup, delay, samples, stride, samples, stride, length)
        var peak: Float = 0
        vDSP_maxmgv(samples, stride, &peak, length)
        if !peak.isFinite {
            var zero: Float = 0
            vDSP_vfill(&zero, samples, stride, length)
            memset(delay, 0, delayBytes)
            return
        }
        soften(samples: samples, stride: stride, frames: frames, peak: peak)
    }

    /// Soft knee toward full scale. Matches the gain limiter in the route callback.
    public static func soften(samples: UnsafeMutablePointer<Float>, stride: Int, frames: Int, peak: Float) {
        let knee = limiterKnee
        guard peak > knee, frames > 0 else { return }
        let headroom = 1 - knee
        for frame in 0..<frames {
            let index = frame * stride
            let sample = samples[index]
            let excess = abs(sample) - knee
            if excess > 0 {
                let magnitude = 1 - headroom * headroom / (headroom + excess)
                samples[index] = copysignf(magnitude, sample)
            }
        }
    }

    /// [b0, b1, b2, a1, a2] normalized by a0. vDSP applies the feedback minus itself.
    static func peaking(frequency: Double, gainDB: Float, q: Double, sampleRate: Double) -> [Double] {
        let amplitude = pow(10.0, Double(gainDB) / 40.0)
        let omega = 2.0 * Double.pi * frequency / sampleRate
        let sine = sin(omega)
        let cosine = cos(omega)
        let alpha = sine / (2.0 * q)
        let b0 = 1.0 + alpha * amplitude
        let b1 = -2.0 * cosine
        let b2 = 1.0 - alpha * amplitude
        let a0 = 1.0 + alpha / amplitude
        let a1 = -2.0 * cosine
        let a2 = 1.0 - alpha / amplitude
        return [b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0]
    }
}
