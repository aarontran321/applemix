import AppKit
import AppleMixCore
import SwiftUI

/// Steps a 0…1 slider from the scroll wheel only while the pointer is over that slider.
/// The app list keeps every other scroll.
struct ScrollWheelVolume: ViewModifier {
    let get: () -> Float
    let set: (Float) -> Void

    func body(content: Content) -> some View {
        // Behind the slider, sized to it, so the wheel hits this track and the list keeps every other scroll.
        content.background {
            SliderScrollPad(get: get, set: set)
        }
    }
}

extension View {
    /// Scroll-wheel changes call `set` with the same 0…1 value the slider binding uses.
    func scrollWheelVolume(get: @escaping () -> Float, set: @escaping (Float) -> Void) -> some View {
        modifier(ScrollWheelVolume(get: get, set: set))
    }
}

private struct SliderScrollPad: NSViewRepresentable {
    let get: () -> Float
    let set: (Float) -> Void

    func makeNSView(context: Context) -> SliderScrollProbe {
        let view = SliderScrollProbe()
        view.get = get
        view.set = set
        return view
    }

    func updateNSView(_ view: SliderScrollProbe, context: Context) {
        view.get = get
        view.set = set
        view.publish()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SliderScrollProbe, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 1, height: 1))
    }
}

/// Invisible probe the size of the slider. It never hits, so dragging the slider still works.
private final class SliderScrollProbe: NSView {
    let id = UUID()
    var get: () -> Float = { 0 }
    var set: (Float) -> Void = { _ in }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        publish()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        publish()
    }

    func publish() {
        guard let window, bounds.width > 1, bounds.height > 1 else {
            SliderScrollRegistry.shared.remove(id)
            return
        }
        let rect = window.convertToScreen(convert(bounds, to: nil))
        SliderScrollRegistry.shared.upsert(id, window: window, screenRect: rect, get: get, set: set)
    }

    deinit {
        let id = id
        DispatchQueue.main.async { SliderScrollRegistry.shared.remove(id) }
    }
}

/// One local monitor for the open menu. The menu window is focused while it is open, so the
/// wheel event is delivered here even when another app is frontmost. An event changes a slider
/// only when the pointer is inside that slider; every other scroll is passed through.
private final class SliderScrollRegistry {
    static let shared = SliderScrollRegistry()

    private struct Entry {
        weak var window: NSWindow?
        var screenRect: NSRect
        var get: () -> Float
        var set: (Float) -> Void
    }

    private var entries: [UUID: Entry] = [:]
    private var localMonitor: Any?

    func upsert(_ id: UUID, window: NSWindow, screenRect: NSRect, get: @escaping () -> Float, set: @escaping (Float) -> Void) {
        entries[id] = Entry(window: window, screenRect: screenRect, get: get, set: set)
        installIfNeeded()
    }

    func remove(_ id: UUID) {
        entries.removeValue(forKey: id)
        guard entries.isEmpty else { return }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        localMonitor = nil
    }

    private func installIfNeeded() {
        guard localMonitor == nil else { return }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            return self.handle(event) ? nil : event
        }
    }

    /// True when the pointer was over a slider, so a local monitor should eat the event
    /// (including the momentum tail) and not scroll the app list.
    private func handle(_ event: NSEvent) -> Bool {
        let mouse = NSEvent.mouseLocation
        guard let entry = entries.values
            .filter({ candidate in
                guard let window = candidate.window, window.isVisible, candidate.screenRect.contains(mouse) else {
                    return false
                }
                // An open options menu is a different window; let it scroll.
                if let eventWindow = event.window, eventWindow !== window { return false }
                return true
            })
            .min(by: { $0.screenRect.width * $0.screenRect.height < $1.screenRect.width * $1.screenRect.height })
        else { return false }

        if event.momentumPhase.isEmpty, event.scrollingDeltaY != 0 {
            let next = ScrollWheelMath.step(
                value: entry.get(),
                deltaY: Double(event.scrollingDeltaY),
                precise: event.hasPreciseScrollingDeltas,
                inverted: event.isDirectionInvertedFromDevice
            )
            if next != entry.get() { entry.set(next) }
        }
        return true
    }
}
