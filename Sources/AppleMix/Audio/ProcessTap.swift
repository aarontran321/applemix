import Accelerate
import AppleMixCore
import CoreAudio
import Foundation

/// One private tap and its output route. The IO block never captures the owner,
/// so dropping the last reference also tears down a partially started chain.
@MainActor
final class ProcessTap {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProc: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "AppleMix.ProcessTap", qos: .userInteractive)
    private let target = UnsafeMutablePointer<Float>.allocate(capacity: 1)
    private let current = UnsafeMutablePointer<Float>.allocate(capacity: 1)
    /// Incremented by the IO callback; lets the engine verify the route is actually running.
    private let callbacks = UnsafeMutablePointer<UInt32>.allocate(capacity: 1)
    /// Incremented when the callback copies tap audio, or writes intentional mute silence.
    private let copied = UnsafeMutablePointer<UInt32>.allocate(capacity: 1)
    /// Cleared in deinit so a late EQ swap cannot touch freed pointers.
    private let alive = UnsafeMutablePointer<UInt32>.allocate(capacity: 1)
    /// The IO block runs on `queue`. Coefficient swaps hop to that queue, so the callback
    /// only ever reads a setup that is not being freed. The hop is async so a wedged
    /// callback cannot freeze the main thread.
    private let eqOn = UnsafeMutablePointer<UInt32>.allocate(capacity: 1)
    private let eqSetup = UnsafeMutablePointer<vDSP_biquad_Setup?>.allocate(capacity: 1)
    private let delayL = UnsafeMutablePointer<Float>.allocate(capacity: EQMath.delayCapacity)
    private let delayR = UnsafeMutablePointer<Float>.allocate(capacity: EQMath.delayCapacity)
    /// Pre-gain peak of the tap this route is already playing. Written only while metering is on.
    private let level = UnsafeMutablePointer<Float>.allocate(capacity: 1)
    /// 1 while the menu is open and wants this route's peak. The IO block reads it; never a lock.
    private let metering = UnsafeMutablePointer<UInt32>.allocate(capacity: 1)
    private var sampleRate: Double = 48_000

    init(processes: Set<AudioObjectID>, output: AudioObjectID, gain: Float, eq: EQSettings) throws {
        target.initialize(to: gain)
        current.initialize(to: gain)
        callbacks.initialize(to: 0)
        copied.initialize(to: 0)
        alive.initialize(to: 1)
        eqOn.initialize(to: 0)
        eqSetup.initialize(to: nil)
        delayL.initialize(repeating: 0, count: EQMath.delayCapacity)
        delayR.initialize(repeating: 0, count: EQMath.delayCapacity)
        level.initialize(to: 0)
        metering.initialize(to: 0)
        guard output != kAudioObjectUnknown else { throw AudioError("No default audio output") }
        let outputUID = try output.getString(kAudioDevicePropertyDeviceUID)

        let description = CATapDescription(stereoMixdownOfProcesses: Array(processes))
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped
        try checkAudio(AudioHardwareCreateProcessTap(description, &tapID),
                       "Could not tap audio. Check System Audio Recording permission")

        let tapUID = try tapID.getString(kAudioTapPropertyUID)
        let format = try tapID.getProperty(kAudioTapPropertyFormat, default: AudioStreamBasicDescription())
        guard format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0,
              format.mBitsPerChannel == 32, format.mChannelsPerFrame > 0 else {
            throw AudioError("Unsupported audio tap format")
        }
        if format.mSampleRate >= 1 { sampleRate = format.mSampleRate }

        // Tap drift compensation must be off when the tap and the output share a clock: on
        // Bluetooth both follow the BT clock, and compensating against the ~50 ppm offset makes the
        // HAL insert/drop samples periodically (audible crackle). Wired/USB outputs keep it on.
        let configuration: [String: Any] = [
            kAudioAggregateDeviceNameKey: "AppleMix",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceClockDeviceKey: outputUID,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: tapUID,
                kAudioSubTapDriftCompensationKey: output.isBluetooth ? 0 : 1
            ]],
            kAudioAggregateDeviceTapAutoStartKey: 1
        ]
        try checkAudio(AudioHardwareCreateAggregateDevice(configuration as CFDictionary, &aggregateID),
                       "Could not create audio output route")

        // Route to the device's configured stereo pair (1-based; e.g. 3/4 on some interfaces).
        // The aggregate has a single output sub-device, so its channel numbering matches.
        let pair = (try? output.getArray(kAudioDevicePropertyPreferredChannelsForStereo,
                                         scope: kAudioObjectPropertyScopeOutput) as [UInt32]) ?? []
        let outLeft = pair.count == 2 && pair[0] > 0 ? Int(pair[0]) - 1 : 0
        let outRight = pair.count == 2 && pair[1] > 0 ? Int(pair[1]) - 1 : 1
        installEQ(eq, beforeStart: true)
        let block = makeIOBlock(channels: Int(format.mChannelsPerFrame), outLeft: outLeft, outRight: outRight,
                                current: current, target: target, callbacks: callbacks, copied: copied,
                                eqOn: eqOn, eqSetup: eqSetup, delayL: delayL, delayR: delayR,
                                level: level, metering: metering, sampleRate: Float(format.mSampleRate))
        try checkAudio(AudioDeviceCreateIOProcIDWithBlock(&ioProc, aggregateID, queue, block),
                       "Could not register audio callback")
        guard let ioProc else { throw AudioError("Missing audio callback") }
        disableHardwareInputs(ioProc)
        // Calls (FaceTime via avconferenced) duck every other client to ~-15 dB. Our output *is* the
        // app's audio, so a re-played call would be ducked under itself and sound muted.
        output.optOutOfDucking()
        aggregateID.optOutOfDucking()
        try checkAudio(AudioDeviceStart(aggregateID, ioProc), "Could not start audio output")
    }

    /// IO callback count. Read without the tap queue so a stuck IO thread cannot freeze the checker.
    var callbackCount: UInt32 { callbacks.pointee }

    /// Successful copies, or intentional mute writes. Read off the tap queue like `callbackCount`.
    var copiedCount: UInt32 { copied.pointee }

    /// True once the device has called the IO block at least once.
    var isRunning: Bool { callbackCount > 0 }

    func setGain(_ gain: Float) {
        // A single aligned Float store is enough for the callback to see the new gain.
        // Do not wait on the tap queue: a wedged IO thread would freeze the watchdog and quit.
        target.pointee = gain
    }

    /// Swap the biquad the IO callback already reads. Building the setup happens here, off the callback.
    func setEQ(_ eq: EQSettings) {
        installEQ(eq, beforeStart: false)
    }

    /// Menu open: the IO block starts publishing `peakLevel`. Menu closed: it skips that work.
    /// Does not create a tap; the route is already running. Aligned stores, like `setGain`.
    func setMetering(_ on: Bool) {
        metering.pointee = on ? 1 : 0
        if !on { level.pointee = 0 }
    }

    /// Latest pre-gain peak (linear, fast attack, ~300 ms release). Zero until metering is on.
    var peakLevel: Float { level.pointee }

    private func installEQ(_ eq: EQSettings, beforeStart: Bool) {
        let install = eq.affectsAudio ? EQMath.makeSetup(gains: eq.clampedBands, sampleRate: sampleRate) : nil
        let enabled = eqOn
        let setupPointer = eqSetup
        let left = delayL
        let right = delayR
        let alive = self.alive
        let swap = {
            guard alive.pointee == 1 else {
                if let install { vDSP_biquad_DestroySetup(install) }
                return
            }
            enabled.pointee = install == nil ? 0 : 1
            if install == nil {
                memset(left, 0, EQMath.delayBytes)
                memset(right, 0, EQMath.delayBytes)
            }
            let previous = setupPointer.pointee
            setupPointer.pointee = install
            if let previous { vDSP_biquad_DestroySetup(previous) }
        }
        if beforeStart {
            swap()
        } else {
            queue.async { swap() }
        }
    }

    /// The output device's own input streams (e.g. a USB interface's mic) are part of the aggregate.
    /// Mark them unused so they're never powered on: otherwise macOS treats the route as microphone
    /// use. Only the trailing input stream(s), the tap, stay on. Failure is harmless.
    private func disableHardwareInputs(_ proc: AudioDeviceIOProcID) {
        let streams: [AudioObjectID] = (try? aggregateID.getArray(kAudioDevicePropertyStreams,
                                                                 scope: kAudioObjectPropertyScopeInput)) ?? []
        guard streams.count > 1 else { return }
        // AudioHardwareIOProcStreamUsage: { void *mIOProc; UInt32 mNumberStreams; UInt32 mStreamIsOn[]; }
        let header = MemoryLayout<UnsafeMutableRawPointer>.size + MemoryLayout<UInt32>.size
        let size = header + streams.count * MemoryLayout<UInt32>.size
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<UnsafeMutableRawPointer>.alignment)
        defer { raw.deallocate() }
        raw.storeBytes(of: unsafeBitCast(proc, to: UnsafeMutableRawPointer.self), as: UnsafeMutableRawPointer.self)
        raw.storeBytes(of: UInt32(streams.count), toByteOffset: MemoryLayout<UnsafeMutableRawPointer>.size, as: UInt32.self)
        for index in streams.indices {
            let isTap: UInt32 = index == streams.count - 1 ? 1 : 0
            raw.storeBytes(of: isTap, toByteOffset: header + index * MemoryLayout<UInt32>.size, as: UInt32.self)
        }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyIOProcStreamUsage,
                                                 mScope: kAudioObjectPropertyScopeInput,
                                                 mElement: kAudioObjectPropertyElementMain)
        AudioObjectSetPropertyData(aggregateID, &address, 0, nil, UInt32(size), raw)
    }

    deinit {
        // Unmute first so a stuck IO thread cannot keep the app silent, and so the
        // watchdog and quit stay on a free main thread.
        alive.pointee = 0
        let tap = tapID
        tapID = kAudioObjectUnknown
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }

        let agg = aggregateID
        let proc = ioProc
        aggregateID = kAudioObjectUnknown
        ioProc = nil
        let setup = eqSetup.pointee
        eqSetup.pointee = nil
        let cleanup = TapCleanup(queue: queue, setup: setup, current: current, target: target,
                                 callbacks: callbacks, copied: copied, alive: alive, eqOn: eqOn,
                                 eqSetup: eqSetup, delayL: delayL, delayR: delayR,
                                 level: level, metering: metering)
        DispatchQueue.global(qos: .userInitiated).async {
            if let proc {
                AudioDeviceStop(agg, proc)
                AudioDeviceDestroyIOProcID(agg, proc)
            }
            if agg != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(agg) }
            cleanup.finish()
        }
    }
}

