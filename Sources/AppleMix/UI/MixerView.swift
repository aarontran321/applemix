import AppKit
import AppleMixCore
import ServiceManagement
import SwiftUI

/// Shared metrics. Every leading glyph (device chip, system speaker, app icons, gear) sits in an
/// `icon`-wide column at the same x, so the menu reads as one aligned list.
enum Layout {
    static let width: CGFloat = 312
    static let icon: CGFloat = 22
    static let inset: CGFloat = 6
    /// Panel padding is 10 and its corner 22, so inner tiles use 12 to stay concentric.
    static let tileRadius: CGFloat = 12
    static let line: CGFloat = 18
    static let lineGap: CGFloat = 2
    static let row: CGFloat = 2 * line + lineGap + 6
    static let caption: CGFloat = 22
    static let rowGap: CGFloat = 2
    /// Two wrapped caption lines for a route error under the slider.
    static let routeError: CGFloat = 28
    static let maxList: CGFloat = 6 * row + 5 * rowGap + caption
    static let level: CGFloat = 44
    static let volumeStep: Float = 0.05
    /// Expanded 10-band panel under one app row. Unused while the equalizer is backlogged.
    static let eqPanel: CGFloat = 200
}

enum MixerFocus: Hashable {
    case system
    case app(String)
}

