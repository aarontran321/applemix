import AppKit
import SwiftUI

/// The equalizer stays compiled, and saved curves stay on disk.
/// The mixer does not show it or feed it to the route until this is on.
enum EQFeature {
    static let surfaced = false
}

extension View {
    /// A Liquid Glass plate on macOS 26, and a translucent stand-in on earlier systems.
    @ViewBuilder func glassPlate(cornerRadius: CGFloat, interactive: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26, *) {
            // Clear glass keeps the lens; regular reads as a solid settings card on a dark desktop.
            let glass: Glass = interactive ? .clear.interactive() : .clear
            self.glassEffect(glass, in: shape)
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.7), .white.opacity(0.12)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
                }
        } else {
            self
                .background(.ultraThinMaterial, in: shape)
                .overlay {
                    shape.strokeBorder(.white.opacity(0.28), lineWidth: 0.6)
                        .allowsHitTesting(false)
                }
        }
    }
}

/// The menu window's own fill sits behind the plates and makes them look like gray settings cards.
/// Clear it so the glass can sample the desktop.
struct MenuWindowChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            guard let window = nsView.window, let content = window.contentView else { return }
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = true
            content.wantsLayer = true
            content.layer?.backgroundColor = NSColor.clear.cgColor
        }
    }
}