/// Holds tap buffers until IO has stopped, off the main thread.
private final class TapCleanup: @unchecked Sendable {
    let queue: DispatchQueue
    let setup: vDSP_biquad_Setup?
    let current: UnsafeMutablePointer<Float>
    let target: UnsafeMutablePointer<Float>
    let callbacks: UnsafeMutablePointer<UInt32>
    let copied: UnsafeMutablePointer<UInt32>
    let alive: UnsafeMutablePointer<UInt32>
    let eqOn: UnsafeMutablePointer<UInt32>
    let eqSetup: UnsafeMutablePointer<vDSP_biquad_Setup?>
    let delayL: UnsafeMutablePointer<Float>
    let delayR: UnsafeMutablePointer<Float>
    let level: UnsafeMutablePointer<Float>
    let metering: UnsafeMutablePointer<UInt32>

    init(queue: DispatchQueue, setup: vDSP_biquad_Setup?, current: UnsafeMutablePointer<Float>,
         target: UnsafeMutablePointer<Float>, callbacks: UnsafeMutablePointer<UInt32>,
         copied: UnsafeMutablePointer<UInt32>, alive: UnsafeMutablePointer<UInt32>,
         eqOn: UnsafeMutablePointer<UInt32>, eqSetup: UnsafeMutablePointer<vDSP_biquad_Setup?>,
         delayL: UnsafeMutablePointer<Float>, delayR: UnsafeMutablePointer<Float>,
         level: UnsafeMutablePointer<Float>, metering: UnsafeMutablePointer<UInt32>) {
        self.queue = queue
        self.setup = setup
        self.current = current
        self.target = target
        self.callbacks = callbacks
        self.copied = copied
        self.alive = alive
        self.eqOn = eqOn
        self.eqSetup = eqSetup
        self.delayL = delayL
        self.delayR = delayR
        self.level = level
        self.metering = metering
    }