struct MixerView: View {
    let store: MixerStore
    @State private var showOthers = false
    @State private var focused: MixerFocus?
    @State private var keyboardEngaged = false
    @State private var percentBuffer: String?
    @State private var eqAppID: String?
    @State private var menuVisible = false
    @FocusState private var menuFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if store.permissionNeeded {
                PermissionBanner(open: store.openAudioPrivacySettings)
            }
            appList
            if !store.ignoredApps.isEmpty {
                ignoredCaption
            }
            MixerFooter(store: store)
        }
        .padding(10)
        .frame(width: Layout.width)
        .floatingGlassPanel(cornerRadius: 22)
        .background(keyboardFocusAnchor)
        .background(MenuWindowChrome())
        .onAppear {
            store.menuOpened()
            menuFocused = true
            resetKeyboard()
            menuVisible = true
        }
        .onDisappear {
            menuVisible = false
            store.menuClosed()
            MixerMenuPresenter.shared.dismiss()
        }
        .onChange(of: store.rows.filter(\.app.isPlaying).map(\.id)) {
            if menuVisible { store.media.refreshAfterPlaybackChange() }
        }
        .onChange(of: store.outputs) { store.bluetooth.refresh() }
        .onReceive(BluetoothDevices.powerChanges) { _ in store.bluetooth.refresh() }
        .onKeyPress(phases: [.down, .repeat]) { handleKey($0) }
        .onExitCommand {
            if percentBuffer != nil {
                percentBuffer = nil
            } else {
                NSApp.keyWindow?.resignKey()
            }
        }
    }

    /// Keeps `.onKeyPress` alive: the modifier only fires when this view (or a focused child) has focus.
    private var keyboardFocusAnchor: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .focusable()
            .focused($menuFocused)
            .focusEffectDisabled()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            DeviceMenu(store: store)
            HStack(spacing: 8) {
                Button(action: store.toggleSystemMute) {
                    Image(systemName: MixerStore.speakerSymbol(volume: store.systemVolume, muted: store.systemMuted))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: Layout.icon, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(store.systemMuted ? "Unmute" : "Mute")
                .accessibilityLabel(store.systemMuted ? "Unmute system output" : "Mute system output")
                Slider(value: Binding(get: { store.systemVolume }, set: store.setSystemVolume), in: 0...1)
                    .controlSize(.small)
                    .tint(store.systemMuted ? .gray : nil)
                    .dragOnlySlider()
                    .accessibilityLabel("System volume")
                    .accessibilityValue(percent(store.systemVolume))
                VolumeReadout(
                    value: store.systemVolume,
                    buffer: focused == .system ? percentBuffer : nil,
                    focused: keyboardEngaged && focused == .system
                )
            }
            .disabled(!store.canSetVolume)
            BluetoothStatus(bluetooth: store.bluetooth)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .glassTile(cornerRadius: Layout.tileRadius, highlighted: keyboardEngaged && focused == .system)
    }

    @ViewBuilder private var appList: some View {
        let all = store.rows
        let playing = all.filter { $0.app.isPlaying }
        let pinnedSilent = all.filter { !$0.app.isPlaying && store.isPinned($0.app) }
        let heldSilent = all.filter { !$0.app.isPlaying && !store.isPinned($0.app) && store.isHeld($0.app) }
        let others = all.filter { !$0.app.isPlaying && !store.isPinned($0.app) && !store.isHeld($0.app) }
        let primary = playing + pinnedSilent + heldSilent

        if primary.isEmpty && others.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "speaker.wave.2")
                    .font(.title2)
                    .foregroundStyle(.tertiary)
                Text("No apps are playing audio")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if !store.ignoredApps.isEmpty {
                    Text("\(store.ignoredApps.count) ignored")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 72)
            .accessibilityElement(children: .combine)
        } else {
            let collapsible = !primary.isEmpty && !others.isEmpty
            let expanded = showOthers || !collapsible
            let visibleOthers = expanded ? others : []
            let openEQ = EQFeature.surfaced && (primary + visibleOthers).contains { $0.app.id == eqAppID }
            let eqExtra: CGFloat = openEQ ? Layout.eqPanel + 8 : 0
            let visibleRows = primary + visibleOthers
            let rowCount = visibleRows.count
            let gaps = CGFloat(max(0, rowCount - 1)) * Layout.rowGap
            let rowsHeight = visibleRows.reduce(CGFloat(0)) { sum, row in
                sum + rowHeight(for: row.app)
            }
            let errorExtra = visibleRows.reduce(CGFloat(0)) { sum, row in
                sum + (store.errors[row.app.id] == nil ? 0 : Layout.routeError)
            }
            let height = rowsHeight + gaps
                + (others.isEmpty || !collapsible ? 0 : Layout.caption)
                + eqExtra
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: Layout.rowGap) {
                        ForEach(primary) { row in
                            AppRow(app: row.app, store: store,
                                   dimmed: !row.app.isPlaying,
                                   focused: keyboardEngaged && focused == .app(row.app.id),
                                   percentBuffer: focused == .app(row.app.id) ? percentBuffer : nil,
                                   eqOpen: eqAppID == row.app.id,
                                   onToggleEQ: { toggleEQ(row.app.id) })
                                .id(MixerFocus.app(row.app.id))
                        }
                        if !others.isEmpty {
                            if collapsible {
                                OthersCaption(count: others.count, collapsible: true, expanded: expanded) {
                                    showOthers.toggle()
                                }
                            } else {
                                OthersCaption(count: others.count, collapsible: false, expanded: true) {}
                            }
                            if expanded {
                                ForEach(others) { row in
                                    AppRow(app: row.app, store: store, dimmed: true,
                                           focused: keyboardEngaged && focused == .app(row.app.id),
                                           percentBuffer: focused == .app(row.app.id) ? percentBuffer : nil,
                                           eqOpen: eqAppID == row.app.id,
                                           onToggleEQ: { toggleEQ(row.app.id) })
                                        .id(MixerFocus.app(row.app.id))
                                }
                            }
                        }
                    }
                }
                .frame(height: min(height, Layout.maxList + eqExtra + errorExtra))
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: focused) { _, newFocus in
                    guard let newFocus else { return }
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo(newFocus, anchor: .center)
                    }
                }
            }
        }
    }

    private var ignoredCaption: some View {
        MixerMenu(minWidth: 200, alignment: .leading) {
            MixerMenuGroup {
                MixerMenuSection(title: "Ignored")
                ForEach(store.ignoredApps) { info in
                    MixerMenuRow(title: "Stop Ignoring \(info.name)", symbol: "eye") {
                        store.unignore(info.key)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "eye.slash")
                    .font(.system(size: 10, weight: .semibold))
                Text("\(store.ignoredApps.count) ignored")
                    .font(.caption)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, Layout.inset + 2)
            .contentShape(Rectangle())
        }
        .help("Ignored apps play at their normal volume")
        .accessibilityLabel("\(store.ignoredApps.count) ignored apps")
    }

    private func toggleEQ(_ id: String) {
        guard EQFeature.surfaced else { return }
        withAnimation(.easeOut(duration: 0.15)) {
            eqAppID = eqAppID == id ? nil : id
        }
    }

    private func rowHeight(for app: AudioApp) -> CGFloat {
        store.errors[app.id] == nil ? Layout.row : Layout.row + Layout.routeError
    }

    // MARK: - Keyboard

    private func resetKeyboard() {
        keyboardEngaged = false
        focused = nil
        percentBuffer = nil
        menuFocused = true
    }

    private var focusOrder: [MixerFocus] {
        var order: [MixerFocus] = [.system]
        let all = store.rows
        let playing = all.filter { $0.app.isPlaying }
        let pinnedSilent = all.filter { !$0.app.isPlaying && store.isPinned($0.app) }
        let heldSilent = all.filter { !$0.app.isPlaying && !store.isPinned($0.app) && store.isHeld($0.app) }
        let others = all.filter { !$0.app.isPlaying && !store.isPinned($0.app) && !store.isHeld($0.app) }
        let showExtra = showOthers || playing.isEmpty && pinnedSilent.isEmpty && heldSilent.isEmpty
        for row in playing + pinnedSilent + heldSilent {
            order.append(.app(row.app.id))
        }
        if showExtra {
            for row in others { order.append(.app(row.app.id)) }
        }
        return order
    }

    private func handleKey(_ keyPress: KeyPress) -> KeyPress.Result {
        if textFieldIsEditing { return .ignored }

        if percentBuffer != nil {
            return handlePercentEntry(keyPress)
        }

        let digit = typedDigit(from: keyPress)
        let muteKey = isMuteKey(keyPress)
        let arrow = isArrowKey(keyPress.key)
        guard keyboardEngaged || arrow || muteKey || digit != nil else { return .ignored }

        let order = focusOrder
        var target = focused
        let firstPress = !keyboardEngaged
        if firstPress {
            keyboardEngaged = true
            target = order.first
            focused = target
        }

        if keyPress.key == .upArrow {
            if firstPress { return target == nil ? .ignored : .handled }
            return moveFocus(in: order, from: target, by: -1)
        }
        if keyPress.key == .downArrow {
            if firstPress { return target == nil ? .ignored : .handled }
            return moveFocus(in: order, from: target, by: 1)
        }
        if keyPress.key == .leftArrow {
            return adjustFocusedVolume(direction: -1, shift: keyPress.modifiers.contains(.shift), target: target)
        }
        if keyPress.key == .rightArrow {
            return adjustFocusedVolume(direction: +1, shift: keyPress.modifiers.contains(.shift), target: target)
        }
        if let digit, keyPress.phase == .down, target != nil {
            percentBuffer = digit
            return .handled
        }
        return muteKey ? toggleFocusedMute(target) : .ignored
    }

    private var textFieldIsEditing: Bool {
        NSApp.keyWindow?.firstResponder is NSText
    }

    private func isArrowKey(_ key: KeyEquivalent) -> Bool {
        key == .upArrow || key == .downArrow || key == .leftArrow || key == .rightArrow
    }

    private func isMuteKey(_ keyPress: KeyPress) -> Bool {
        keyPress.key == KeyEquivalent("m") || keyPress.characters.lowercased() == "m"
    }

    private func moveFocus(in order: [MixerFocus], from target: MixerFocus?, by delta: Int) -> KeyPress.Result {
        guard let target, let index = order.firstIndex(of: target) else { return .ignored }
        let next = index + delta
        guard order.indices.contains(next) else { return .ignored }
        focused = order[next]
        return .handled
    }

    private func handlePercentEntry(_ keyPress: KeyPress) -> KeyPress.Result {
        if isDeleteKey(keyPress) {
            dropLastPercentDigit()
            return .handled
        }
        if keyPress.key == .return {
            commitPercentBuffer()
            return .handled
        }
        if keyPress.key == .escape {
            percentBuffer = nil
            return .handled
        }
        if let digit = typedDigit(from: keyPress), keyPress.phase == .down {
            appendPercentDigit(digit)
        }
        return .handled
    }

    private func isDeleteKey(_ keyPress: KeyPress) -> Bool {
        if keyPress.key == .delete { return true }
        let chars = keyPress.characters
        return chars == "\u{8}" || chars == "\u{7f}"
    }

    private func dropLastPercentDigit() {
        guard var buffer = percentBuffer, !buffer.isEmpty else {
            percentBuffer = nil
            return
        }
        buffer.removeLast()
        percentBuffer = buffer.isEmpty ? nil : buffer
    }

    private func appendPercentDigit(_ digit: String) {
        let current = percentBuffer ?? ""
        guard current.count < 3 else { return }
        let next = current + digit
        guard let value = Int(next), value <= 100 else { return }
        percentBuffer = next
    }

    private func commitPercentBuffer() {
        defer { percentBuffer = nil }
        guard let buffer = percentBuffer, let value = Int(buffer), (0...100).contains(value) else { return }
        let volume = Float(value) / 100
        switch focused {
        case .system:
            store.setSystemVolume(volume)
        case .app(let id):
            if let app = store.rows.first(where: { $0.app.id == id })?.app {
                store.setVolume(volume, for: app)
            }
        case nil:
            break
        }
    }

    private func typedDigit(from keyPress: KeyPress) -> String? {
        let mods = keyPress.modifiers
        if mods.contains(.command) || mods.contains(.control) || mods.contains(.option) {
            return nil
        }
        guard keyPress.characters.count == 1, let ch = keyPress.characters.first else { return nil }
        guard ch.isASCII, ch.isNumber else { return nil }
        return String(ch)
    }

    private func adjustFocusedVolume(direction: Int, shift: Bool, target: MixerFocus?) -> KeyPress.Result {
        guard let target else { return .ignored }
        let step = Layout.volumeStep * (shift ? 2 : 1) * Float(direction)
        switch target {
        case .system:
            store.adjustSystemVolume(step: step)
            return .handled
        case .app(let id):
            guard let app = store.rows.first(where: { $0.app.id == id })?.app else { return .ignored }
            store.adjustVolume(step: step, for: app)
            return .handled
        }
    }

    private func toggleFocusedMute(_ target: MixerFocus?) -> KeyPress.Result {
        guard let target else { return .ignored }
        switch target {
        case .system:
            store.toggleSystemMute()
            return .handled
        case .app(let id):
            guard let app = store.rows.first(where: { $0.app.id == id })?.app else { return .ignored }
            store.toggleMute(app)
            return .handled
        }
    }
}

