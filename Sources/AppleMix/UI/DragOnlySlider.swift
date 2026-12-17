import AppKit
import ObjectiveC
import SwiftUI

/// Volume changes only when the knob is dragged.
///
/// AppKit's slider treats a scroll-wheel event on its track as a value change. That track
/// is most of an app row, so scrolling the list would quiet the app under the pointer.
/// The wheel is handed to the next responder instead, and the list keeps scrolling.
struct DragOnlySlider: ViewModifier {
    func body(content: Content) -> some View {
        content.background { SliderScrollPassthrough() }
    }
}

extension View {
    func dragOnlySlider() -> some View {
        modifier(DragOnlySlider())
    }
}

private struct SliderScrollPassthrough: NSViewRepresentable {
    func makeNSView(context: Context) -> PassthroughProbe {
        PassthroughProbe()
    }

    func updateNSView(_ view: PassthroughProbe, context: Context) {
        view.install()
    }
}

/// Sits behind the slider, never hits, and points the real slider at a scroll-ignoring subclass.
private final class PassthroughProbe: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        install()
    }

    override func layout() {
        super.layout()
        install()
    }

    func install() {
        guard window != nil else { return }
        let frame = convert(bounds, to: nil)
        guard frame.width > 1, frame.height > 1, let root = window?.contentView else { return }
        guard let slider = Self.bestSlider(in: root, overlapping: frame) else { return }
        DragOnlySliderClass.install(on: slider)
    }

    private static func bestSlider(in view: NSView, overlapping frame: NSRect) -> NSSlider? {
        var best: (NSSlider, CGFloat)?
        func walk(_ view: NSView) {
            if let slider = view as? NSSlider {
                let sliderFrame = slider.convert(slider.bounds, to: nil)
                let overlap = sliderFrame.intersection(frame)
                if !overlap.isNull, overlap.width > 1, overlap.height > 1 {
                    let area = overlap.width * overlap.height
                    if best == nil || area > best!.1 { best = (slider, area) }
                }
            }
            for child in view.subviews { walk(child) }
        }
        walk(view)
        return best?.0
    }
}

private enum DragOnlySliderClass {
    private static var classes: [String: AnyClass] = [:]

    static func install(on slider: NSSlider) {
        let current: AnyClass = object_getClass(slider)!
        let currentName = NSStringFromClass(current)
        guard !currentName.hasPrefix("AppleMixDragOnly_") else { return }

        let name = "AppleMixDragOnly_" + currentName
        let subclass: AnyClass
        if let existing = classes[name] ?? NSClassFromString(name) {
            subclass = existing
        } else {
            guard let pair = objc_allocateClassPair(current, name, 0) else { return }
            let method = class_getInstanceMethod(ScrollBypass.self, #selector(NSView.scrollWheel(with:)))!
            class_addMethod(
                pair,
                #selector(NSView.scrollWheel(with:)),
                method_getImplementation(method),
                method_getTypeEncoding(method)
            )
            objc_registerClassPair(pair)
            classes[name] = pair
            subclass = pair
        }
        object_setClass(slider, subclass)
    }
}

/// Method donor. After `object_setClass`, `self` is the live slider, not an instance of this class.
private final class ScrollBypass: NSSlider {
    private static var forwarding = false

    @objc override func scrollWheel(with event: NSEvent) {
        guard !Self.forwarding else { return }
        Self.forwarding = true
        defer { Self.forwarding = false }
        if let scrollView = enclosingScrollView {
            scrollView.scrollWheel(with: event)
        } else {
            nextResponder?.scrollWheel(with: event)
        }
    }
}
