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

enum GlassTileKind {
    case header
    case row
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

    /// One rounded panel. Clear liquid glass over a behind-window blur, so the
    /// desktop shows through and the mixer takes color from what is behind it.
    func floatingGlassPanel(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return self
            .background {
                DesktopGlass(cornerRadius: cornerRadius)
            }
            .glassPlate(cornerRadius: cornerRadius)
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

    /// Soft inset card inside the panel. Glass, not a flat fill, so the desktop still shows through.
    @ViewBuilder func glassTile(cornerRadius: CGFloat, kind: GlassTileKind = .row, highlighted: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26, *) {
            self.glassEffect(.clear.tint(Color.white.opacity(tileOpacity(kind: kind, highlighted: highlighted) * 0.6)), in: shape)
        } else {
            background {
                shape.fill(.white.opacity(tileOpacity(kind: kind, highlighted: highlighted)))
            }
        }
    }

    private func tileOpacity(kind: GlassTileKind, highlighted: Bool) -> Double {
        switch kind {
        case .header:
            return highlighted ? 0.06 : 0.03
        case .row:
            return highlighted ? 0.08 : 0.05
        }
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
            Self.hideGlassRim(in: window.contentView?.superview ?? content)
            Self.clipHairline(on: content, cornerRadius: 22)
            anchor.attach(to: window)
        }
    }

    func makeCoordinator() -> MenuWindowAnchor { MenuWindowAnchor() }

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

/// Behind-window blur so the mixer takes color from the desktop under the glass.
private struct DesktopGlass: NSViewRepresentable {
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .underWindowBackground
        view.blendingMode = .behindWindow
        view.state = .active
        view.isEmphasized = false
        view.wantsLayer = true
        view.alphaValue = 0.85
        view.layer?.cornerRadius = cornerRadius
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = .underWindowBackground
        view.blendingMode = .behindWindow
        view.state = .active
        view.alphaValue = 0.85
        view.layer?.cornerRadius = cornerRadius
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