func percent(_ value: Float) -> String {
    value.formatted(.percent.precision(.fractionLength(0)))
}

/// Percent readout. Keyboard digits replace the same caption in place; clicking does nothing.
struct VolumeReadout: View {
    let value: Float
    let buffer: String?
    var focused = false

    private var display: String {
        if let buffer { return buffer }
        return "\(Int(round(value * 100)))"
    }

    var body: some View {
        HStack(spacing: 0) {
            Text(display)
                .font(.caption.monospacedDigit())
                .foregroundStyle(buffer != nil || focused ? .primary : .secondary)
            Text("%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(buffer != nil || focused ? .primary : .secondary)
        }
        .padding(.horizontal, 5)
        .frame(height: 20)
        .frame(width: Layout.level - 4, alignment: .trailing)
        .accessibilityLabel("Volume")
        .accessibilityValue("\(display)%")
    }
}

private struct OthersCaption: View {
    let count: Int
    let collapsible: Bool
    let expanded: Bool
    let toggle: () -> Void

    var body: some View {
        if collapsible {
            Button(action: toggle) { label }
                .buttonStyle(.plain)
                .accessibilityLabel("Other apps, \(count)")
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                .accessibilityHint(expanded ? "Hide apps that aren't playing" : "Show apps that aren't playing")
        } else {
            label.accessibilityElement(children: .combine)
        }
    }

