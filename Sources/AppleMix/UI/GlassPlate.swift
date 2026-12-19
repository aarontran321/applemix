import AppKit
import SwiftUI

/// The equalizer stays compiled, and saved curves stay on disk.
/// The mixer does not show it or feed it to the route until this is on.
enum EQFeature {
    static let surfaced = false
}

enum GlassMetrics {
    /// The panel fills the menu window, so no separate frame shows around it.
    static let shadowMargin: CGFloat = 0
}

extension View {
    /// A Liquid Glass plate on macOS 26, and a translucent stand-in on earlier systems.
    /// No stroke: the glass draws its own edge highlight, and a drawn rim reads as an outline.
    @ViewBuilder func glassPlate(cornerRadius: CGFloat, interactive: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26, *) {
            let glass: Glass = interactive ? .clear.interactive() : .clear
            self.glassEffect(glass, in: shape)
        } else {
            self.background(.ultraThinMaterial, in: shape)
        }
    }

    /// One rounded panel. Regular Liquid Glass is installed on the menu window so
    /// the desktop stays faintly visible without reading as a clear sheet.
    /// No inner cards and no drawn rim.
    func floatingGlassPanel(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return self
            .clipShape(shape)
            .padding(GlassMetrics.shadowMargin)
    }

    /// Dropdown plate. Lighter and more opaque than the mixer so the menu reads as its own surface.
    /// No drop shadow: a SwiftUI shadow on this plate composites as a hard rectangle behind the menu.
    func floatingMenuPanel(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return self
            .background {
                shape.fill(Color(white: 0.28))
            }
            .clipShape(shape)
    }
}

/// The menu window draws its own rim and shadow around the content's bounds, which shows up as a
/// gray outline around the glass. Clear the window so only the plate is drawn.
/// Also pins the window under the menu bar icon (see `MenuWindowAnchor`).
struct MenuWindowChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        NSView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let anchor = context.coordinator
        DispatchQueue.main.async {
            guard let window = nsView.window, let content = window.contentView else { return }
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.invalidateShadow()
            var view: NSView? = content
            while let current = view {
                current.wantsLayer = true
                current.layer?.backgroundColor = NSColor.clear.cgColor
                current.layer?.borderWidth = 0
                current.layer?.shadowOpacity = 0
                view = current.superview
            }
            if let frame = window.contentView?.superview {
                frame.wantsLayer = true
                frame.layer?.cornerRadius = 0
                frame.layer?.masksToBounds = false
                frame.layer?.borderWidth = 0
                frame.layer?.backgroundColor = NSColor.clear.cgColor
            }
            Self.hideSystemGlass(in: content)
            Self.installClearGlass(on: window, content: content, cornerRadius: 22)
            Self.hideGlassRim(in: window.contentView?.superview ?? content)
            Self.clipHairline(on: content, cornerRadius: 22)
            if let glass = window.contentView?.superview?.subviews.first(where: {
                $0.identifier?.rawValue == "applemix-clear-glass"
            }) {
                Self.clipHairline(on: glass, cornerRadius: 22)
            }
            anchor.attach(to: window)
        }
    }

    func makeCoordinator() -> MenuWindowAnchor { MenuWindowAnchor() }

    /// MenuBarExtra draws its own glass plate. Hide it so the mixer keeps one
    /// regular glass surface.
    private static func hideSystemGlass(in view: NSView) {
        hideSystemGlass(in: view.layer)
        view.subviews.forEach { hideSystemGlass(in: $0) }
    }

    private static func hideSystemGlass(in layer: CALayer?) {
        guard let layer else { return }
        let filters = layer.filters ?? []
        let isGlass = filters.contains { String(describing: $0).localizedCaseInsensitiveContains("glassBackground") }
        if isGlass {
            layer.isHidden = true
            layer.opacity = 0
        }
        layer.sublayers?.forEach { hideSystemGlass(in: $0) }
    }

    /// Regular Liquid Glass behind the mixer. Less translucent than clear glass,
    /// so less of the desktop shows through.
    private static func installClearGlass(on window: NSWindow, content: NSView, cornerRadius: CGFloat) {
        guard let frame = content.superview else { return }
        let glassID = NSUserInterfaceItemIdentifier("applemix-clear-glass")
        if #available(macOS 26, *) {
            let glass: NSGlassEffectView
            if let existing = frame.subviews.first(where: { $0.identifier == glassID }) as? NSGlassEffectView {
                glass = existing
            } else {
                glass = NSGlassEffectView(frame: content.frame)
                glass.identifier = glassID
                glass.style = .regular
                let plate = NSView(frame: glass.bounds)
                plate.wantsLayer = true
                plate.layer?.backgroundColor = NSColor.clear.cgColor
                glass.contentView = plate
                frame.addSubview(glass, positioned: .below, relativeTo: content)
            }
            glass.style = .regular
            glass.cornerRadius = cornerRadius
            glass.frame = content.frame
            glass.autoresizingMask = [.width, .height]
            glass.contentView?.frame = glass.bounds
            return
        }
        let effect: NSVisualEffectView
        if let existing = frame.subviews.first(where: { $0.identifier == glassID }) as? NSVisualEffectView {
            effect = existing
        } else {
            effect = NSVisualEffectView(frame: content.frame)
            effect.identifier = glassID
            effect.material = .hudWindow
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.isEmphasized = false
            frame.addSubview(effect, positioned: .below, relativeTo: content)
        }
        effect.frame = content.frame
        effect.autoresizingMask = [.width, .height]
        effect.wantsLayer = true
        effect.layer?.cornerRadius = cornerRadius
        effect.layer?.masksToBounds = true
    }

    /// Liquid Glass draws a light hairline on the plate edge. Hide that rim layer when it is present.
    private static func hideGlassRim(in view: NSView?) {
        guard let view else { return }
        hideGlassRim(in: view.layer)
        for child in view.subviews { hideGlassRim(in: child) }
    }

    private static func hideGlassRim(in layer: CALayer?) {
        guard let layer else { return }
        let name = String(describing: type(of: layer))
        if name.localizedCaseInsensitiveContains("vibrantColorMatrix")
            || (layer.name?.localizedCaseInsensitiveContains("rim") ?? false)
            || (layer.name?.localizedCaseInsensitiveContains("highlight") ?? false) {
            layer.isHidden = true
            layer.opacity = 0
        }
        layer.borderWidth = 0
        layer.sublayers?.forEach { hideGlassRim(in: $0) }
    }

    /// Glass draws a light hairline on the outer pixel. Mask that edge off so the panel meets the desktop cleanly.
    private static func clipHairline(on view: NSView, cornerRadius: CGFloat) {
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        let inset: CGFloat = 2
        let rect = view.bounds.insetBy(dx: inset, dy: inset)
        let mask = CAShapeLayer()
        mask.path = CGPath(
            roundedRect: rect,
            cornerWidth: max(cornerRadius - inset, 0),
            cornerHeight: max(cornerRadius - inset, 0),
            transform: nil
        )
        layer.mask = mask
    }
}