    func finish() {
        queue.sync {
            if let setup { vDSP_biquad_DestroySetup(setup) }
            current.deallocate()
            target.deallocate()
            callbacks.deallocate()
            copied.deallocate()
            alive.deallocate()
            eqOn.deallocate()
            eqSetup.deallocate()
            delayL.deallocate()
            delayR.deallocate()
            level.deallocate()
            metering.deallocate()
        }
    }
}

extension AudioObjectID {
    /// Private HAL property `kAudioDevicePropertyProcessDuckOptOut` ('nodk', output scope, UInt32):
    /// excludes this process's output on the device from system ducking (voice-processing calls,
    /// alerts). It's what systemsoundserverd uses; verified on macOS 26 via coreaudiod's
    /// "ducked with a combined volume scalar of 1.000000" log. No-op where unsupported.
    func optOutOfDucking() {
        var address = AudioObjectPropertyAddress(mSelector: 0x6E6F_646B /* 'nodk' */,
                                                 mScope: kAudioObjectPropertyScopeOutput,
                                                 mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(self, &address) else { return }
        var on: UInt32 = 1
        AudioObjectSetPropertyData(self, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &on)
    }

    var isBluetooth: Bool {
        let transport = (try? getProperty(kAudioDevicePropertyTransportType, default: UInt32(0))) ?? 0
        return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }
}

// Construct the callback outside MainActor isolation. Only scalar values and raw pointers
// cross into the realtime context: no allocation, locks or Objective-C in the IO block.
private func makeIOBlock(channels: Int, outLeft leftIndex: Int, outRight rightIndex: Int,
                         current: UnsafeMutablePointer<Float>,
                         target: UnsafeMutablePointer<Float>,
                         callbacks: UnsafeMutablePointer<UInt32>,
                         copied: UnsafeMutablePointer<UInt32>,
                         eqOn: UnsafeMutablePointer<UInt32>,
                         eqSetup: UnsafeMutablePointer<vDSP_biquad_Setup?>,
                         delayL: UnsafeMutablePointer<Float>,
                         delayR: UnsafeMutablePointer<Float>,
                         level: UnsafeMutablePointer<Float>,
                         metering: UnsafeMutablePointer<UInt32>,
                         sampleRate: Float) -> AudioDeviceIOBlock {
    { _, input, _, output, _ in
        callbacks.pointee &+= 1
        let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outputs = UnsafeMutableAudioBufferListPointer(output)
        let start = current.pointee
        let end = target.pointee
        current.pointee = end

        for index in 0..<outputs.count {
            let buffer = outputs[index]
            if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
        }
        // Muted and nobody is looking: same early return as before. Measuring is extra work,
        // so it runs only while the menu is open, and only on this route's existing buffers.
        let measure = metering.pointee != 0
        if !measure && start == 0 && end == 0 {
            copied.pointee &+= 1
            return
        }

        // A duplex sub-device may expose inputs before the tap. Use only the trailing
        // tap channels, and route them to the device's stereo pair.
        var total = 0
        for index in 0..<inputs.count where inputs[index].mData != nil { total += Int(inputs[index].mNumberChannels) }
        let count = min(channels, total)
        let left = count > 0 ? Channel(inputs, total - count) : nil
        let right = count == 1 ? left : (count > 1 ? Channel(inputs, total - count + 1) : nil)
        if measure { publishPeak(left, right, sampleRate: sampleRate, level: level) }
        if start == 0 && end == 0 {
            copied.pointee &+= 1
            return
        }
        guard count > 0 else { return }
        // Fall back to the first pair if the preferred channels aren't present in this buffer list.
        let outLeft = Channel(outputs, leftIndex) ?? Channel(outputs, 0)
        let outRight = Channel(outputs, rightIndex) ?? Channel(outputs, 1)
        // Off or flat leaves this nil: the callback copies at unity and does not run the filters.
        let setup = eqOn.pointee == 0 ? nil : eqSetup.pointee
        var wrote = false
        if outputs.count == 1, outputs[0].mNumberChannels == 1, count == 2,
           let left, let right, let mono = outLeft {
            let frames = min(left.frames, right.frames, mono.frames)
            vDSP_vadd(left.data, left.stride, right.data, right.stride, mono.data, mono.stride, vDSP_Length(frames))
            mono.copy(from: mono, start: start, end: end, scale: 0.5)
            if let setup { filter(mono, frames: frames, setup: setup, delay: delayL) }
            wrote = true
        } else {
            if let left { outLeft?.copy(from: left, start: start, end: end); wrote = true }
            if let right { outRight?.copy(from: right, start: start, end: end); wrote = true }
            if let setup {
                if let destination = outLeft {
                    let frames = min(left?.frames ?? destination.frames, destination.frames)
                    filter(destination, frames: frames, setup: setup, delay: delayL)
                }
                if let destination = outRight, destination.data != outLeft?.data {
                    let frames = min(right?.frames ?? destination.frames, destination.frames)
                    filter(destination, frames: frames, setup: setup, delay: delayR)
                }
            }
        }
        if wrote { copied.pointee &+= 1 }
    }
}

/// Pre-gain peak of the tap channels, instant attack, ~300 ms release. No allocation.
private func publishPeak(_ left: Channel?, _ right: Channel?, sampleRate: Float,
                         level: UnsafeMutablePointer<Float>) {
    var peak: Float = 0
    var frames = 0
    if let left, left.frames > 0 {
        var value: Float = 0
        vDSP_maxmgv(left.data, left.stride, &value, vDSP_Length(left.frames))
        peak = value
        frames = left.frames
    }
    if let right, right.frames > 0, right.data != left?.data {
        var value: Float = 0
        vDSP_maxmgv(right.data, right.stride, &value, vDSP_Length(right.frames))
        if value > peak { peak = value }
        if right.frames > frames { frames = right.frames }
    }
    if !peak.isFinite || peak < 0 { peak = 0 }
    if peak > 4 { peak = 4 }
    let previous = level.pointee
    if peak >= previous || frames <= 0 || sampleRate <= 0 {
        level.pointee = peak
        return
    }
    let keep = max(0 as Float, 1 - (Float(frames) / sampleRate) / 0.3)
    let decayed = previous * keep
    level.pointee = decayed.isFinite ? max(peak, decayed) : peak
}

/// In-place EQ on a channel the callback just wrote. `setup` was swapped in between callbacks.
private func filter(_ channel: Channel, frames: Int, setup: vDSP_biquad_Setup, delay: UnsafeMutablePointer<Float>) {
    EQMath.process(samples: channel.data, stride: channel.stride, frames: min(frames, channel.frames),
                   setup: setup, delay: delay)
}

/// A strided view of a single Float32 channel, independent of how buffers are grouped.
private struct Channel {
    let data: UnsafeMutablePointer<Float>
    let stride: Int
    let frames: Int

