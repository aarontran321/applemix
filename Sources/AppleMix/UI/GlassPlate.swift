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

/// Every value that sets how the mixer surface looks. All tints are neutral: any colour in the panel
/// is the desktop showing through the system blur.
enum GlassStyle {
    static let panelRadius: CGFloat = 26
    static let menuRadius: CGFloat = 16

    /// The dark system material that blurs whatever is behind the window. It already darkens.
    static let material: NSVisualEffectView.Material = .hudWindow
    /// Neutral gray over the material, which alone passes about 80% of the desktop colour. This brings
    /// it to about 60%. More opacity is calmer and flatter; less is more colourful.
    static let panelTint = Color(white: 0.16).opacity(0.25)
    /// Gray over the same material for dropdowns, so they read as a separate, more solid surface.
    static let menuTint = Color(white: 0.22).opacity(0.5)

    /// White over the panel for an app row.
    static let card: Double = 0.07
    static let cardHover: Double = 0.10
    /// Keyboard focus, on a row or the header.
    static let cardFocus: Double = 0.19
    static let transport: Double = 0.11
    static let percentText: Double = 0.70
    static let gear: Double = 0.65
}

extension View {
    /// The mixer surface: one rounded, blurred view of the desktop. No drawn rim and no window shadow.
    func floatingGlassPanel(cornerRadius: CGFloat) -> some View {
        self
            .desktopBackdrop(cornerRadius: cornerRadius, tint: GlassStyle.panelTint)
            .padding(GlassMetrics.shadowMargin)
            .clearWindowBackground()
    }

    /// The menu window draws its own material behind the content. Ask for none where that is possible.
    @ViewBuilder private func clearWindowBackground() -> some View {
        if #available(macOS 15, *) {
            containerBackground(.clear, for: .window)
        } else {
            self
        }
    }

    /// Dropdown plate. Same blur as the mixer, more opaque so the menu reads as its own surface.
    /// No drop shadow: a SwiftUI shadow on this plate composites as a hard rectangle behind the menu.
    func floatingMenuPanel(cornerRadius: CGFloat) -> some View {
        desktopBackdrop(cornerRadius: cornerRadius, tint: GlassStyle.menuTint)
    }

    /// The surface is dark in both system appearances, so its text is always the dark-mode set.
    /// Nothing is clipped here: a clip around a behind-window blur does not round it reliably.
    private func desktopBackdrop(cornerRadius: CGFloat, tint: Color) -> some View {
        background {
            ZStack {
                DesktopBackdrop(cornerRadius: cornerRadius)
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(tint)
            }
        }
        .environment(\.colorScheme, .dark)
    }

    /// App row card: a light wash over the panel, stronger on hover and clearly stronger on keyboard focus.
    func rowCard(hovering: Bool, focused: Bool) -> some View {
        let opacity = focused ? GlassStyle.cardFocus : (hovering ? GlassStyle.cardHover : GlassStyle.card)
        return background {
            RoundedRectangle(cornerRadius: Layout.tileRadius, style: .continuous)
                .fill(Color.white.opacity(opacity))
        }
    }

    /// Marks the header when the keyboard is on it. It has no card otherwise.
    func keyboardHighlight(_ focused: Bool) -> some View {
        background {
            if focused {
                RoundedRectangle(cornerRadius: Layout.tileRadius, style: .continuous)
                    .fill(Color.white.opacity(GlassStyle.cardFocus))
                    // The header has no vertical padding of its own, so the mark reaches past it.
                    .padding(.vertical, -4)
            }
        }
    }

    /// Soft shadow that keeps white text readable when the wallpaper behind the panel is bright.
    func legibleOnGlass() -> some View {
        shadow(color: .black.opacity(0.35), radius: 1, y: 0.5)
    }
}

/// Behind-window blur, so the surface takes its colour and gradient from the desktop under it.
private struct DesktopBackdrop: NSViewRepresentable {
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> DesktopBackdropView {
        let view = DesktopBackdropView()
        view.material = GlassStyle.material
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        view.maskImage = Self.mask(cornerRadius: cornerRadius)
        return view
    }

    func updateNSView(_ nsView: DesktopBackdropView, context: Context) {}

