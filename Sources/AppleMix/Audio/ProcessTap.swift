import Accelerate
import AppleMixCore
import CoreAudio
import Darwin
import Foundation

/// One private tap and its output route. The IO block never captures the owner,
/// so dropping the last reference also tears down a partially started chain.
@MainActor
final class ProcessTap {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProc: AudioDeviceIOProcID?
    /// Smoothed gain. The callback is the only writer after start.
    private let current = UnsafeMutablePointer<Float>.allocate(capacity: 1)
    /// Low 32 bits: 1 when the next buffer should ramp from unity. High 32 bits: target gain.
    private let gainWord = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
    /// Set to 1 by the IO callback. Lets the engine verify the route is actually running.
    private let callbacks = UnsafeMutablePointer<UInt32>.allocate(capacity: 1)
    /// Nonzero while a callback is between its entry and exit. EQ teardown waits for zero.
    private let inFlight = UnsafeMutablePointer<UInt32>.allocate(capacity: 1)
    private let eqOn = UnsafeMutablePointer<UInt32>.allocate(capacity: 1)
    /// Opaque `vDSP_biquad_Setup` bits. Zero is nil. Swapped from the main thread.
    private let eqSetup = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
    private let delayL = UnsafeMutablePointer<Float>.allocate(capacity: EQMath.delayCapacity)
    private let delayR = UnsafeMutablePointer<Float>.allocate(capacity: EQMath.delayCapacity)
    /// Setups the callback might still have loaded when a swap timed out. Freed after the next idle.
    private var retiredEQ: [vDSP_biquad_Setup] = []
    private var sampleRate: Double = 48_000
    private let tapDescription: CATapDescription
    /// Gain to apply once a handoff tap starts muting the app.
    private var pendingGain: Float?

    /// With `handoff`, the app keeps playing directly and this route stays silent until
    /// `completeHandoff()` mutes the app and ramps from unity. Starting muted would leave the app
    /// silent while the aggregate spins up (100–300 ms).
    init(processes: Set<AudioObjectID>, output: AudioObjectID, gain: Float, eq: EQSettings,
         handoff: Bool = false) throws {
        pendingGain = handoff ? gain : nil
        let initial: Float = handoff ? 0 : gain
        current.initialize(to: initial)
        gainWord.initialize(to: UInt64(initial.bitPattern) << 32)
        callbacks.initialize(to: 0)
        inFlight.initialize(to: 0)
        eqOn.initialize(to: 0)
        eqSetup.initialize(to: 0)
        delayL.initialize(repeating: 0, count: EQMath.delayCapacity)
        delayR.initialize(repeating: 0, count: EQMath.delayCapacity)
        tapDescription = CATapDescription(stereoMixdownOfProcesses: Array(processes))
        tapDescription.uuid = UUID()
        tapDescription.isPrivate = true
        tapDescription.muteBehavior = handoff ? .unmuted : .mutedWhenTapped
        guard output != kAudioObjectUnknown else { throw AudioError("No default audio output") }
        let outputUID = try output.getString(kAudioDevicePropertyDeviceUID)
        // `deinit` does not run when `init` throws. Drop a half-built tap so the app is not left muted.
        var live = false
        defer { if !live { releaseHardware() } }
        try checkAudio(AudioHardwareCreateProcessTap(tapDescription, &tapID),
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

        // Drift compensation resamples the tap onto the device clock. When they already share a
        // clock (built-in output, or Bluetooth where both follow the radio), that resampler is
        // pure cost and, on Bluetooth, inserts samples against a false offset (audible crackle).
        // USB and HDMI keep it: those clocks are independent.
        let configuration: [String: Any] = [
            kAudioAggregateDeviceNameKey: "AppleMix",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceClockDeviceKey: outputUID,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: tapUID,
                kAudioSubTapDriftCompensationKey: output.sharesTapClock ? 0 : 1
            ]],
            kAudioAggregateDeviceTapAutoStartKey: 1
        ]
        try checkAudio(AudioHardwareCreateAggregateDevice(configuration as CFDictionary, &aggregateID),
                       "Could not create audio output route")