/// Places the glass like a native status-item menu: its left edge on the icon's left edge, a small
/// gap under the menu bar, shifted left only when the screen's right edge would clip it.
/// SwiftUI re-positions the `MenuBarExtra` window whenever the content size changes (and may
/// center it on the icon), so the frame is re-applied after every resize or move.
@MainActor
final class MenuWindowAnchor {
    static let gapBelowMenuBar: CGFloat = 5
    static let screenMargin: CGFloat = 8

    private weak var window: NSWindow?
    private var observers: [NSObjectProtocol] = []
    private var applying = false

    func attach(to window: NSWindow) {
        if self.window !== window {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = [NSWindow.didResizeNotification, NSWindow.didMoveNotification,
                         NSWindow.didBecomeKeyNotification].map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.apply() }
                }
            }
            self.window = window
        }
        apply()
    }

    private func apply() {
        guard !applying, let window, let item = Self.statusItemFrame() else { return }
        let screen = NSScreen.screens.first { $0.frame.intersects(item) } ?? window.screen
        guard let visible = screen?.visibleFrame else { return }
        let margin = GlassMetrics.shadowMargin
        let size = window.frame.size
        let maxX = visible.maxX - Self.screenMargin - size.width + margin
        let minX = visible.minX + Self.screenMargin - margin
        let x = max(minX, min(item.minX - margin, maxX))
        let top = item.minY - Self.gapBelowMenuBar + margin
        let origin = NSPoint(x: x.rounded(), y: (top - size.height).rounded())
        guard abs(window.frame.origin.x - origin.x) > 0.5 || abs(window.frame.origin.y - origin.y) > 0.5 else { return }
        applying = true
        window.setFrameOrigin(origin)
        applying = false
    }

    /// The menu bar icon's screen frame: the app's only status bar window.
    private static func statusItemFrame() -> NSRect? {
        NSApp.windows.first { $0.className.contains("NSStatusBarWindow") && $0.isVisible }?.frame
    }
}