    /// `maskImage` is the supported way to round a behind-window blur. The corners are cap insets,
    /// so one small image stretches to any size.
    private static func mask(cornerRadius: CGFloat) -> NSImage {
        // A continuous corner runs about 1.53 radii along each edge.
        let cap = (cornerRadius * 1.6).rounded(.up)
        let side = cap * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            context.addPath(shape.path(in: rect).cgPath)
            context.setFillColor(NSColor.black.cgColor)
            context.fillPath()
            return true
        }
        image.capInsets = NSEdgeInsets(top: cap, left: cap, bottom: cap, right: cap)
        image.resizingMode = .stretch
        return image
    }
}

/// Our own blur. The type marks it, so the window cleanup never touches it.
final class DesktopBackdropView: NSVisualEffectView {
    /// Clicks belong to the controls above, never to the background.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The menu window draws its own plate, rim and shadow around the content's bounds. Clear them so only
/// our blur is drawn: a second plate behind it would hide the desktop.
/// Also pins the window under the menu bar icon (see `MenuWindowAnchor`).
struct MenuWindowChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> MenuWindowProbe {
        let probe = MenuWindowProbe(frame: .zero)
        probe.anchor = context.coordinator
        return probe
    }

    func updateNSView(_ nsView: MenuWindowProbe, context: Context) {
        nsView.scheduleCleanup()
    }

    func makeCoordinator() -> MenuWindowAnchor { MenuWindowAnchor() }
}

/// Invisible view that finds the menu window. Cleans it when attached and each time it becomes key,
/// in case the system puts its plate back.
final class MenuWindowProbe: NSView {
    weak var anchor: MenuWindowAnchor?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        guard let window else { return }
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowBecameKey(_:)),
            name: NSWindow.didBecomeKeyNotification, object: window
        )
        scheduleCleanup()
    }

    @objc private func windowBecameKey(_ notification: Notification) {
        scheduleCleanup()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        clipToPanel()
    }

    /// The system's plate has squarer corners and a bright hairline on its outer edge. It is drawn in
    /// layers, not views, so it can't be hidden: cut the window's content to our shape instead.
    private func clipToPanel() {
        guard let content = window?.contentView, let layer = content.layer else { return }
        let rect = content.bounds.insetBy(dx: 1, dy: 1)
        guard rect.width > 0, rect.height > 0 else { return }
        let mask = (layer.mask as? CAShapeLayer) ?? CAShapeLayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.frame = content.bounds
        mask.path = RoundedRectangle(cornerRadius: GlassStyle.panelRadius - 1, style: .continuous)
            .path(in: rect).cgPath
        layer.mask = mask
        CATransaction.commit()
    }

    func scheduleCleanup() {
        DispatchQueue.main.async { [weak self] in
            self?.cleanWindow()
        }
    }

    private func cleanWindow() {
        guard let window, let content = window.contentView else { return }
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        // Only the content view and its ancestors: our blur is below them and keeps its layers.
        var view: NSView? = content
        while let current = view {
            current.wantsLayer = true
            current.layer?.backgroundColor = NSColor.clear.cgColor
            current.layer?.borderWidth = 0
            current.layer?.shadowOpacity = 0
            view = current.superview
        }
        if let frame = content.superview {
            frame.layer?.cornerRadius = 0
            frame.layer?.masksToBounds = false
        }
        hideSystemPlates(in: content.superview ?? content)
        clipToPanel()
        window.invalidateShadow()
        anchor?.attach(to: window)
    }

    /// Hides the blur or glass the system puts behind the menu content. A blur that contains our
    /// content can't be hidden, so its material is masked away instead.
    private func hideSystemPlates(in view: NSView) {
        if view is DesktopBackdropView { return }
        if Self.isPlate(view) {
            if !isDescendant(of: view) && !Self.containsBackdrop(view) {
                view.isHidden = true
                return
            }
            if let effect = view as? NSVisualEffectView {
                effect.maskImage = Self.emptyMask
            }
        }
        for child in view.subviews { hideSystemPlates(in: child) }
    }

    private static func isPlate(_ view: NSView) -> Bool {
        if view is NSVisualEffectView { return true }
        // macOS 26 only, so looked up by name to build with older SDKs.
        guard let glass = NSClassFromString("NSGlassEffectView") else { return false }
        return view.isKind(of: glass)
    }

    private static func containsBackdrop(_ view: NSView) -> Bool {
        view is DesktopBackdropView || view.subviews.contains { containsBackdrop($0) }
    }

    private static let emptyMask = NSImage(size: NSSize(width: 1, height: 1), flipped: false) { _ in true }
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