    func copy(from source: Channel, start: Float, end: Float, scale: Float = 1) {
        let length = vDSP_Length(min(source.frames, frames))
        if start == end {
            var gain = end * scale
            vDSP_vsmul(source.data, source.stride, &gain, data, stride, length)
        } else {
            var step = (end - start) * scale / Float(length)
            var gain = start * scale + step
            vDSP_vrampmul(source.data, source.stride, &gain, &step, data, stride, length)
        }
        // Check both ends of the ramp, before accounting for mono averaging.
        if start > 1 || end > 1 { limit(length) }
    }

    private func limit(_ length: vDSP_Length) {
        let knee: Float = 0.95
        let headroom = 1 - knee
        var peak: Float = 0
        vDSP_maxmgv(data, stride, &peak, length)
        guard peak > knee else { return }
        for frame in 0..<Int(length) {
            let index = frame * stride
            let sample = data[index]
            let excess = abs(sample) - knee
            if excess > 0 {
                let magnitude = 1 - headroom * headroom / (headroom + excess)
                data[index] = copysignf(magnitude, sample)
            }
        }
    }

    init?(_ buffers: UnsafeMutableAudioBufferListPointer, _ index: Int) {
        var offset = index
        for i in 0..<buffers.count {
            let buffer = buffers[i]
            let width = Int(buffer.mNumberChannels)
            if offset >= width {
                offset -= width
                continue
            }
            frames = width > 0 ? Int(buffer.mDataByteSize) / MemoryLayout<Float>.stride / width : 0
            guard frames > 0, let base = buffer.mData else { return nil }
            data = base.assumingMemoryBound(to: Float.self) + offset
            stride = width
            return
        }
        return nil
    }
}