        // Fewer, larger buffers: the samples are the same, the HAL wakes less often. 2048 frames
        // at 48 kHz is ~43 ms, still one click-free ramp per buffer. Ignored if the device refuses.
        let preferred: UInt32 = 2048
        if let range = try? aggregateID.getProperty(kAudioDevicePropertyBufferFrameSizeRange,
                                                    default: AudioValueRange(mMinimum: 0, mMaximum: 0)),
           range.mMaximum >= range.mMinimum, range.mMaximum > 0 {
            let frames = UInt32(min(range.mMaximum, max(range.mMinimum, Double(preferred))))
            try? aggregateID.setProperty(kAudioDevicePropertyBufferFrameSize, value: frames)
        }

        // Route to the device's configured stereo pair (1-based; e.g. 3/4 on some interfaces).
        // The aggregate has a single output sub-device, so its channel numbering matches.
        let pair = (try? output.getArray(kAudioDevicePropertyPreferredChannelsForStereo,
                                         scope: kAudioObjectPropertyScopeOutput) as [UInt32]) ?? []
        let outLeft = pair.count == 2 && pair[0] > 0 ? Int(pair[0]) - 1 : 0
        let outRight = pair.count == 2 && pair[1] > 0 ? Int(pair[1]) - 1 : 1
        installEQ(eq)
        let block = makeIOBlock(channels: Int(format.mChannelsPerFrame), outLeft: outLeft, outRight: outRight,
                                current: current, gainWord: gainWord, callbacks: callbacks, inFlight: inFlight,
                                eqOn: eqOn, eqSetup: eqSetup, delayL: delayL, delayR: delayR)
        // A NULL queue invokes the block on the device thread. A queue would dispatch_sync
        // every buffer: a lock and a second thread, for the same samples.
        try checkAudio(AudioDeviceCreateIOProcIDWithBlock(&ioProc, aggregateID, nil, block),
                       "Could not register audio callback")
        guard let ioProc else { throw AudioError("Missing audio callback") }
        disableHardwareInputs(ioProc)
        // Calls (FaceTime via avconferenced) duck every other client to ~-15 dB. Our output *is* the
        // app's audio, so a re-played call would be ducked under itself and sound muted.
        output.optOutOfDucking()
        aggregateID.optOutOfDucking()
        try checkAudio(AudioDeviceStart(aggregateID, ioProc), "Could not start audio output")
        live = true
    }

    /// True once the device has called the IO block at least once.
    var isRunning: Bool { atomicLoad(callbacks) != 0 }

    var awaitingHandoff: Bool { pendingGain != nil }

    func setGain(_ gain: Float) {
        if pendingGain != nil {
            pendingGain = gain
            return
        }
        storeTarget(gain, armHandoff: false)
    }

    /// Mute the app's own output and ramp this route from unity to `gain` on the next buffer.
    func completeHandoff() {
        guard let gain = pendingGain else { return }
        pendingGain = nil
        tapDescription.muteBehavior = .mutedWhenTapped
        // The property value is the object pointer, not the instance storage.
        var raw = Unmanaged.passUnretained(tapDescription).toOpaque()
        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyDescription,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        AudioObjectSetPropertyData(tapID, &address, 0, nil,
                                   UInt32(MemoryLayout<UnsafeMutableRawPointer>.size), &raw)
        // Arm after the mute so this route does not play on top of the app's own output.
        storeTarget(gain, armHandoff: true)
    }

    /// Swap the biquad the IO callback already reads. Building the setup happens here, off the callback.
    func setEQ(_ eq: EQSettings) {
        installEQ(eq)
    }

    private func installEQ(_ eq: EQSettings) {
        let install = eq.affectsAudio ? EQMath.makeSetup(gains: eq.clampedBands, sampleRate: sampleRate) : nil
        if install == nil { atomicStore(eqOn, 0) }
        let previous = exchange(eqSetup, setupBits(install))
        if install != nil {
            atomicStore(eqOn, 1)
        } else if waitUntilIdle() {
            memset(delayL, 0, EQMath.delayBytes)
            memset(delayR, 0, EQMath.delayBytes)
        }
        destroySetup(bits: previous)
    }

    /// Publish `gain` in the high half of the gain word. `armHandoff` sets the low half so the
    /// callback ramps once from unity instead of from silence.
    private func storeTarget(_ gain: Float, armHandoff: Bool) {
        let high = UInt64(gain.bitPattern) << 32
        while true {
            let old = atomicLoad(gainWord)
            let phase: UInt64 = armHandoff ? 1 : (old & 0xFFFF_FFFF)
            if atomicCAS(gainWord, old, high | phase) { return }
        }
    }

    private func waitUntilIdle() -> Bool {
        let start = DispatchTime.now().uptimeNanoseconds
        while atomicLoad(inFlight) != 0 {
            if DispatchTime.now().uptimeNanoseconds &- start > 200_000_000 { return false }
            sched_yield()
        }
        return true
    }

    private func destroySetup(bits: UInt64) {
        guard bits != 0, let setup = setup(from: bits) else {
            flushRetired()
            return
        }
        if waitUntilIdle() {
            vDSP_biquad_DestroySetup(setup)
            flushRetired()
        } else {
            retiredEQ.append(setup)
        }
    }

    private func flushRetired() {
        guard waitUntilIdle(), !retiredEQ.isEmpty else { return }
        let pending = retiredEQ
        retiredEQ.removeAll()
        for setup in pending { vDSP_biquad_DestroySetup(setup) }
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

    /// Hardware objects only. Pointers stay with `deinit`, which is the success path.
    /// A throw after the tap exists would otherwise leave the app muted: a failed `init` does not run `deinit`.
    private func releaseHardware() {
        if let ioProc {
            AudioDeviceStop(aggregateID, ioProc)
            AudioDeviceDestroyIOProcID(aggregateID, ioProc)
            self.ioProc = nil
        }
        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = kAudioObjectUnknown
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = kAudioObjectUnknown
        }
    }

    deinit {
        if let ioProc {
            AudioDeviceStop(aggregateID, ioProc)
            AudioDeviceDestroyIOProcID(aggregateID, ioProc)
        }
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        if let setup = setup(from: eqSetup.pointee) { vDSP_biquad_DestroySetup(setup) }
        for setup in retiredEQ { vDSP_biquad_DestroySetup(setup) }
        current.deallocate()
        gainWord.deallocate()
        callbacks.deallocate()
        inFlight.deallocate()
        eqOn.deallocate()
        eqSetup.deallocate()
        delayL.deallocate()
        delayR.deallocate()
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

    /// Process taps are clocked with the host. Built-in outputs use that same clock, and Bluetooth
    /// outputs share the radio clock with their tap. Anything else (USB, HDMI, aggregate) does not.
    var sharesTapClock: Bool {
        let transport = (try? getProperty(kAudioDevicePropertyTransportType, default: UInt32(0))) ?? 0
        return transport == kAudioDeviceTransportTypeBuiltIn || isBluetooth
    }
}

