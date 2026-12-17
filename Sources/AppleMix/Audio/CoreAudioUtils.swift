import CoreAudio
import Foundation

/// AudioObjectID helpers for fixed-size C values (getProperty/setProperty), arrays of
/// those values (getArray), and retained CFStrings (getString). Keep an AudioListener
/// alive for as long as main-queue notifications are needed.
extension AudioObjectID {
    static let systemAudio = AudioObjectID(kAudioObjectSystemObject)

    static var defaultOutput: AudioObjectID {
        (try? systemAudio.getProperty(kAudioHardwarePropertyDefaultOutputDevice, default: AudioObjectID(0))) ?? 0
    }

    func getProperty<T>(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
                        default initial: T) throws -> T {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutableBytes(of: &value) {
            AudioObjectGetPropertyData(self, &address, 0, nil, &size, $0.baseAddress!)
        }
        try checkAudio(status, "Could not read audio property")
        guard size == MemoryLayout<T>.size else { throw AudioError("Unexpected audio property size") }
        return value
    }

    func getString(_ selector: AudioObjectPropertySelector) throws -> String {
        let string = try getProperty(selector, default: Optional<Unmanaged<CFString>>.none)
        guard let string else { throw AudioError("Missing audio property string") }
        return string.takeRetainedValue() as String
    }

    func getArray<T>(_ selector: AudioObjectPropertySelector,
                     scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) throws -> [T] {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        try checkAudio(AudioObjectGetPropertyDataSize(self, &address, 0, nil, &size), "Could not size audio list")
        let stride = MemoryLayout<T>.stride
        guard size > 0 else { return [] }
        guard Int(size) % stride == 0 else { throw AudioError("Unexpected audio list size") }
        return try Array(unsafeUninitializedCapacity: Int(size) / stride) { storage, count in
            try checkAudio(AudioObjectGetPropertyData(self, &address, 0, nil, &size, storage.baseAddress!),
                           "Could not read audio list")
            count = Int(size) / stride
        }
    }

    func setProperty<T>(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
                        value: T) throws {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        let status = withUnsafeBytes(of: value) {
            AudioObjectSetPropertyData(self, &address, 0, nil, UInt32($0.count), $0.baseAddress!)
        }
        try checkAudio(status, "Could not set audio property")
    }
}

/// A property listener that fires `onChange` on the main actor until it is deallocated.
///
/// Uses the C listener API with a retained context box rather than listener *blocks*: Swift
/// bridges a closure to a fresh ObjC block at each call, so block removal can silently miss and
/// leak the registration. A (proc, context) pair is matched by value and always removes cleanly.
@MainActor
final class AudioListener {
    private final class Box {
        weak var owner: AudioListener?
        let onChange: @MainActor () -> Void
        init(_ onChange: @escaping @MainActor () -> Void) { self.onChange = onChange }
    }

    private let object: AudioObjectID
    private var address: AudioObjectPropertyAddress
    private let context: UnsafeMutableRawPointer

    init?(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
          scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
          onChange: @escaping @MainActor () -> Void) {
        self.object = object
        address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
                                             mElement: kAudioObjectPropertyElementMain)
        let box = Box(onChange)
        context = Unmanaged.passRetained(box).toOpaque()
        guard AudioObjectAddPropertyListener(object, &address, audioListenerProc, context) == noErr else {
            Unmanaged<Box>.fromOpaque(context).release()
            return nil
        }
        box.owner = self
    }

    deinit {
        AudioObjectRemovePropertyListener(object, &address, audioListenerProc, context)
        // A callback already in flight hops to main before touching the box; release after it.
        let context = UInt(bitPattern: context)
        DispatchQueue.main.async {
            Unmanaged<Box>.fromOpaque(UnsafeMutableRawPointer(bitPattern: context)!).release()
        }
    }

    /// Called on a Core Audio thread. Only the opaque pointer crosses threads.
    /// One main-queue hop drains every listener that fired in the burst, instead of
    /// waking the process once per property.
    nonisolated fileprivate static func fire(_ raw: UInt) {
        listenerHop.lock.lock()
        listenerHop.pending.append(raw)
        let schedule = !listenerHop.queued
        listenerHop.queued = true
        listenerHop.lock.unlock()
        guard schedule else { return }
        DispatchQueue.main.async {
            listenerHop.lock.lock()
            let batch = listenerHop.pending
            listenerHop.pending.removeAll(keepingCapacity: true)
            listenerHop.queued = false
            listenerHop.lock.unlock()
            MainActor.assumeIsolated {
                for raw in batch {
                    let box = Unmanaged<Box>.fromOpaque(UnsafeMutableRawPointer(bitPattern: raw)!).takeUnretainedValue()
                    if box.owner != nil { box.onChange() }
                }
            }
        }
    }
}

/// Shared by every `AudioListener`. The HAL thread enqueues; one main hop drains the burst.
private final class ListenerHop: @unchecked Sendable {
    let lock = NSLock()
    var queued = false
    var pending: [UInt] = []
}

private let listenerHop = ListenerHop()

private func audioListenerProc(_: AudioObjectID, _: UInt32, _: UnsafePointer<AudioObjectPropertyAddress>,
                               _ context: UnsafeMutableRawPointer?) -> OSStatus {
    if let context { AudioListener.fire(UInt(bitPattern: context)) }
    return noErr
}

struct AudioError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

func checkAudio(_ status: OSStatus, _ operation: String) throws {
    guard status != noErr else { return }
    let code = withUnsafeBytes(of: status.bigEndian) { bytes in
        bytes.allSatisfy { (32...126).contains($0) } ? "'\(String(decoding: bytes, as: UTF8.self))'" : "\(status)"
    }
    throw AudioError("\(operation) (\(code))")
}
