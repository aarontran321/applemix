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

    /// A tile inside the panel: a faint lift, no border, so sections read as layers of one surface.
    func glassTile(cornerRadius: CGFloat, highlighted: Bool = false) -> some View {
        background {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(.white.opacity(highlighted ? 0.14 : 0.07))
        }
    }
}

/// The menu window draws its own rim and shadow around the content's bounds, which shows up as a
/// white outline around the glass. Clear the window so only the plate and its shadow are drawn.
struct MenuWindowChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        NSView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        // The window is often still nil in this call. Setting the chrome marks it dirty, and doing
        // that on every update keeps the closed menu in a layout loop, so apply it once.
        DispatchQueue.main.async {
            guard let window = nsView.window, window.isOpaque || window.hasShadow,
                  let content = window.contentView else { return }
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            content.wantsLayer = true
            content.layer?.backgroundColor = NSColor.clear.cgColor
            content.superview?.wantsLayer = true
            content.superview?.layer?.backgroundColor = NSColor.clear.cgColor
        }
    }
}
