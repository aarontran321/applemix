import ServiceManagement
import SwiftUI

/// Shared metrics. Every leading glyph (device chip, system speaker, app icons, gear) sits in an
/// `icon`-wide column at the same x, so the menu reads as one aligned list.
enum Layout {
    static let width: CGFloat = 340
    static let icon: CGFloat = 26
    static let inset: CGFloat = 6
    static let row: CGFloat = 44
    static let caption: CGFloat = 26
    static let maxList: CGFloat = 6 * row + caption
    static let level: CGFloat = 44
    static let volumeStep: Float = 0.05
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
    @FocusState private var menuFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if store.permissionNeeded {
                PermissionBanner(
                    denied: store.capturePermission == .denied,
                    request: store.requestAudioPermission,
                    open: store.openAudioPrivacySettings
                )
            }
            HStack {
                Text("Apps")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                Spacer(minLength: 0)
                if !store.ignoredApps.isEmpty {
                    Text("\(store.ignoredApps.count) ignored")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, Layout.inset + 2)
            appList
            if !store.ignoredApps.isEmpty {
                ignoredCaption
            }
            Divider()
            MixerFooter(store: store)
        }
        .padding(12)
        .frame(width: Layout.width)
        .background(keyboardFocusAnchor)
        .onAppear {
            store.menuOpened()
            menuFocused = true
            resetKeyboard()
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
                let systemMuted = AppSettings.showsMuted(volume: store.systemVolume, muted: store.systemMuted)
                Button(action: store.toggleSystemMute) {
                    Image(systemName: MixerStore.speakerSymbol(volume: store.systemVolume, muted: store.systemMuted))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(width: Layout.icon, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(systemMuted ? "Unmute" : "Mute")
                .accessibilityLabel(systemMuted ? "Unmute system output" : "Mute system output")
                Slider(value: Binding(get: { store.systemVolume }, set: store.setSystemVolume), in: 0...1)
                    .controlSize(.small)
                    .tint(systemMuted ? .gray : nil)
                    .scrollWheelVolume(get: { store.systemVolume }, set: store.setSystemVolume)
                    .accessibilityLabel("System volume")
                    .accessibilityValue(percent(store.systemVolume))
                EditablePercentage(
                    value: store.systemVolume,
                    buffer: focused == .system ? percentBuffer : nil,
                    focused: keyboardEngaged && focused == .system,
                    onCommit: { store.setSystemVolume(Float($0) / 100) }
                )
            }
            .padding(4)
            .background(keyboardEngaged && focused == .system
                        ? AnyShapeStyle(.quaternary.opacity(0.7))
                        : AnyShapeStyle(.clear),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .disabled(!store.canSetVolume)
            BluetoothStatus(bluetooth: store.bluetooth)
        }
        .padding(Layout.inset)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder private var appList: some View {
        let all = store.rows
        let playing = all.filter { $0.app.isPlaying }
        let pinnedSilent = all.filter { !$0.app.isPlaying && store.isPinned($0.app) }
        let others = all.filter { !$0.app.isPlaying && !store.isPinned($0.app) }
        let primary = playing + pinnedSilent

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
            let height = CGFloat(primary.count + visibleOthers.count) * Layout.row
                + (others.isEmpty || !collapsible ? 0 : Layout.caption)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(primary) { row in
                            AppRow(app: row.app, store: store,
                                   dimmed: !row.app.isPlaying,
                                   focused: keyboardEngaged && focused == .app(row.app.id),
                                   percentBuffer: focused == .app(row.app.id) ? percentBuffer : nil)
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
                                           percentBuffer: focused == .app(row.app.id) ? percentBuffer : nil)
                                        .id(MixerFocus.app(row.app.id))
                                }
                            }
                        }
                    }
                }
                .frame(height: min(height, Layout.maxList))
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
        Menu {
            ForEach(store.ignoredApps) { info in
                Button("Stop Ignoring \(info.name)") { store.unignore(info.key) }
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
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help("Ignored apps play at their normal volume")
        .accessibilityLabel("\(store.ignoredApps.count) ignored apps")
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
        let others = all.filter { !$0.app.isPlaying && !store.isPinned($0.app) }
        let showExtra = showOthers || playing.isEmpty && pinnedSilent.isEmpty
        for row in playing + pinnedSilent {
            order.append(.app(row.app.id))
        }
        if showExtra {
            for row in others { order.append(.app(row.app.id)) }
        }
        return order
    }

    private func handleKey(_ keyPress: KeyPress) -> KeyPress.Result {
        if NSApp.keyWindow?.firstResponder is NSTextView { return .ignored }

        if percentBuffer != nil {
            return handlePercentEntry(keyPress)
        }

        let digit = digitSeed(keyPress)
        let isM = keyPress.key == KeyEquivalent("m") || keyPress.characters.lowercased() == "m"
        let recognized: Bool = {
            switch keyPress.key {
            case .upArrow, .downArrow, .leftArrow, .rightArrow: return true
            default: return isM || digit != nil
            }
        }()

        let order = focusOrder
        var target = focused
        let woke: Bool
        if !keyboardEngaged && recognized {
            keyboardEngaged = true
            target = order.first
            focused = target
            woke = true
        } else {
            woke = false
        }

        switch keyPress.key {
        case .upArrow:
            if woke { return target == nil ? .ignored : .handled }
            guard let target, let index = order.firstIndex(of: target), index > 0 else { return .ignored }
            focused = order[index - 1]
            return .handled
        case .downArrow:
            if woke { return target == nil ? .ignored : .handled }
            guard let target, let index = order.firstIndex(of: target), index + 1 < order.count else { return .ignored }
            focused = order[index + 1]
            return .handled
        case .leftArrow:
            return adjustFocusedVolume(direction: -1, shift: keyPress.modifiers.contains(.shift), target: target)
        case .rightArrow:
            return adjustFocusedVolume(direction: +1, shift: keyPress.modifiers.contains(.shift), target: target)
        default:
            if let digit, keyPress.phase == .down, target != nil {
                percentBuffer = digit
                return .handled
            }
            return isM ? toggleFocusedMute(target) : .ignored
        }
    }

    private func handlePercentEntry(_ keyPress: KeyPress) -> KeyPress.Result {
        if keyPress.characters == "\u{7f}" || keyPress.key == .delete {
            let next = String((percentBuffer ?? "").dropLast())
            percentBuffer = next.isEmpty ? nil : next
            return .handled
        }
        switch keyPress.key {
        case .return:
            commitPercentBuffer()
            return .handled
        case .escape:
            percentBuffer = nil
            return .handled
        default:
            if let digit = digitSeed(keyPress), keyPress.phase == .down {
                let current = percentBuffer ?? ""
                if current.count < 3 { percentBuffer = current + digit }
            }
            return .handled
        }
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

    private func digitSeed(_ keyPress: KeyPress) -> String? {
        guard keyPress.modifiers.intersection([.command, .control, .option]).isEmpty,
              keyPress.characters.count == 1,
              let ch = keyPress.characters.first,
              ("0"..."9").contains(ch) else { return nil }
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

/// Click-to-type percentage. When `buffer` is set (keyboard digit entry), shows that instead.
struct EditablePercentage: View {
    let value: Float
    let buffer: String?
    var focused = false
    let onCommit: (Int) -> Void

    @State private var editing = false
    @State private var text = ""
    @State private var hovering = false
    @FocusState private var fieldFocused: Bool

    private var display: String {
        if let buffer { return buffer }
        if editing { return text }
        return "\(Int(round(value * 100)))"
    }

    var body: some View {
        HStack(spacing: 0) {
            if editing && buffer == nil {
                TextField("", text: $text)
                    .textFieldStyle(.plain)
                    .font(.caption.monospacedDigit())
                    .multilineTextAlignment(.trailing)
                    .focused($fieldFocused)
                    .onSubmit { commitField() }
                    .onExitCommand { editing = false }
                    .frame(width: 28)
            } else {
                Text(display)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(buffer != nil || focused ? .primary : hovering ? .primary : .secondary)
            }
            Text("%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(buffer != nil || focused ? .primary : .secondary)
        }
        .padding(.horizontal, 5)
        .frame(height: 20)
        .frame(width: Layout.level - 4, alignment: .trailing)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(buffer != nil || editing ? Color.accentColor.opacity(0.12)
                      : hovering ? Color.primary.opacity(0.06) : .clear)
        )
        .contentShape(Rectangle())
        .onTapGesture { startEditing() }
        .onHover { hovering = $0 }
        .help("Click to type a volume percent")
        .accessibilityLabel("Volume percentage")
        .accessibilityValue("\(display)%")
        .accessibilityAddTraits(.isButton)
    }

    private func startEditing() {
        text = "\(Int(round(value * 100)))"
        editing = true
        fieldFocused = true
    }

    private func commitField() {
        if let value = Int(text), (0...100).contains(value) {
            onCommit(value)
        }
        editing = false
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
        HStack(spacing: 4) {
            if collapsible {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 10)
            }
            Text(collapsible ? "Other apps" : "Not playing")
                .font(.caption.weight(.semibold))
            Text("\(count)")
                .font(.caption.monospacedDigit())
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
    @State private var hovering = false
    @State private var iconHovering = false
    @State private var pointingHand = false

    var body: some View {
        let settings = store.settings(for: app)
        let muted = AppSettings.showsMuted(volume: settings.volume, muted: settings.muted)
        HStack(spacing: 4) {
            appIcon
            muteControl(showMuted: muted)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(app.name)
                        .font(.system(size: 13))
                        .foregroundStyle(dimmed ? .secondary : .primary)
                        .lineLimit(1)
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
                            .font(.system(size: 9))
                            .foregroundStyle(output == nil ? AnyShapeStyle(.orange) : AnyShapeStyle(.tertiary))
                            .lineLimit(1)
                    }
                    if let error = store.errors[app.id] {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                            .help(error)
                    }
                    Spacer(minLength: 0)
                }
                Slider(value: Binding(
                    get: { store.settings(for: app).volume },
                    set: { store.setVolume($0, for: app) }
                ), in: 0...1)
                .controlSize(.small)
                .tint(muted ? .gray : nil)
                .scrollWheelVolume(
                    get: { store.settings(for: app).volume },
                    set: { store.setVolume($0, for: app) }
                )
                .accessibilityLabel("\(app.name) volume")
                .accessibilityValue(levelDescription(settings))
            }
            .opacity(muted ? 0.55 : 1)
            EditablePercentage(
                value: settings.volume,
                buffer: percentBuffer,
                focused: focused,
                onCommit: { store.setVolume(Float($0) / 100, for: app) }
            )
            BoostChevrons(boost: settings.boost) { store.cycleBoost(for: app) }
            AppOutputButton(store: store, app: app)
            AppOptionsMenu(app: app, settings: settings, store: store, hovering: hovering || focused)
        }
        .padding(.leading, Layout.inset)
        .padding(.trailing, 4)
        .frame(height: Layout.row)
        .background(focused || hovering ? AnyShapeStyle(.quaternary.opacity(0.6)) : AnyShapeStyle(.clear),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { hovering = $0 }
    }

    /// The icon opens the app. Mute is the speaker button beside it.
    private var appIcon: some View {
        Button { store.open(app) } label: {
            Image(nsImage: Self.icon(for: app))
                .resizable()
                .interpolation(.high)
                .frame(width: Layout.icon, height: Layout.icon)
                .opacity(iconHovering ? 0.7 : dimmed ? 0.85 : 1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            iconHovering = inside
            if inside, !pointingHand {
                NSCursor.pointingHand.push()
                pointingHand = true
            } else if !inside, pointingHand {
                NSCursor.pop()
                pointingHand = false
            }
        }
        .onDisappear {
            if pointingHand {
                NSCursor.pop()
                pointingHand = false
            }
        }
        .help("Open \(app.name)")
        .accessibilityLabel("Open \(app.name)")
    }

    private func muteControl(showMuted: Bool) -> some View {
        Button { store.toggleMute(app) } label: {
            Image(systemName: showMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 16, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(showMuted ? "Unmute \(app.name)" : "Mute \(app.name)")
        .accessibilityLabel(showMuted ? "Unmute \(app.name)" : "Mute \(app.name)")
    }

    private func levelDescription(_ settings: AppSettings) -> String {
        let level = percent(settings.volume)
        let boosted = settings.boost > 1 ? "\(level), boosted \(Int(settings.boost)) times" : level
        return AppSettings.showsMuted(volume: settings.volume, muted: settings.muted) ? "\(boosted), muted" : boosted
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

/// Options that stay off the percent control: mute, boost, pin, ignore, reset.
private struct AppOptionsMenu: View {
    let app: AudioApp
    let settings: AppSettings
    let store: MixerStore
    let hovering: Bool

    var body: some View {
        Menu {
            let showMuted = AppSettings.showsMuted(volume: settings.volume, muted: settings.muted)
            Button(showMuted ? "Unmute" : "Mute") { store.toggleMute(app) }
            Section("Boost") {
                Picker("Boost", selection: Binding(get: { settings.boost }, set: { store.setBoost($0, for: app) })) {
                    ForEach(AppSettings.boostLevels, id: \.self) { level in
                        Text(level == 1 ? "Off" : "\(Int(level))×").tag(level)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            Divider()
            Button(settings.pinned ? "Unpin" : "Pin") { store.togglePin(app) }
            Button("Ignore") { store.ignore(app) }
                .disabled(app.id.hasPrefix("pid:"))
            Divider()
            Button("Reset to Defaults") { store.reset(app) }
                .disabled(settings.isDefaultMix)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(hovering ? .primary : .secondary)
                .frame(width: 18, height: 22)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help("Boost, pin, ignore, and reset")
        .accessibilityLabel("\(app.name) options")
        .opacity(hovering ? 1 : 0.55)
    }
}

private struct PermissionBanner: View {
    let denied: Bool
    let request: () -> Void
    let open: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 6) {
                Text("Allow system audio recording to adjust app volume.")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                if denied {
                    Text("Turn on Screen & System Audio Recording for AppleMix.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("Grant Access", action: request)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityHint("Requests System Audio Recording permission")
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

/// Three chevrons on the row. Lit count is 0/1/2/3 for 1×/2×/3×/4×. One click cycles.
private struct BoostChevrons: View {
    let boost: Float
    let action: () -> Void
    @State private var hovering = false

    private var litCount: Int {
        switch Int(boost.rounded()) {
        case 2: 1
        case 3: 2
        case 4: 3
        default: 0
        }
    }

    private var label: String {
        let level = max(1, min(4, Int(boost.rounded())))
        return "\(level)×"
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: -3) {
                ForEach((0..<3).reversed(), id: \.self) { index in
                    Image(systemName: "chevron.compact.up")
                        .font(.system(size: 9, weight: .heavy))
                        .foregroundStyle(index < litCount
                                         ? AnyShapeStyle(.orange)
                                         : AnyShapeStyle(.primary.opacity(hovering ? 0.35 : 0.18)))
                }
            }
            .frame(width: 16, height: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Volume boost: \(label)")
        .accessibilityLabel("Volume boost")
        .accessibilityValue(label)
        .accessibilityHint("Cycles 1×, 2×, 3×, and 4×")
        .animation(.snappy(duration: 0.15), value: litCount)
    }
}

private struct MixerFooter: View {
    @Bindable var store: MixerStore

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                settingsMenu
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
                    .buttonStyle(.plain)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .keyboardShortcut("q", modifiers: .command)
                    .help("Quit AppleMix (⌘Q)")
                    .accessibilityLabel("Quit AppleMix")
                    .padding(.trailing, Layout.inset + 2)
            }
            if let error = store.loginError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Layout.inset)
            }
        }
    }

    private var settingsMenu: some View {
        let attention = store.loginNeedsApproval || store.loginError != nil
        return Menu {
            Toggle("Show Only Playing Apps", isOn: $store.showOnlyPlaying)
            Toggle("Launch at Login", isOn: Binding(get: { store.launchAtLogin },
                                                   set: { store.setLaunchAtLogin($0) }))
            if store.loginNeedsApproval {
                Button("Approve in Login Items…") { SMAppService.openSystemSettingsLoginItems() }
            }
            if store.permissionNeeded {
                Divider()
                Button("Open Privacy Settings…", action: store.openAudioPrivacySettings)
            }
            if !store.ignoredApps.isEmpty {
                Divider()
                ForEach(store.ignoredApps) { info in
                    Button("Stop Ignoring \(info.name)") { store.unignore(info.key) }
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
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .padding(.leading, Layout.inset)
        .help("Settings")
        .accessibilityLabel("Settings")
        .accessibilityValue(attention ? "Needs attention" : "")
    }
}
