import AppKit
import SwiftUI

/// The equalizer stays compiled, and saved curves stay on disk.
/// The mixer does not show it or feed it to the route until this is on.
enum EQFeature {
    static let surfaced = false
}

enum GlassMetrics {
    /// Transparent room around the plate so its shadow isn't clipped by the window edge.
    static let shadowMargin: CGFloat = 8
}

extension View {
    /// A Liquid Glass plate on macOS 26, and a translucent stand-in on earlier systems.
    /// No stroke: the glass draws its own edge highlight, and a drawn rim reads as an outline.
    @ViewBuilder func glassPlate(cornerRadius: CGFloat, interactive: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26, *) {
            let glass: Glass = interactive ? .regular.interactive() : .regular
            self.glassEffect(glass, in: shape)
        } else {
            self.background(.regularMaterial, in: shape)
        }
    }

    /// The floating panel: glass, plus a soft drop shadow that lifts it off the desktop.
    func floatingGlassPanel(cornerRadius: CGFloat) -> some View {
        self
            .glassPlate(cornerRadius: cornerRadius)
            .shadow(color: .black.opacity(0.26), radius: 6, y: 3)
            .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
            .padding(GlassMetrics.shadowMargin)
    }

    /// A tile inside the panel: a lift with no border, so the header and each row read as inset cards.
    func glassTile(cornerRadius: CGFloat, highlighted: Bool = false) -> some View {
        background {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(.white.opacity(highlighted ? 0.16 : 0.09))
        }
    }
}

/// The menu window draws its own rim and shadow around the content's bounds, which shows up as a
/// white outline around the glass. Clear the window so only the plate and its shadow are drawn.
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
            content.wantsLayer = true
            content.layer?.backgroundColor = NSColor.clear.cgColor
            content.superview?.wantsLayer = true
            content.superview?.layer?.backgroundColor = NSColor.clear.cgColor
            anchor.attach(to: window)
        }
    }

    func makeCoordinator() -> MenuWindowAnchor { MenuWindowAnchor() }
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