    private var label: some View {
        HStack(spacing: 6) {
            if collapsible {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .frame(width: 12)
            }
            Text(collapsible ? "Other apps" : "Not playing")
                .font(.system(size: 11, weight: .semibold))
            Text("\(count)")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.tertiary)
            Spacer(minLength: 0)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, Layout.inset + 2)
        .frame(height: Layout.caption)
        .contentShape(Rectangle())
    }
}

private struct AppRow: View {
    let app: AudioApp
    let store: MixerStore
    var dimmed = false
    var focused = false
    var percentBuffer: String?
    var eqOpen = false
    var onToggleEQ: () -> Void = {}
    @State private var hovering = false

    var body: some View {
        let settings = store.settings(for: app)
        let routeError = store.errors[app.id]
        VStack(alignment: .leading, spacing: 4) {
            row(settings, routeError: routeError)
            if EQFeature.surfaced && eqOpen {
                EQPanel(app: app, store: store, playing: app.isPlaying)
            }
        }
        .padding(.horizontal, Layout.inset + 2)
        .padding(.vertical, 3)
        .frame(minHeight: routeError == nil ? Layout.row : Layout.row + Layout.routeError)
        .background {
            if focused || hovering {
                RoundedRectangle(cornerRadius: Layout.tileRadius, style: .continuous)
                    .fill(.white.opacity(focused ? 0.14 : 0.08))
            }
        }
        .onHover { hovering = $0 }
    }