// Construct the callback outside MainActor isolation. Only scalar values and raw pointers
// cross into the realtime context: no allocation, locks or Objective-C in the IO block.
// The block is registered with a NULL queue so the HAL calls it directly.
private func makeIOBlock(channels: Int, outLeft leftIndex: Int, outRight rightIndex: Int,
                         current: UnsafeMutablePointer<Float>,
                         gainWord: UnsafeMutablePointer<UInt64>,
                         callbacks: UnsafeMutablePointer<UInt32>,
                         inFlight: UnsafeMutablePointer<UInt32>,
                         eqOn: UnsafeMutablePointer<UInt32>,
                         eqSetup: UnsafeMutablePointer<UInt64>,
                         delayL: UnsafeMutablePointer<Float>,
                         delayR: UnsafeMutablePointer<Float>) -> AudioDeviceIOBlock {
    { _, input, _, output, _ in
        if callbacks.pointee == 0 { atomicStore(callbacks, 1) }
        atomicInc(inFlight)
        render(input: input, output: output, channels: channels, leftIndex: leftIndex, rightIndex: rightIndex,
               current: current, gainWord: gainWord, eqOn: eqOn, eqSetup: eqSetup, delayL: delayL, delayR: delayR)
        atomicDec(inFlight)
    }
}

