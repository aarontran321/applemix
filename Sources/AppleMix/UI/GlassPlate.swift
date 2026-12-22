import AppKit
import SwiftUI

/// The equalizer stays compiled, and saved curves stay on disk.
/// The mixer does not show it or feed it to the route until this is on.
enum EQFeature {
    static let surfaced = false
}

enum GlassMetrics {
    /// Room around the panel. The window is cut to the panel (`clipToPanel`), so this keeps the
    /// glass's own bright edge while cutting off the system's.
    static let shadowMargin: CGFloat = 1
    /// Width of the edge left as bare glass.
    static let rim: CGFloat = 4
}

/// Which surface a plate is. Dropdowns are more solid, so they read as a layer above the mixer.
enum GlassLevel {
    case panel, menu

    var radius: CGFloat { self == .panel ? Radius.panel : Radius.menu }
}

extension View {
    /// The mixer surface. No drawn rim: Liquid Glass lights its own edge.
    func floatingGlassPanel() -> some View {
        self
            .glassPlate(.panel)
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

    /// Liquid Glass on macOS 26, a behind-window blur before that. The shade keeps it dark in both
    /// system appearances, so its text is always the dark-mode set.
    /// Nothing is clipped here: a clip around a behind-window effect does not round it reliably.
    func glassPlate(_ level: GlassLevel) -> some View {
        background {
            GlassSurface(level: level)
        }
        .environment(\.colorScheme, .dark)
    }

    /// A tile on the panel: the output section or one app.
    func tile(hovering: Bool = false, focused: Bool = false) -> some View {
        let opacity = focused ? Ink.tileFocus : (hovering ? Ink.tileHover : Ink.tile)
        return self
            .padding(.horizontal, Layout.tilePadH)
            .padding(.vertical, Layout.tilePadV)
            .background {
                RoundedRectangle(cornerRadius: Radius.tile, style: .continuous)
                    .fill(Color.white.opacity(opacity))
            }
    }

    /// Hover capsule around an inline control. It reaches the same distance past both ends and takes
    /// no layout space, so the label stays on the grid.
    func hoverChip(_ visible: Bool) -> some View {
        background {
            Capsule()
                .fill(Color.white.opacity(visible ? Ink.chipHover : 0))
                .frame(height: Layout.chipHeight)
                .padding(.horizontal, -Layout.chipOutset)
        }
    }

    /// Soft shadow that keeps white text readable when the wallpaper behind the panel is bright.
    func legibleOnGlass() -> some View {
        shadow(color: .black.opacity(0.35), radius: 1.5, y: 0.5)
    }
}

/// Marks our own surfaces, so the window cleanup never hides them.
protocol MixerSurface: NSView {}

private struct GlassSurface: View {
    let level: GlassLevel

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: level.radius, style: .continuous) }

    var body: some View {
        // Older Xcode has no Liquid Glass in its SDK.
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            liquid
        } else {
            blurred
        }
        #else
        blurred
        #endif
    }

    private var blurred: some View {
        ZStack {
            DesktopBackdrop(cornerRadius: level.radius)
            shape.fill(Color.black.opacity(level == .panel ? Ink.blurShade : Ink.blurMenuShade))
        }
    }

    #if compiler(>=6.2)
    @available(macOS 26, *)
    @ViewBuilder private var liquid: some View {
        if level == .panel {
            // Clear glass alone lets text behind the panel run through the labels. So the middle is
            // blurred and shaded, fading out toward the rim, where the glass bends and lights up.
            ZStack {
                LiquidGlass(level: level)
                ZStack {
                    DesktopBackdrop(cornerRadius: level.radius).opacity(Ink.glassBlur)
                    Color.black.opacity(Ink.glassShade)
                }
                .mask {
                    shape.inset(by: GlassMetrics.rim).blur(radius: GlassMetrics.rim)
                }
            }
        } else {
            LiquidGlass(level: level)
        }
    }
    #endif
}

#if compiler(>=6.2)
/// The system's Liquid Glass. It bends and brightens the desktop at its edges, and turns solid by
/// itself when Reduce Transparency is on. The system draws the full effect only in the key window,
/// which the open menu is. Dropdowns never are, so they get the frosted version.
@available(macOS 26, *)
private struct LiquidGlass: NSViewRepresentable {
    let level: GlassLevel

    func makeNSView(context: Context) -> LiquidGlassView {
        let view = LiquidGlassView()
        view.style = level == .panel ? .clear : .regular
        view.cornerRadius = level.radius
        view.appearance = NSAppearance(named: .darkAqua)
        view.contentView = NSView()
        return view
    }

    func updateNSView(_ nsView: LiquidGlassView, context: Context) {}
}

@available(macOS 26, *)
final class LiquidGlassView: NSGlassEffectView, MixerSurface {
    /// Clicks belong to the controls above, never to the background.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
#endif

/// Behind-window blur, so the surface takes its colour and gradient from the desktop under it.
private struct DesktopBackdrop: NSViewRepresentable {
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> DesktopBackdropView {
        let view = DesktopBackdropView()
        view.material = .hudWindow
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
final class DesktopBackdropView: NSVisualEffectView, MixerSurface {
    /// Clicks belong to the controls above, never to the background.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The menu window draws its own plate, rim and shadow around the content's bounds. Clear them so only
/// our surface is drawn: a second plate behind it would hide the desktop.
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
        let rect = content.bounds.insetBy(dx: GlassMetrics.shadowMargin, dy: GlassMetrics.shadowMargin)
        guard rect.width > 0, rect.height > 0 else { return }
        let mask = (layer.mask as? CAShapeLayer) ?? CAShapeLayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.frame = content.bounds
        mask.path = RoundedRectangle(cornerRadius: Radius.panel, style: .continuous)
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
        // Only the content view and its ancestors: our surface is below them and keeps its layers.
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
        if view is any MixerSurface { return }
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
        view is any MixerSurface || view.subviews.contains { containsBackdrop($0) }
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