    /// Two lines, like Control Center's sound tiles: name and row actions on top, slider and percent
    /// below, so the slider keeps the full width. Transport sits with the name as one capsule.
    /// Output and the options menu stay on the trailing edge, away from mute and from skip.
    private func row(_ settings: AppSettings, routeError: String?) -> some View {
        HStack(spacing: 8) {
            muteButton(muted: settings.muted)
            VStack(alignment: .leading, spacing: Layout.lineGap) {
                HStack(spacing: 4) {
                    titleLine(settings)
                        .opacity(settings.muted ? 0.55 : 1)
                    if store.media.supports(app) {
                        MediaButtons(app: app, store: store, hovering: hovering || focused)
                            .padding(.leading, 2)
                    }
                    Spacer(minLength: 10)
                    eqButton(settings)
                    AppOutputButton(store: store, app: app)
                    AppOptionsMenu(app: app, settings: settings, store: store, hovering: hovering || focused)
                }
                .frame(height: Layout.line)
                HStack(spacing: 6) {
                    Slider(value: Binding(
                        get: { settings.volume },
                        set: { store.setVolume($0, for: app) }
                    ), in: 0...1) { editing in
                        if editing { store.sliderGrabbed(app) } else { store.sliderReleased(app) }
                    }
                    .controlSize(.small)
                    .tint(settings.muted || routeError != nil ? .gray : nil)
                    .dragOnlySlider()
                    .opacity(settings.muted || routeError != nil ? 0.55 : 1)
                    .accessibilityLabel("\(app.name) volume")
                    .accessibilityValue(levelDescription(settings))
                    RowLevelMeter(store: store, appID: app.id, muted: settings.muted)
                        .frame(width: 9, height: 18)
                    VolumeReadout(
                        value: settings.volume,
                        buffer: percentBuffer,
                        focused: focused
                    )
                }
                .frame(height: Layout.line)
                if let routeError {
                    Text(routeError)
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(routeError)
                }
            }
        }
    }

