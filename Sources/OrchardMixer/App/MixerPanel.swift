import AppKit
import SwiftUI

/// The menu bar icon and the window it opens.
///
/// Not `MenuBarExtra`: on macOS 26 that wraps its whole content in the system's own glass, and Liquid
/// Glass inside other glass draws as a flat blur. In a window of our own it renders fully.
@MainActor
final class MixerPanelController: NSObject, NSWindowDelegate {
    private static let gapBelowMenuBar: CGFloat = 5
    private static let screenMargin: CGFloat = 8

    private let store: MixerStore
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private var panel: MixerPanel?
    private var outsideClicks: Any?
    private var shownSymbol: String?

    init(store: MixerStore) {
        self.store = store
        super.init()
        item.button?.target = self
        item.button?.action = #selector(toggle)
        // Menus open on press, not release.
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        updateSymbol()
    }

    /// Redraws the icon each time the store's symbol changes.
    private func updateSymbol() {
        let symbol = withObservationTracking {
            store.menuBarSymbol
        } onChange: { [weak self] in
            // Fires just before the value changes, so read it on the next turn.
            DispatchQueue.main.async { self?.updateSymbol() }
        }
        // The volume moves far more often than the symbol does.
        guard symbol != shownSymbol else { return }
        shownSymbol = symbol
        item.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "OrchardMixer volume mixer")
    }

    @objc private func toggle() {
        if panel == nil { open() } else { close() }
    }

    private func open() {
        let panel = MixerPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.level = .popUpMenu
        panel.title = "OrchardMixer"
        panel.onCancel = { [weak self] in self?.close() }

        // The mixer reports its own size and stays pinned to the top while the window catches up.
        let hosting = NSHostingView(rootView: MixerView(store: store)
            .fixedSize()
            .onGeometryChange(for: CGSize.self) { $0.size } action: { [weak self] in self?.place(size: $0) }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top))
        hosting.sizingOptions = []
        panel.contentView = hosting
        panel.delegate = self
        self.panel = panel
        place(size: hosting.fittingSize)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(hosting)

        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        // The button clears its highlight when the click ends.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.item.button?.highlight(self.panel != nil)
        }
    }

    private func close() {
        guard let panel else { return }
        self.panel = nil
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        outsideClicks = nil
        item.button?.highlight(false)
        panel.delegate = nil
        panel.orderOut(nil)
        // Removing the view runs the mixer's onDisappear, which stops its menu-only work.
        panel.contentView = nil
    }

    func windowDidResignKey(_ notification: Notification) {
        close()
    }

    /// Left edge on the icon's left edge, a small gap under the menu bar, moved left only when the
    /// screen's right edge would clip it.
    private func place(size: CGSize) {
        guard let panel, size.width > 0, size.height > 0, let icon = item.button?.window?.frame else { return }
        let screen = NSScreen.screens.first { $0.frame.intersects(icon) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let x = max(visible.minX + Self.screenMargin,
                    min(icon.minX, visible.maxX - Self.screenMargin - size.width))
        let y = icon.minY - Self.gapBelowMenuBar - size.height
        panel.setFrame(NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height), display: true)
        panel.invalidateShadow()
    }
}

/// Takes the keyboard without bringing the app forward. Liquid Glass needs a key window to draw fully.
private final class MixerPanel: NSPanel {
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}
