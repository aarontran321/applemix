import AppKit
import SwiftUI

/// Shared metrics so every mixer dropdown uses the same padding, indent, and row height.
enum MixerMenuLayout {
    static let platePadding: CGFloat = 6
    static let inset: CGFloat = 8
    static let check: CGFloat = 11
    static let gap: CGFloat = 6
    static let symbol: CGFloat = 16
    static let rowHeight: CGFloat = 24
    static let groupGap: CGFloat = 6
    static let hoverFill: Double = 0.08
    /// Labels start after the check column, so titles and rows share one indent.
    static var labelInset: CGFloat { inset + check + gap }
}

/// Shared dropdown for the mixer. Same blur as the panel, more opaque, grouped rows, no rim.
struct MixerMenu<Label: View, Content: View>: View {
    var minWidth: CGFloat = 176
    var alignment: MixerMenuAlignment = .trailing
    var edge: MixerMenuEdge = .below
    @ViewBuilder var content: () -> Content
    @ViewBuilder var label: () -> Label

    @State private var anchor = MixerMenuAnchor()
    @State private var open = false

    var body: some View {
        Button(action: toggle) {
            label()
        }
        .buttonStyle(.plain)
        .background(MixerMenuAnchorReader(anchor: anchor))
        .onDisappear {
            if open { MixerMenuPresenter.shared.dismiss() }
        }
        .accessibilityAddTraits(.isButton)
    }

    private func toggle() {
        if open {
            MixerMenuPresenter.shared.dismiss()
            open = false
            return
        }
        guard let rect = anchor.screenRect else { return }
        open = true
        MixerMenuPresenter.shared.present(
            anchor: rect,
            minWidth: minWidth,
            alignment: alignment,
            edge: edge,
            onDismiss: { open = false }
        ) {
            MixerMenuPlate(minWidth: minWidth, content: content)
        }
    }
}

enum MixerMenuAlignment { case leading, trailing }
enum MixerMenuEdge { case below, above }

/// One cluster of rows on the plate. Grouping is spacing, not a second lighter tile.
struct MixerMenuGroup<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
    }
}

/// One row, a section title, or a divider. Rows keep a check column so labels line up.
struct MixerMenuRow: View {
    enum Kind { case action, choice, toggle }

    let title: String
    var symbol: String? = nil
    var checked = false
    var enabled = true
    var kind: Kind = .action
    var dismissOnClick = true
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button {
            guard enabled else { return }
            action()
            if dismissOnClick { MixerMenuPresenter.shared.dismiss() }
        } label: {
            HStack(spacing: MixerMenuLayout.gap) {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .opacity(checked ? 1 : 0)
                    .frame(width: MixerMenuLayout.check)
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: MixerMenuLayout.symbol)
                }
                Text(title)
                    .font(.system(size: 13, weight: checked ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: 8)
            }
            .foregroundStyle(enabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
            .padding(.horizontal, MixerMenuLayout.inset)
            .frame(height: MixerMenuLayout.rowHeight)
            .background {
                if hovering && enabled {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(.white.opacity(MixerMenuLayout.hoverFill))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
        .accessibilityAddTraits(checked ? [.isSelected] : [])
        .accessibilityValue(kind == .toggle ? (checked ? "On" : "Off") : "")
    }
}

struct MixerMenuSection: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.leading, MixerMenuLayout.labelInset)
            .padding(.trailing, MixerMenuLayout.inset)
            .padding(.top, 6)
            .padding(.bottom, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MixerMenuDivider: View {
    var body: some View {
        Color.clear.frame(height: 6)
    }
}

private struct MixerMenuPlate<Content: View>: View {
    let minWidth: CGFloat
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: MixerMenuLayout.groupGap) {
            content()
        }
        .padding(MixerMenuLayout.platePadding)
        .frame(minWidth: minWidth, alignment: .leading)
        .floatingMenuPanel(cornerRadius: GlassStyle.menuRadius)
    }
}

// MARK: - Anchor

final class MixerMenuAnchor {
    weak var view: NSView?

    var screenRect: NSRect? {
        guard let view, let window = view.window else { return nil }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }
}