    private func titleLine(_ settings: AppSettings) -> some View {
        HStack(spacing: 4) {
            Text(app.name)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(dimmed ? .secondary : .primary)
                .lineLimit(1)
                .layoutPriority(1)
                .help(app.name)
            if settings.pinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Pinned")
            }
            if let uid = settings.deviceUID {
                let output = store.outputs.first { $0.uid == uid }
                Text(output?.name ?? "Disconnected")
                    .font(.system(size: 10))
                    .foregroundStyle(output == nil ? AnyShapeStyle(.orange) : AnyShapeStyle(.tertiary))
                    .lineLimit(1)
            }
            if settings.boost > 1 {
                Text("×\(Int(settings.boost))")
                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                    .foregroundStyle(.orange)
                    .help("Boosted \(Int(settings.boost))×")
            }
            if let error = store.errors[app.id] {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                    .help(error)
            }
        }
    }

    @ViewBuilder private func eqButton(_ settings: AppSettings) -> some View {
        if EQFeature.surfaced {
            eqControl(settings)
        }
    }

    private func eqControl(_ settings: AppSettings) -> some View {
        let active = settings.eq.affectsAudio
        return Button(action: onToggleEQ) {
            Image(systemName: "slider.vertical.3")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(active ? AnyShapeStyle(.orange) : AnyShapeStyle(eqOpen ? .primary : .secondary))
                .frame(width: 16, height: Layout.line)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .layoutPriority(2)
        .help(eqOpen ? "Hide equalizer" : "Equalizer")
        .accessibilityLabel(eqOpen ? "Hide equalizer for \(app.name)" : "Equalizer for \(app.name)")
        .accessibilityValue(active ? "On" : "Off")
    }

    /// Clicking the icon mutes, like Control Center. A badge shows the state (always when muted, on hover otherwise).
    private func muteButton(muted: Bool) -> some View {
        Button { store.toggleMute(app) } label: {
            Image(nsImage: Self.icon(for: app))
                .resizable()
                .interpolation(.high)
                .frame(width: Layout.icon, height: Layout.icon)
                .saturation(muted ? 0 : 1)
                .opacity(muted ? 0.6 : dimmed ? 0.8 : 1)
                .overlay(alignment: .bottomTrailing) {
                    if muted || hovering || focused {
                        Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 7, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 14, height: 14)
                            .background(Circle().fill(.black.opacity(0.7)))
                            .offset(x: 3, y: 3)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(muted ? "Unmute \(app.name)" : "Mute \(app.name)")
        .accessibilityLabel(muted ? "Unmute \(app.name)" : "Mute \(app.name)")
    }

    private func levelDescription(_ settings: AppSettings) -> String {
        let level = percent(settings.volume)
        let boosted = settings.boost > 1 ? "\(level), boosted \(Int(settings.boost)) times" : level
        return settings.muted ? "\(boosted), muted" : boosted
    }

    private static let icons: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 64
        return cache
    }()

    private static func icon(for app: AudioApp) -> NSImage {
        let key = app.id as NSString
        if let icon = icons.object(forKey: key) { return icon }
        let icon = (app.pid > 0 ? NSRunningApplication(processIdentifier: app.pid)?.icon : nil)
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.id).map {
                NSWorkspace.shared.icon(forFile: $0.path)
            }
        guard let icon else { return NSWorkspace.shared.icon(for: .application) }
        icons.setObject(icon, forKey: key)
        return icon
    }
}

/// Eight-segment peak meter. Draws itself, so a moving level does not rebuild the row.
/// No route (or the menu is closed): the slot stays blank so rows still line up.
private struct RowLevelMeter: NSViewRepresentable {
    let store: MixerStore
    let appID: String
    var muted = false

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PeakBars {
        let view = PeakBars()
        context.coordinator.view = view
        context.coordinator.store = store
        context.coordinator.appID = appID
        context.coordinator.muted = muted
        context.coordinator.start()
        return view
    }

    func updateNSView(_ view: PeakBars, context: Context) {
        context.coordinator.view = view
        context.coordinator.store = store
        context.coordinator.appID = appID
        context.coordinator.muted = muted
        context.coordinator.tick()
    }

