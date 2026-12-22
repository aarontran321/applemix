import AppKit
import SwiftUI

/// The equalizer stays compiled, and saved curves stay on disk.
/// The mixer does not show it or feed it to the route until this is on.
enum EQFeature {
    static let surfaced = false
}

enum GlassMetrics {
    /// Width of the edge left as bare glass. Keep it thin: at 13 it was a thick white frame around a gray
    /// box over a white window, and looked smudged over text.
    static func rim(_ level: GlassLevel) -> CGFloat { level == .panel ? 4 : 5 }
    /// Width of the light inside that edge.
    static func glow(_ level: GlassLevel) -> CGFloat { level == .panel ? 4 : 5 }
}

/// Which surface a plate is. Dropdowns are more solid, so they read as a layer above the mixer.
enum GlassLevel {
    case panel, menu

    var radius: CGFloat { self == .panel ? Radius.panel : Radius.menu }
}

extension View {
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
                Gloss(shape: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous), fill: opacity,
                      rim: Ink.tileRim)
            }
    }

    /// Icon button on an app row. The click area is larger than the icon.
    func rowButton(hovering: Bool) -> some View {
        font(Fonts.rowButton)
            .legibleOnGlass()
            .hoverLift(hovering)
            .frame(width: Layout.rowButton, height: Layout.rowButton)
            .contentShape(Rectangle())
            .frame(height: Layout.line)
    }

    /// Hover feedback for a control on the panel: the control itself grows a little, and the caller
    /// brightens its tint. No shape appears behind it: circles and capsules there looked out of place.
    func hoverLift(_ hovering: Bool) -> some View {
        modifier(HoverLift(hovering: hovering))
    }

    /// Soft shadow that keeps white text readable when the wallpaper behind the panel is bright.
    func legibleOnGlass() -> some View {
        shadow(color: .black.opacity(0.35), radius: 1.5, y: 0.5)
    }
}

private struct HoverLift: ViewModifier {
    let hovering: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .scaleEffect(hovering && !reduceMotion ? 1.12 : 1)
            .animation(.easeOut(duration: 0.14), value: hovering)
    }
}

/// A raised piece of glass on the panel: a light fill, a sheen that falls off below the top edge, and
/// a lit rim. Drawn, because the system can't render Liquid Glass on top of Liquid Glass.
struct Gloss<S: InsettableShape>: View {
    let shape: S
    let fill: Double
    var rim = Ink.rimLit

    var body: some View {
        shape
            .fill(Color.white.opacity(fill))
            .overlay {
                shape.fill(LinearGradient(stops: [
                    .init(color: .white.opacity(Ink.sheen), location: 0),
                    .init(color: .white.opacity(Ink.sheen * 0.3), location: 0.28),
                    .init(color: .clear, location: 0.55),
                ], startPoint: .top, endPoint: .bottom))
            }
            .overlay {
                LitRim(shape: shape, strength: rim)
            }
            .allowsHitTesting(false)
    }
}

/// The bright line around glass, copied from the system's volume popup: even all round, dim only at the
/// top right and bottom left corners. Added to what is behind it, so it shows on dark and colour alike.
private struct LitRim<S: InsettableShape>: View {
    let shape: S
    let strength: Double

    var body: some View {
        GeometryReader { proxy in
            // Points the gradient so its middle runs exactly corner to corner at any aspect ratio. A
            // plain corner-to-corner gradient would dim the middle of a wide tile's long edges.
            let w = proxy.size.width * proxy.size.width, h = proxy.size.height * proxy.size.height
            let x = h / max(w + h, 1), y = w / max(w + h, 1)
            shape.strokeBorder(LinearGradient(stops: [
                .init(color: .white.opacity(strength), location: 0.38),
                .init(color: .white.opacity(strength * 0.3), location: 0.5),
                .init(color: .white.opacity(strength), location: 0.62),
            ], startPoint: UnitPoint(x: 0.5 - x, y: 0.5 - y), endPoint: UnitPoint(x: 0.5 + x, y: 0.5 + y)),
            lineWidth: 0.75)
        }
        .blendMode(.plusLighter)
        .allowsHitTesting(false)
    }
}

/// Light gathered inside the edge of the glass, brightest at the top left.
private struct EdgeGlow<S: InsettableShape>: View {
    let shape: S
    let width: CGFloat

    var body: some View {
        shape.strokeBorder(LinearGradient(colors: [
            .white.opacity(Ink.glow), .white.opacity(Ink.glow * 0.35), .white.opacity(Ink.glow * 0.7),
        ], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: width)
            .blur(radius: width * 0.6)
            .mask(shape)
            .blendMode(.plusLighter)
            .allowsHitTesting(false)
    }
}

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
    /// Clear glass alone lets text behind the panel run through the labels. So the middle is blurred
    /// and shaded, fading out toward the rim, where the glass bends and lights up.
    @available(macOS 26, *)
    private var liquid: some View {
        ZStack {
            LiquidGlass(level: level)
            ZStack {
                DesktopBackdrop(cornerRadius: level.radius).opacity(Ink.glassBlur)
                Color(white: Ink.glassTone).opacity(level == .panel ? Ink.glassShade : Ink.glassMenuShade)
            }
            .mask {
                let rim = GlassMetrics.rim(level)
                shape.inset(by: rim).blur(radius: rim * 0.8)
            }
            EdgeGlow(shape: shape, width: GlassMetrics.glow(level))
            // Tops up the system's own rim.
            LitRim(shape: shape, strength: Ink.plateRim)
        }
    }
    #endif
}

#if compiler(>=6.2)
/// The system's Liquid Glass. It bends and brightens the desktop at its edges, and turns solid by
/// itself when Reduce Transparency is on. The system draws the full effect only in a window that looks
/// key: the open mixer is, and dropdowns ask to look it (`MixerMenuPanel`).
@available(macOS 26, *)
private struct LiquidGlass: NSViewRepresentable {
    let level: GlassLevel

    func makeNSView(context: Context) -> LiquidGlassView {
        let view = LiquidGlassView()
        view.style = .clear
        view.cornerRadius = level.radius
        view.appearance = NSAppearance(named: .darkAqua)
        view.contentView = NSView()
        return view
    }

    func updateNSView(_ nsView: LiquidGlassView, context: Context) {}
}

@available(macOS 26, *)
final class LiquidGlassView: NSGlassEffectView {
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
final class DesktopBackdropView: NSVisualEffectView {
    /// Clicks belong to the controls above, never to the background.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
