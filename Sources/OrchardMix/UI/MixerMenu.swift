import AppKit
import SwiftUI

/// Shared metrics so every mixer dropdown uses the same padding, indent, and row height.
enum MixerMenuLayout {
    static let platePadding: CGFloat = 6
    static let groupGap: CGFloat = 9
    static let inset: CGFloat = 9
    static let gap: CGFloat = 9
    static let symbol: CGFloat = 18
    static let check: CGFloat = 12
    static let rowHeight: CGFloat = 28
}

/// Shared dropdown for the mixer. Same glass as the panel, more solid, grouped rows.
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

/// One cluster of rows. A hairline separates it from the cluster above.
struct MixerMenuGroup<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.white.opacity(Ink.divider))
                .frame(height: 0.5)
                .padding(.horizontal, MixerMenuLayout.inset)
                .offset(y: -MixerMenuLayout.groupGap / 2)
        }
    }
}

/// One row: symbol, title, and a check on the trailing edge when it is on.
struct MixerMenuRow: View {
    enum Kind { case action, choice, toggle }

    let title: String
    /// Leave out only when no row in the menu has one, or the titles don't line up.
    var symbol: String?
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
                if let symbol {
                    Image(systemName: symbol)
                        .font(Fonts.symbol)
                        .frame(width: MixerMenuLayout.symbol)
                }
                Text(title)
                    .font(.system(size: 13, weight: checked ? .semibold : .medium))
                    .lineLimit(1)
                Spacer(minLength: MixerMenuLayout.gap)
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .opacity(checked ? 1 : 0)
                    .frame(width: MixerMenuLayout.check)
            }
            .foregroundStyle(Ink.primary)
            .legibleOnGlass()
            .opacity(enabled ? 1 : 0.4)
            .padding(.horizontal, MixerMenuLayout.inset)
            .frame(height: MixerMenuLayout.rowHeight)
            .background {
                if hovering && enabled {
                    Gloss(shape: RoundedRectangle(cornerRadius: Radius.menuRow, style: .continuous), fill: Ink.menuRowHover)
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
            .font(Fonts.caption)
            .foregroundStyle(Ink.secondary)
            .legibleOnGlass()
            .padding(.horizontal, MixerMenuLayout.inset)
            .padding(.top, 5)
            .padding(.bottom, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MixerMenuPlate<Content: View>: View {
    let minWidth: CGFloat
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: MixerMenuLayout.groupGap) {
            content()
        }
        // Cuts off the first group's hairline, which sits above the stack.
        .clipped()
        .padding(MixerMenuLayout.platePadding)
        .frame(minWidth: minWidth, alignment: .leading)
        .glassPlate(.menu)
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

/// A dropdown never takes the keyboard, since that would close the mixer. But the system draws flat
/// glass in a window that doesn't look key, so this one says it does. These two are not public API;
/// without them the dropdown only loses its bright edges.
private final class MixerMenuPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    @objc(hasKeyAppearance) private func looksKey() -> Bool { true }
    @objc(_hasActiveAppearance) private func looksActive() -> Bool { true }
}

// MARK: - Panel

@MainActor
final class MixerMenuPresenter {
    static let shared = MixerMenuPresenter()
    private static let gap: CGFloat = 5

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

        let hosting = NSHostingView(rootView: content())
        let size = hosting.fittingSize
        hosting.frame.size = size

        let panel = MixerMenuPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        // isFloatingPanel resets the level, so raise it after that.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
        panel.contentView = hosting
        panel.setFrame(NSRect(origin: origin(for: size, anchor: anchor, alignment: alignment, edge: edge), size: size),
                       display: true)
        panel.orderFrontRegardless()
        panel.invalidateShadow()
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
        var y = edge == .below ? anchor.minY - size.height - Self.gap : anchor.maxY + Self.gap
        if x + size.width > visible.maxX - 4 { x = anchor.maxX - size.width }
        if x < visible.minX + 4 { x = anchor.minX }
        x = min(max(x, visible.minX + 4), visible.maxX - size.width - 4)
        if y < visible.minY + 4 { y = anchor.maxY + Self.gap }
        if y + size.height > visible.maxY - 4 { y = anchor.minY - size.height - Self.gap }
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
}