    static func dismantleNSView(_ nsView: PeakBars, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor
    final class Coordinator {
        weak var view: PeakBars?
        weak var store: MixerStore?
        var appID = ""
        var muted = false
        private var timer: Timer?

        func start() {
            guard timer == nil else { return }
            let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            timer.tolerance = 1.0 / 60.0
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
            tick()
        }

        func tick() {
            guard let view, view.window?.isVisible == true else { return }
            view.render(level: store?.peak(for: appID), muted: muted)
        }

        func stop() {
            timer?.invalidate()
            timer = nil
        }
    }
}

/// -48, -36, -24, -18, -12, -8, -4, -1 dBFS, as linear amplitudes.
private enum PeakScale {
    static let thresholds: [Float] = [
        0.003981, 0.015849, 0.063096, 0.125893, 0.251189, 0.398107, 0.630957, 0.891251
    ]

    static func litCount(_ level: Float) -> Int {
        thresholds.reduce(0) { $0 + (level >= $1 ? 1 : 0) }
    }
}

private final class PeakBars: NSView {
    private var level: Float = 0
    private var muted = false
    private var hasRoute = false
    private var lit = -1

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    required init?(coder: NSCoder) { nil }

    override var isOpaque: Bool { false }

    func render(level: Float?, muted: Bool) {
        let route = level != nil
        let count = route ? PeakScale.litCount(level ?? 0) : -1
        guard route != hasRoute || count != lit || muted != self.muted else { return }
        hasRoute = route
        lit = count
        self.level = level ?? 0
        self.muted = muted
        needsDisplay = true
        setAccessibilityElement(route)
        if route {
            setAccessibilityLabel("Peak level")
            let value = count <= 0 ? "Silent" : (count >= PeakScale.thresholds.count ? "Hot" : "\(count) of \(PeakScale.thresholds.count)")
            setAccessibilityValue(value)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        dirtyRect.fill()
        guard hasRoute else { return }
        let count = PeakScale.thresholds.count
        let barHeight: CGFloat = 2.5
        let gap: CGFloat = 1
        let total = CGFloat(count) * barHeight + CGFloat(count - 1) * gap
        var y = (bounds.height - total) / 2
        let width = min(8, bounds.width)
        let x = (bounds.width - width) / 2
        for index in 0..<count {
            barColor(index, lit: level >= PeakScale.thresholds[index]).setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: y, width: width, height: barHeight),
                          xRadius: 0.5, yRadius: 0.5).fill()
            y += barHeight + gap
        }
    }

    private func barColor(_ index: Int, lit: Bool) -> NSColor {
        guard lit else { return .labelColor.withAlphaComponent(0.18) }
        if muted { return .secondaryLabelColor }
        switch index {
        case 7: return .systemRed
        case 6: return .systemOrange
        case 5: return .systemYellow
        default: return .systemGreen
        }
    }
}

/// Previous / play-pause / next as one capsule, so the three hits read as a single control.
private struct MediaButtons: View {
    let app: AudioApp
    let store: MixerStore
    let hovering: Bool

    var body: some View {
        let playing = store.media.isPlaying(app)
        HStack(spacing: 0) {
            button("backward.fill", label: "Previous track", prominent: false) {
                store.media.send(.previous, to: app)
            }
            button(playing ? "pause.fill" : "play.fill", label: playing ? "Pause" : "Play", prominent: true) {
                store.togglePlayback(app)
            }
            button("forward.fill", label: "Next track", prominent: false) {
                store.media.send(.next, to: app)
            }
        }
        .padding(.horizontal, 3)
        .background {
            Capsule(style: .continuous)
                .fill(.white.opacity(hovering ? 0.16 : 0.11))
        }
        .fixedSize()
        .layoutPriority(2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Playback, \(app.name)")
    }

    private func button(_ symbol: String, label: String, prominent: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: prominent ? 11 : 10, weight: .semibold))
                .foregroundStyle(hovering || prominent ? .primary : .secondary)
                .frame(width: prominent ? 22 : 20, height: Layout.line)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel("\(label), \(app.name)")
    }
}

