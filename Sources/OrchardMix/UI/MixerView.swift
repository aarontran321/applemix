import AppKit
import OrchardMixCore
import ServiceManagement
import SwiftUI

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
    @FocusState private var menuFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Layout.rowGap) {
            OutputTile(store: store, percentBuffer: focused == .system ? percentBuffer : nil,
                       focused: keyboardEngaged && focused == .system)
            if store.permissionNeeded {
                PermissionBanner(open: store.openAudioPrivacySettings)
            }
            if store.callMicrophone.suggested {
                CallQualityBanner { store.callMicrophone.setEnabled(true) }
            }
            appList
            if !store.ignoredApps.isEmpty {
                ignoredCaption
            }
            MixerFooter(store: store)
        }
        .padding(Layout.panelInset)
        .frame(width: Layout.width)
        .glassPlate(.panel)
        .background(keyboardFocusAnchor)
        .onAppear {
            store.menuOpened()
            menuFocused = true
            resetKeyboard()
        }
        .onDisappear {
            store.menuClosed()
            MixerMenuPresenter.shared.dismiss()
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
    /// It fills the panel because a view with no size never gets focus here.
    private var keyboardFocusAnchor: some View {
        Color.clear
            .focusable()
            .focused($menuFocused)
            .focusEffectDisabled()
    }

    @ViewBuilder private var appList: some View {
        let all = store.rows
        let playing = all.filter { $0.app.isActive }
        let pinnedSilent = all.filter { !$0.app.isActive && store.isPinned($0.app) }
        let heldSilent = all.filter { !$0.app.isActive && !store.isPinned($0.app) && store.isHeld($0.app) }
        let others = all.filter { !$0.app.isActive && !store.isPinned($0.app) && !store.isHeld($0.app) }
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
            .padding(.horizontal, Layout.tilePadH)
            .padding(.vertical, Layout.tilePadV)
            .accessibilityElement(children: .combine)
        } else {
            let collapsible = !primary.isEmpty && !others.isEmpty
            let expanded = showOthers || !collapsible
            let visibleOthers = expanded ? others : []
            let openEQ = store.showEqualizer && (primary + visibleOthers).contains { $0.app.id == eqAppID }
            let eqExtra: CGFloat = openEQ ? Layout.eqPanel + Layout.snug : 0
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
                + (others.isEmpty ? 0 : Layout.caption + Layout.rowGap)
                + eqExtra
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: Layout.rowGap) {
                        ForEach(primary) { row in
                            AppRow(app: row.app, store: store,
                                   dimmed: !row.app.isActive,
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
                .onChange(of: eqAppID) { _, id in
                    // The list may already be at its full height, with the new panel below the fold.
                    guard let id else { return }
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo(MixerFocus.app(id))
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
            .padding(.horizontal, Layout.tilePadH)
            .contentShape(Rectangle())
        }
        .help("Ignored apps play at their normal volume")
        .accessibilityLabel("\(store.ignoredApps.count) ignored apps")
    }

    private func toggleEQ(_ id: String) {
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
        let playing = all.filter { $0.app.isActive }
        let pinnedSilent = all.filter { !$0.app.isActive && store.isPinned($0.app) }
        let heldSilent = all.filter { !$0.app.isActive && !store.isPinned($0.app) && store.isHeld($0.app) }
        let others = all.filter { !$0.app.isActive && !store.isPinned($0.app) && !store.isHeld($0.app) }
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

/// The system output: device, mute and volume. A view of its own, so its slider doesn't redraw the app list.
private struct OutputTile: View {
    let store: MixerStore
    let percentBuffer: String?
    let focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Layout.lineGap) {
            DeviceMenu(store: store)
            HStack(spacing: 0) {
                Button(action: store.toggleSystemMute) {
                    Image(systemName: MixerStore.speakerSymbol(volume: store.systemVolume, muted: store.systemMuted))
                        .font(Fonts.symbol)
                        .foregroundStyle(Ink.primary)
                        .legibleOnGlass()
                        .frame(width: Layout.lead, height: Layout.line)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, Layout.leadGap)
                .help(store.systemMuted ? "Unmute" : "Mute")
                .accessibilityLabel(store.systemMuted ? "Unmute system output" : "Mute system output")
                WarmVolumeSlider(
                    value: Binding(get: { store.systemVolume }, set: store.setSystemVolume),
                    muted: store.systemMuted
                )
                .accessibilityLabel("System volume")
                .accessibilityValue(percent(store.systemVolume))
                VolumeReadout(
                    value: store.systemVolume,
                    buffer: percentBuffer,
                    focused: focused
                )
            }
            .disabled(!store.canSetVolume)
            BluetoothStatus(bluetooth: store.bluetooth)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tile(focused: focused)
    }
}

func percent(_ value: Float) -> String {
    "\(Int(round(value * 100)))%"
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
            Text(verbatim: "\(display)%")
                .font(Fonts.level)
                .foregroundStyle(focused ? Ink.primary : Ink.secondary)
                .legibleOnGlass()
        }
        .frame(height: Layout.line)
        .frame(minWidth: Layout.level, alignment: .trailing)
        .fixedSize(horizontal: true, vertical: false)
        .lineLimit(1)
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
        HStack(spacing: Layout.leadGap) {
            if collapsible {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .frame(width: Layout.lead)
            }
            Text(collapsible ? "Other apps" : "Not playing")
                .font(.system(size: 11, weight: .semibold))
            Text("\(count)")
                .font(.system(size: 11).monospacedDigit())
            Spacer(minLength: 0)
        }
        .foregroundStyle(Ink.secondary)
        .legibleOnGlass()
        .padding(.horizontal, Layout.tilePadH)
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
        let settings = store.options(for: app)
        let routeError = store.errors[app.id]
        VStack(alignment: .leading, spacing: Layout.snug) {
            row(settings, routeError: routeError)
            if store.showEqualizer && eqOpen {
                EQPanel(app: app, store: store)
            }
        }
        .frame(minHeight: contentHeight(routeError), alignment: .top)
        .tile(hovering: hovering, focused: focused)
        .onHover { hovering = $0 }
    }

    private func contentHeight(_ routeError: String?) -> CGFloat {
        Layout.row - Layout.tilePadV * 2 + (routeError == nil ? 0 : Layout.routeError)
    }

    /// Two lines, like Control Center's sound tiles: name and row actions on top, slider and percent
    /// below, so the slider keeps the full width. Transport sits in a small pill on the right of the
    /// title row. Output and the options menu stay on the trailing edge, away from mute and from skip.
    private func row(_ settings: AppSettings, routeError: String?) -> some View {
        HStack(alignment: .top, spacing: Layout.leadGap) {
            VStack(spacing: Layout.lineGap) {
                muteButton(muted: settings.muted)
                    .frame(height: Layout.line)
                BoostButton(app: app, settings: settings, store: store, rowActive: hovering || focused)
            }
            .frame(width: Layout.lead)
            VStack(alignment: .leading, spacing: Layout.lineGap) {
                HStack(spacing: 4) {
                    titleLine(settings)
                        .opacity(settings.muted ? 0.55 : 1)
                    Spacer(minLength: Layout.tight)
                    if store.media.supports(app) {
                        MediaButtons(app: app, store: store, hovering: hovering || focused)
                    }
                    // No gap: their click areas already keep the icons apart.
                    HStack(spacing: 0) {
                        if store.showEqualizer {
                            EQButton(app: app, active: settings.eq.affectsAudio, open: eqOpen, toggle: onToggleEQ)
                        }
                        AppOutputButton(store: store, app: app)
                        AppOptionsMenu(app: app, settings: settings, store: store)
                    }
                }
                // Lines the dots up with the percent below, not the edge of their click area.
                .padding(.trailing, -5)
                .frame(height: Layout.line)
                LevelLine(app: app, store: store, disabled: routeError != nil,
                          percentBuffer: percentBuffer, focused: focused)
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
                .font(Fonts.title)
                .foregroundStyle(Color.white.opacity(dimmed ? 0.7 : 1))
                .legibleOnGlass()
                .lineLimit(1)
                .layoutPriority(1)
            if settings.pinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Pinned")
            } else if store.canDismiss(app) {
                DismissButton(app: app, store: store)
            }
            if let uid = settings.deviceUID {
                let output = store.outputs.first { $0.uid == uid }
                Text(output?.name ?? "Disconnected")
                    .font(.system(size: 10))
                    .foregroundStyle(output == nil ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
            }
            if let error = store.errors[app.id] {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                    .help(error)
            }
        }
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

/// Removes a quiet row. Always visible: things shown only on hover weren't found.
private struct DismissButton: View {
    let app: AudioApp
    let store: MixerStore
    @State private var hovering = false

    var body: some View {
        Button { store.dismiss(app) } label: {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(hovering ? Ink.primary : Ink.tertiary)
                .legibleOnGlass()
                .hoverLift(hovering)
                .frame(width: 16, height: Layout.line)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Remove until it plays again")
        .accessibilityLabel("Remove \(app.name) until it plays again")
    }
}

/// Slider and percent. The only part of a row that reads the level, so a drag redraws just this.
private struct LevelLine: View {
    let app: AudioApp
    let store: MixerStore
    let disabled: Bool
    let percentBuffer: String?
    let focused: Bool

    var body: some View {
        let settings = store.settings(for: app)
        HStack(spacing: 0) {
            WarmVolumeSlider(
                value: Binding(
                    get: { settings.volume },
                    set: { store.setVolume($0, for: app) }
                ),
                muted: settings.muted || disabled,
                onEditingChanged: { editing in
                    if editing { store.sliderGrabbed(app) } else { store.sliderReleased(app) }
                }
            )
            .accessibilityLabel("\(app.name) volume")
            .accessibilityValue(description(settings))
            VolumeReadout(value: settings.volume, buffer: percentBuffer, focused: focused)
        }
        .frame(height: Layout.line)
    }

    private func description(_ settings: AppSettings) -> String {
        let level = percent(settings.volume)
        let boosted = settings.boost > 1 ? "\(level), boosted \(Int(settings.boost)) times" : level
        return settings.muted ? "\(boosted), muted" : boosted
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
            button("backward.end.fill", label: "Previous track", prominent: false) {
                store.media.send(.previous, to: app)
            }
            button(playing ? "pause.fill" : "play.fill", label: playing ? "Pause" : "Play", prominent: true) {
                store.togglePlayback(app)
            }
            button("forward.end.fill", label: "Next track", prominent: false) {
                store.media.send(.next, to: app)
            }
        }
        .padding(.horizontal, Layout.hair)
        .background {
            Gloss(shape: Capsule(), fill: Ink.chip)
        }
        .fixedSize()
        .layoutPriority(2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Playback, \(app.name)")
    }

    private func button(_ symbol: String, label: String, prominent: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: prominent ? 11 : 9, weight: .semibold))
                .foregroundStyle(hovering || prominent ? Ink.primary : Ink.secondary)
                .frame(width: 20, height: Layout.line)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel("\(label), \(app.name)")
    }
}

/// The boost level, under the icon and beside the slider it multiplies. A click steps through the levels.
/// It stays as a faint 1× when boost is off: shown only on hover, nobody found it.
private struct BoostButton: View {
    let app: AudioApp
    let settings: AppSettings
    let store: MixerStore
    let rowActive: Bool
    @State private var hovering = false

    var body: some View {
        let boosted = settings.boost > 1
        let next = settings.nextBoost
        Button { store.setBoost(next, for: app) } label: {
            Text("\(Int(settings.boost))×")
                .font(Fonts.boost)
                .foregroundStyle(boosted ? Color.orange : hovering ? Ink.primary : rowActive ? Ink.secondary : Ink.tertiary)
                .legibleOnGlass()
                .fixedSize()
                .opacity(settings.muted ? 0.55 : 1)
                .hoverLift(hovering)
                .frame(width: Layout.boostWidth, height: Layout.boostHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .frame(width: Layout.lead, height: Layout.line)
        .help("Boost: click for \(next > 1 ? "\(Int(next))×" : "off")")
        .accessibilityLabel("Boost for \(app.name)")
        .accessibilityValue(boosted ? "\(Int(settings.boost)) times" : "Off")
    }
}

/// What the row has no control for. Mute is the icon and boost is the number under it, so neither is repeated here.
private struct AppOptionsMenu: View {
    let app: AudioApp
    let settings: AppSettings
    let store: MixerStore
    @State private var hoveringButton = false

    var body: some View {
        MixerMenu(minWidth: 190, alignment: .trailing) {
            MixerMenuGroup {
                MixerMenuRow(title: settings.pinned ? "Unpin" : "Pin", symbol: settings.pinned ? "pin.slash" : "pin") {
                    store.togglePin(app)
                }
                MixerMenuRow(title: "Ignore", symbol: "eye.slash", enabled: !app.id.hasPrefix("pid:")) {
                    store.ignore(app)
                }
                MixerMenuRow(title: "Reset to Defaults", symbol: "arrow.counterclockwise", enabled: !store.settings(for: app).isDefaultMix) {
                    store.reset(app)
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .foregroundStyle(hoveringButton ? Ink.primary : Ink.tertiary)
                .rowButton(hovering: hoveringButton)
        }
        .onHover { hoveringButton = $0 }
        .help("Pin, ignore, and reset")
        .accessibilityLabel("\(app.name) options")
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
        .padding(Layout.tilePadH)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous))
    }
}

/// Shown while a Bluetooth microphone is holding the headphones at call quality.
private struct CallQualityBanner: View {
    let useMacMicrophone: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "waveform.badge.mic")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text("Your headphones' microphone is on, so everything plays at call quality.")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Use Mac Microphone", action: useMacMicrophone)
                    .buttonStyle(.link)
                    .font(.callout)
            }
        }
        .padding(Layout.tilePadH)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { Gloss(shape: RoundedRectangle(cornerRadius: Radius.tile, style: .continuous), fill: Ink.tile) }
    }
}

private struct MixerFooter: View {
    @Bindable var store: MixerStore
    @State private var hoveringGear = false
    private static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    private static let releases = URL(string: "https://github.com/aarontran321/orchardmix/releases")!

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                settingsMenu
                Spacer(minLength: 0)
            }
            // Centres the gear on the leading column.
            .padding(.leading, Layout.tilePadH - (Layout.footerButton - Layout.lead) / 2)
            .background {
                Button("Quit OrchardMix") { NSApp.terminate(nil) }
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
                MixerMenuRow(title: "Show Only Playing Apps", symbol: "play.circle", checked: store.showOnlyPlaying,
                             kind: .toggle, dismissOnClick: false) {
                    store.showOnlyPlaying.toggle()
                }
                MixerMenuRow(title: "Equalizer", symbol: "slider.vertical.3", checked: store.showEqualizer,
                             kind: .toggle, dismissOnClick: false) {
                    store.showEqualizer.toggle()
                }
                MixerMenuRow(title: "Launch at Login", symbol: "power", checked: store.launchAtLogin,
                             kind: .toggle, dismissOnClick: false) {
                    store.toggleLaunchAtLogin()
                }
                if store.callMicrophone.available || store.callMicrophone.enabled {
                    MixerMenuRow(title: "Use Mac Mic with Bluetooth", symbol: "mic", checked: store.callMicrophone.enabled,
                                 kind: .toggle, dismissOnClick: false) {
                        store.callMicrophone.setEnabled(!store.callMicrophone.enabled)
                    }
                }
                if store.loginNeedsApproval {
                    MixerMenuRow(title: "Approve in Login Items…", symbol: "exclamationmark.circle") {
                        SMAppService.openSystemSettingsLoginItems()
                    }
                }
            }
            if store.permissionNeeded {
                MixerMenuGroup {
                    MixerMenuRow(title: "Open Privacy Settings…", symbol: "hand.raised") {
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
                // Opens in the browser, so the app itself stays offline.
                if let version = Self.version {
                    MixerMenuRow(title: "Version \(version)", symbol: "info.circle") {
                        NSWorkspace.shared.open(Self.releases)
                    }
                    .help("See all versions on GitHub")
                }
                MixerMenuRow(title: "Quit OrchardMix…", symbol: "xmark.circle") {
                    NSApp.terminate(nil)
                }
            }
        } label: {
            Image(systemName: "gearshape.fill")
                .font(Fonts.symbol)
                .foregroundStyle(hoveringGear ? Ink.primary : Ink.tertiary)
                .legibleOnGlass()
                .overlay(alignment: .topTrailing) {
                    if attention {
                        Circle().fill(.orange).frame(width: 6, height: 6).offset(x: 2, y: -1)
                    }
                }
                .hoverLift(hoveringGear)
                .frame(width: Layout.footerButton, height: Layout.footerButton)
                .contentShape(Rectangle())
        }
        .onHover { hoveringGear = $0 }
        .help("Settings")
        .accessibilityLabel("Settings")
        .accessibilityValue(attention ? "Needs attention" : "")
    }
}