private func render(input: UnsafePointer<AudioBufferList>,
                    output: UnsafeMutablePointer<AudioBufferList>,
                    channels: Int, leftIndex: Int, rightIndex: Int,
                    current: UnsafeMutablePointer<Float>,
                    gainWord: UnsafeMutablePointer<UInt64>,
                    eqOn: UnsafeMutablePointer<UInt32>,
                    eqSetup: UnsafeMutablePointer<UInt64>,
                    delayL: UnsafeMutablePointer<Float>,
                    delayR: UnsafeMutablePointer<Float>) {
    let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
    let outputs = UnsafeMutableAudioBufferListPointer(output)
    var start = atomicLoad(current)
    var end: Float = 0
    while true {
        let bits = atomicLoad(gainWord)
        end = Float(bitPattern: UInt32(truncatingIfNeeded: bits >> 32))
        if UInt32(truncatingIfNeeded: bits) == 1 {
            // One buffer ramps from the unity the app was just playing at.
            if atomicCAS(gainWord, bits, bits & 0xFFFF_FFFF_0000_0000) {
                start = 1
                break
            }
        } else {
            start = atomicLoad(current)
            break
        }
    }
    atomicStore(current, end)

    if start == 0 && end == 0 {
        zeroAll(outputs)
        return
    }

    // A duplex sub-device may expose inputs before the tap. Use only the trailing
    // tap channels, and route them to the device's stereo pair.
    var total = 0
    for index in 0..<inputs.count where inputs[index].mData != nil { total += Int(inputs[index].mNumberChannels) }
    let count = min(channels, total)
    guard count > 0 else {
        zeroAll(outputs)
        return
    }
    let left = Channel(inputs, total - count)
    let right = count == 1 ? left : Channel(inputs, total - count + 1)
    // Fall back to the first pair if the preferred channels aren't present in this buffer list.
    let outLeft = Channel(outputs, leftIndex) ?? Channel(outputs, 0)
    let outRight = Channel(outputs, rightIndex) ?? Channel(outputs, 1)
    // Off or flat leaves this nil: the callback copies at unity and does not run the filters.
    let enabled = atomicLoad(eqOn)
    let setup = enabled == 0 ? nil : setup(from: atomicLoad(eqSetup))
    if outputs.count == 1, outputs[0].mNumberChannels == 1, count == 2,
       let left, let right, let mono = outLeft {
        let frames = min(left.frames, right.frames, mono.frames)
        clearUncovered(outputs, primary: mono, primaryFrames: frames, secondary: nil, secondaryFrames: 0)
        vDSP_vadd(left.data, left.stride, right.data, right.stride, mono.data, mono.stride, vDSP_Length(frames))
        mono.copy(from: mono, start: start, end: end, scale: 0.5)
        if let setup { filter(mono, frames: frames, setup: setup, delay: delayL) }
    } else {
        clearUncovered(outputs, primary: outLeft, primaryFrames: left?.frames ?? 0,
                       secondary: outRight, secondaryFrames: right?.frames ?? 0)
        if let left { outLeft?.copy(from: left, start: start, end: end) }
        if let right { outRight?.copy(from: right, start: start, end: end) }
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
}

/// Zero output buffers the copy will not overwrite completely. A stereo pair that is fully
/// replaced skips the clear: those samples are identical either way, and the clear was a second
/// pass over the same memory.
private func clearUncovered(_ outputs: UnsafeMutableAudioBufferListPointer,
                            primary: Channel?, primaryFrames: Int,
                            secondary: Channel?, secondaryFrames: Int) {
    for index in 0..<outputs.count {
        let buffer = outputs[index]
        if canSkipZero(buffer, primary: primary, primaryFrames: primaryFrames,
                       secondary: secondary, secondaryFrames: secondaryFrames) { continue }
        zeroBuffer(buffer)
    }
}

private func canSkipZero(_ buffer: AudioBuffer, primary: Channel?, primaryFrames: Int,
                         secondary: Channel?, secondaryFrames: Int) -> Bool {
    let width = Int(buffer.mNumberChannels)
    let first = coveredSlot(buffer, primary, sourceFrames: primaryFrames)
    let second = coveredSlot(buffer, secondary, sourceFrames: secondaryFrames)
    if width == 1 { return first == 0 || second == 0 }
    if width == 2 { return (first == 0 || second == 0) && (first == 1 || second == 1) }
    return false
}

private func coveredSlot(_ buffer: AudioBuffer, _ channel: Channel?, sourceFrames: Int) -> Int? {
    let width = Int(buffer.mNumberChannels)
    guard let channel, width == 1 || width == 2, let data = buffer.mData, sourceFrames > 0 else { return nil }
    let bufferFrames = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size / width
    guard bufferFrames > 0, sourceFrames >= bufferFrames,
          channel.stride == width, channel.frames >= bufferFrames else { return nil }
    let delta = channel.data - data.assumingMemoryBound(to: Float.self)
    guard delta >= 0, delta < width else { return nil }
    return delta
}

private func zeroAll(_ outputs: UnsafeMutableAudioBufferListPointer) {
    for index in 0..<outputs.count { zeroBuffer(outputs[index]) }
}

private func zeroBuffer(_ buffer: AudioBuffer) {
    if let data = buffer.mData, buffer.mDataByteSize > 0 {
        memset(data, 0, Int(buffer.mDataByteSize))
    }
}

/// In-place EQ on a channel the callback just wrote. `setup` was swapped in between callbacks.
private func filter(_ channel: Channel, frames: Int, setup: vDSP_biquad_Setup, delay: UnsafeMutablePointer<Float>) {
    EQMath.process(samples: channel.data, stride: channel.stride, frames: min(frames, channel.frames),
                   setup: setup, delay: delay)
}

private func setupBits(_ setup: vDSP_biquad_Setup?) -> UInt64 {
    guard let setup else { return 0 }
    return UInt64(UInt(bitPattern: UnsafeRawPointer(setup)))
}

private func setup(from bits: UInt64) -> vDSP_biquad_Setup? {
    guard bits != 0 else { return nil }
    return OpaquePointer(bitPattern: UInt(bits))
}

@inline(__always)
private func atomicLoad(_ pointer: UnsafeMutablePointer<UInt32>) -> UInt32 {
    pointer.withMemoryRebound(to: Int32.self, capacity: 1) { raw in
        UInt32(bitPattern: OSAtomicAdd32Barrier(0, raw))
    }
}

@inline(__always)
private func atomicLoad(_ pointer: UnsafeMutablePointer<Float>) -> Float {
    pointer.withMemoryRebound(to: Int32.self, capacity: 1) { raw in
        Float(bitPattern: UInt32(bitPattern: OSAtomicAdd32Barrier(0, raw)))
    }
}

@inline(__always)
private func atomicLoad(_ pointer: UnsafeMutablePointer<UInt64>) -> UInt64 {
    pointer.withMemoryRebound(to: Int64.self, capacity: 1) { raw in
        UInt64(bitPattern: OSAtomicAdd64Barrier(0, raw))
    }
}

@inline(__always)
private func atomicStore(_ pointer: UnsafeMutablePointer<UInt32>, _ value: UInt32) {
    let bits = Int32(bitPattern: value)
    pointer.withMemoryRebound(to: Int32.self, capacity: 1) { raw in
        while true {
            let current = OSAtomicAdd32Barrier(0, raw)
            if OSAtomicCompareAndSwap32Barrier(current, bits, raw) { return }
        }
    }
}

@inline(__always)
private func atomicStore(_ pointer: UnsafeMutablePointer<Float>, _ value: Float) {
    let bits = Int32(bitPattern: value.bitPattern)
    pointer.withMemoryRebound(to: Int32.self, capacity: 1) { raw in
        while true {
            let current = OSAtomicAdd32Barrier(0, raw)
            if OSAtomicCompareAndSwap32Barrier(current, bits, raw) { return }
        }
    }
}

@inline(__always)
private func atomicCAS(_ pointer: UnsafeMutablePointer<UInt64>, _ expected: UInt64, _ new: UInt64) -> Bool {
    pointer.withMemoryRebound(to: Int64.self, capacity: 1) { raw in
        OSAtomicCompareAndSwap64Barrier(Int64(bitPattern: expected), Int64(bitPattern: new), raw)
    }
}

@inline(__always)
private func exchange(_ pointer: UnsafeMutablePointer<UInt64>, _ new: UInt64) -> UInt64 {
    while true {
        let old = atomicLoad(pointer)
        if atomicCAS(pointer, old, new) { return old }
    }
}

@inline(__always)
private func atomicInc(_ pointer: UnsafeMutablePointer<UInt32>) {
    _ = pointer.withMemoryRebound(to: Int32.self, capacity: 1) { OSAtomicIncrement32Barrier($0) }
}

@inline(__always)
private func atomicDec(_ pointer: UnsafeMutablePointer<UInt32>) {
    _ = pointer.withMemoryRebound(to: Int32.self, capacity: 1) { OSAtomicDecrement32Barrier($0) }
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