/// Options that stay off the percent control: mute, boost, pin, ignore, reset.
private struct AppOptionsMenu: View {
    let app: AudioApp
    let settings: AppSettings
    let store: MixerStore
    let hovering: Bool

    var body: some View {
        MixerMenu(minWidth: 168, alignment: .leading) {
            MixerMenuGroup {
                MixerMenuRow(title: settings.muted ? "Unmute" : "Mute") {
                    store.toggleMute(app)
                }
            }
            MixerMenuGroup {
                MixerMenuSection(title: "Boost")
                ForEach(AppSettings.boostLevels, id: \.self) { level in
                    MixerMenuRow(
                        title: level == 1 ? "Off" : "\(Int(level))×",
                        checked: settings.boost == level,
                        kind: .choice
                    ) {
                        store.setBoost(level, for: app)
                    }
                }
            }
            MixerMenuGroup {
                MixerMenuRow(title: settings.pinned ? "Unpin" : "Pin") {
                    store.togglePin(app)
                }
                MixerMenuRow(title: "Ignore", enabled: !app.id.hasPrefix("pid:")) {
                    store.ignore(app)
                }
            }
            MixerMenuGroup {
                MixerMenuRow(title: "Reset to Defaults", enabled: !settings.isDefaultMix) {
                    store.reset(app)
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(hovering ? .primary : .secondary)
                .frame(width: 18, height: Layout.line)
                .contentShape(Rectangle())
        }
        .help("Boost, pin, ignore, and reset")
        .accessibilityLabel("\(app.name) options")
        .opacity(hovering ? 1 : 0.72)
    }
}

private struct PermissionBanner: View {
    let open: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text("Allow system audio recording to adjust app volume.")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open Privacy Settings", action: open)
                    .buttonStyle(.link)
                    .font(.callout)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private struct MixerFooter: View {
    @Bindable var store: MixerStore

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                settingsMenu
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Layout.inset + 2)
            .background {
                Button("Quit Apple Mix") { NSApp.terminate(nil) }
                    .keyboardShortcut("q", modifiers: .command)
                    .opacity(0)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
            if let error = store.loginError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8)
            }
        }
    }

    private var settingsMenu: some View {
        let attention = store.loginNeedsApproval || store.loginError != nil
        return MixerMenu(minWidth: 220, alignment: .leading, edge: .below) {
            MixerMenuGroup {
                MixerMenuRow(title: "Show Only Playing Apps", checked: store.showOnlyPlaying,
                             kind: .toggle, dismissOnClick: false) {
                    store.showOnlyPlaying.toggle()
                }
                MixerMenuRow(title: "Launch at Login", checked: store.launchAtLogin,
                             kind: .toggle, dismissOnClick: false) {
                    store.setLaunchAtLogin(!store.launchAtLogin)
                }
                if store.loginNeedsApproval {
                    MixerMenuRow(title: "Approve in Login Items…") {
                        SMAppService.openSystemSettingsLoginItems()
                    }
                }
            }
            if store.permissionNeeded {
                MixerMenuGroup {
                    MixerMenuRow(title: "Open Privacy Settings…") {
                        store.openAudioPrivacySettings()
                    }
                }
            }
            if !store.ignoredApps.isEmpty {
                MixerMenuGroup {
                    MixerMenuSection(title: "Ignored")
                    ForEach(store.ignoredApps) { info in
                        MixerMenuRow(title: "Stop Ignoring \(info.name)", symbol: "eye") {
                            store.unignore(info.key)
                        }
                    }
                }
            }
            MixerMenuGroup {
                MixerMenuRow(title: "Quit Apple Mix…") {
                    NSApp.terminate(nil)
                }
            }
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .overlay(alignment: .topTrailing) {
                    if attention {
                        Circle().fill(.orange).frame(width: 6, height: 6).offset(x: 2, y: -1)
                    }
                }
                .frame(width: Layout.icon, height: 22)
                .contentShape(Rectangle())
        }
        .help("Settings")
        .accessibilityLabel("Settings")
        .accessibilityValue(attention ? "Needs attention" : "")
    }
}
