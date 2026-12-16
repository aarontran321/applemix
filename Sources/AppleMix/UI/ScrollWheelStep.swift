import AppKit
import SwiftUI

/// Steps a 0…1 slider from the scroll wheel only while the pointer is over that slider.
/// The app list keeps the event otherwise, including when the pointer is elsewhere on the row.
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

/// One local monitor for the open menu. An event is consumed only when the pointer is inside a
/// registered slider; every other scroll (the app list, a menu, the header) is passed through.
private final class SliderScrollRegistry {
    static let shared = SliderScrollRegistry()

    private struct Entry {
        weak var window: NSWindow?
        var screenRect: NSRect
        var get: () -> Float
        var set: (Float) -> Void
    }

    private var entries: [UUID: Entry] = [:]
    private var monitor: Any?

    func upsert(_ id: UUID, window: NSWindow, screenRect: NSRect, get: @escaping () -> Float, set: @escaping (Float) -> Void) {
        entries[id] = Entry(window: window, screenRect: screenRect, get: get, set: set)
        installIfNeeded()
    }

    func remove(_ id: UUID) {
        entries.removeValue(forKey: id)
        if entries.isEmpty, let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    private func installIfNeeded() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            self?.handle(event) ?? event
        }
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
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
        else { return event }

        var value = entry.get()
        let stepped = ScrollWheelMath.apply(event: event, value: &value, in: 0...1)
        if stepped { entry.set(value) }
        // Eat the event, including the momentum tail, so a flick on the slider doesn't scroll the list.
        return nil
    }
}

private enum ScrollWheelMath {
    /// 200 points of precise scrolling covers the whole 0…1 slider. A mouse-wheel detent is one
    /// 0.05 step, the same size as the keyboard volume step.
    static func apply(event: NSEvent, value: inout Float, in range: ClosedRange<Float>) -> Bool {
        guard event.momentumPhase.isEmpty else { return false }
        guard event.scrollingDeltaY != 0 else { return false }

        let span = range.upperBound - range.lowerBound
        let sensitivity = span / 200
        var delta = event.scrollingDeltaY
        if !event.hasPreciseScrollingDeltas {
            delta = delta > 0 ? 10 : -10
        }
        if event.isDirectionInvertedFromDevice {
            delta = -delta
        }
        let next = value + Float(delta) * sensitivity
        value = min(range.upperBound, max(range.lowerBound, next))
        return true
    }
}