private struct MixerMenuAnchorReader: NSViewRepresentable {
    let anchor: MixerMenuAnchor

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        anchor.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        anchor.view = nsView
    }
}

/// Hosting view that stays transparent so the blur can sample what is behind the panel.
private final class ClearHostingView<Content: View>: NSHostingView<Content> {
    override var isOpaque: Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        clearChrome()
    }

    func clearChrome() {
        wantsLayer = true
        layer?.isOpaque = false
        layer?.backgroundColor = NSColor.clear.cgColor
        window?.isOpaque = false
        window?.backgroundColor = .clear
        window?.hasShadow = false
        superview?.wantsLayer = true
        superview?.layer?.backgroundColor = NSColor.clear.cgColor
    }
}

// MARK: - Panel

@MainActor
final class MixerMenuPresenter {
    static let shared = MixerMenuPresenter()

    private var panel: NSPanel?
    private var monitors: [Any] = []
    private var onDismiss: (() -> Void)?
    private var anchor: NSRect = .zero

    func present<Content: View>(
        anchor: NSRect,
        minWidth: CGFloat,
        alignment: MixerMenuAlignment,
        edge: MixerMenuEdge,
        onDismiss: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        dismiss()
        self.anchor = anchor
        self.onDismiss = onDismiss

        let hosting = ClearHostingView(rootView: content())
        hosting.frame.size = hosting.fittingSize
        let size = hosting.fittingSize

        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        // isFloatingPanel resets the level, so raise it after that.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
        panel.contentView = hosting
        hosting.clearChrome()
        panel.setFrame(NSRect(origin: origin(for: size, anchor: anchor, alignment: alignment, edge: edge), size: size),
                       display: true)
        panel.orderFrontRegardless()
        hosting.clearChrome()
        panel.hasShadow = false
        panel.invalidateShadow()
        Self.clearRectangularShadow(in: panel.contentView?.superview ?? hosting)
        self.panel = panel
        installMonitors()
    }

    func dismiss() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        panel?.orderOut(nil)
        panel = nil
        let callback = onDismiss
        onDismiss = nil
        callback?()
    }

    private func origin(for size: NSSize, anchor: NSRect, alignment: MixerMenuAlignment, edge: MixerMenuEdge) -> NSPoint {
        let screen = NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var x = alignment == .trailing ? anchor.maxX - size.width : anchor.minX
        var y = edge == .below ? anchor.minY - size.height + 4 : anchor.maxY - 4
        if x + size.width > visible.maxX - 4 { x = anchor.maxX - size.width }
        if x < visible.minX + 4 { x = anchor.minX }
        x = min(max(x, visible.minX + 4), visible.maxX - size.width - 4)
        if y < visible.minY + 4 { y = anchor.maxY - 4 }
        if y + size.height > visible.maxY - 4 { y = anchor.minY - size.height + 4 }
        y = min(max(y, visible.minY + 4), visible.maxY - size.height - 4)
        return NSPoint(x: x.rounded(), y: y.rounded())
    }

    private func installMonitors() {
        let mouse: (NSEvent) -> Void = { [weak self] event in
            guard let self, let panel = self.panel else { return }
            let point = NSEvent.mouseLocation
            if panel.frame.contains(point) || self.anchor.contains(point) { return }
            self.dismiss()
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { event in
            mouse(event)
            return event
        }) {
            monitors.append(local)
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: mouse) {
            monitors.append(global)
        }
        if let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            if event.keyCode == 53 {
                self?.dismiss()
                return nil
            }
            return event
        }) {
            monitors.append(keys)
        }
    }

    /// Borderless panels can still keep a rectangular window shadow on the frame view.
    private static func clearRectangularShadow(in view: NSView?) {
        // Our blur manages its own layers and casts no shadow.
        guard let view, !(view is DesktopBackdropView) else { return }
        view.wantsLayer = true
        view.layer?.shadowOpacity = 0
        view.layer?.shadowRadius = 0
        view.layer?.borderWidth = 0
        view.layer?.backgroundColor = NSColor.clear.cgColor
        view.shadow = nil
        for child in view.subviews { clearRectangularShadow(in: child) }
        view.layer?.sublayers?.forEach { layer in
            layer.shadowOpacity = 0
            layer.borderWidth = 0
        }
    }
}
