import ServiceManagement
import SwiftUI

/// Shared metrics. Every leading glyph (device chip, system speaker, app icons, gear) sits in an
/// `icon`-wide column at the same x, so the menu reads as one aligned list.
enum Layout {
    static let width: CGFloat = 312
    static let icon: CGFloat = 26
    static let inset: CGFloat = 6
    static let row: CGFloat = 44
    static let caption: CGFloat = 26
    static let maxList: CGFloat = 6 * row + caption
    static let level: CGFloat = 44
}

struct MixerView: View {
    let store: MixerStore
    @State private var showOthers = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if store.permissionNeeded {
                PermissionBanner(open: store.openAudioPrivacySettings)
            }
            appList
            Divider()
            MixerFooter(store: store)
        }
        .padding(12)
        .frame(width: Layout.width)
        .onAppear(perform: store.menuOpened)
        .onChange(of: store.outputs) { store.bluetooth.refresh() }
        .onReceive(BluetoothDevices.powerChanges) { _ in store.bluetooth.refresh() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            DeviceMenu(store: store)
            HStack(spacing: 8) {
                Button(action: store.toggleSystemMute) {
                    Image(systemName: MixerStore.speakerSymbol(volume: store.systemVolume, muted: store.systemMuted))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(width: Layout.icon, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(store.systemMuted ? "Unmute" : "Mute")
                .accessibilityLabel(store.systemMuted ? "Unmute system output" : "Mute system output")
                Slider(value: Binding(get: { store.systemVolume }, set: store.setSystemVolume), in: 0...1)
                    .controlSize(.small)
                    .tint(store.systemMuted ? .gray : nil)
                    .accessibilityLabel("System volume")
                    .accessibilityValue(percent(store.systemVolume))
                Text(percent(store.systemVolume))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: Layout.level - 8, alignment: .trailing)
                    .padding(.trailing, 8)
                    .accessibilityHidden(true)
            }
            .disabled(!store.canSetVolume)
            BluetoothStatus(bluetooth: store.bluetooth)
        }
        .padding(Layout.inset)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder private var appList: some View {
        let rows = store.rows
        let playing = rows.filter(\.isPlaying)
        let others = rows.filter { !$0.isPlaying }
        if rows.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "speaker.wave.2")
                    .font(.title2)
                    .foregroundStyle(.tertiary)
                Text("No apps are playing audio")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 72)
            .accessibilityElement(children: .combine)
        } else {
            // With nothing playing, the other apps are the whole list: show them, no disclosure.
            let collapsible = !playing.isEmpty
            let expanded = showOthers || !collapsible
            let height = CGFloat(playing.count) * Layout.row
                + (others.isEmpty ? 0 : Layout.caption + (expanded ? CGFloat(others.count) * Layout.row : 0))
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(playing) { app in
                        AppRow(app: app, store: store)
                    }
                    if !others.isEmpty {
                        OthersCaption(count: others.count, collapsible: collapsible, expanded: expanded) {
                            showOthers.toggle()
                        }
                        if expanded {
                            ForEach(others) { app in
                                AppRow(app: app, store: store, dimmed: true)
                            }
                        }
                    }
                }
            }
            .frame(height: min(height, Layout.maxList))
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

func percent(_ value: Float) -> String {
    value.formatted(.percent.precision(.fractionLength(0)))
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
    @State private var hovering = false

    var body: some View {
        let settings = store.settings(for: app)
        HStack(spacing: 8) {
            muteButton(muted: settings.muted)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(app.name)
                        .font(.system(size: 13))
                        .foregroundStyle(dimmed ? .secondary : .primary)
                        .lineLimit(1)
                        .help(app.name)
                    indicators(settings)
                    Spacer(minLength: 0)
                }
                Slider(value: Binding(get: { settings.volume }, set: { store.setVolume($0, for: app) }), in: 0...1)
                    .controlSize(.small)
                    .tint(settings.muted ? .gray : nil)
                    .accessibilityLabel("\(app.name) volume")
                    .accessibilityValue(levelDescription(settings))
            }
            .opacity(settings.muted ? 0.55 : 1)
            AppOptionsMenu(app: app, settings: settings, store: store, hovering: hovering)
        }
        .padding(.leading, Layout.inset)
        .frame(height: Layout.row)
        .background(hovering ? AnyShapeStyle(.quaternary.opacity(0.6)) : AnyShapeStyle(.clear),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { hovering = $0 }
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
                    if muted || hovering {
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

    /// Compact marks for non-default state only; the controls themselves live in the options menu.
    @ViewBuilder private func indicators(_ settings: AppSettings) -> some View {
        if settings.boost > 1 {
            Text("×\(Int(settings.boost))")
                .font(.system(size: 10, weight: .bold).monospacedDigit())
                .foregroundStyle(.orange)
                .padding(.horizontal, 4)
                .frame(height: 14)
                .background(.orange.opacity(0.15), in: Capsule())
                .help("Boosted \(Int(settings.boost))×")
                .accessibilityLabel("Boosted \(Int(settings.boost)) times")
        }
        if let uid = settings.deviceUID {
            let output = store.outputs.first { $0.uid == uid }
            Image(systemName: output?.symbol ?? "airplayaudio")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(output == nil ? AnyShapeStyle(.orange) : AnyShapeStyle(.tint))
                .help("Plays through \(output?.name ?? "a disconnected output")")
                .accessibilityLabel("Plays through \(output?.name ?? "a disconnected output")")
        }
        if let error = store.errors[app.id] {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10))
                .foregroundStyle(.orange)
                .help(error)
                .accessibilityLabel(error)
        }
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
        let icon = NSRunningApplication(processIdentifier: app.pid)?.icon
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.id).map {
                NSWorkspace.shared.icon(forFile: $0.path)
            }
        guard let icon else { return NSWorkspace.shared.icon(for: .application) }
        icons.setObject(icon, forKey: key)
        return icon
    }
}

/// The percentage doubles as the row's options button: mute, boost, output, reset.
private struct AppOptionsMenu: View {
    let app: AudioApp
    let settings: AppSettings
    let store: MixerStore
    let hovering: Bool

    var body: some View {
        Menu {
            Button(settings.muted ? "Unmute" : "Mute") { store.toggleMute(app) }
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
            AppOutputPicker(store: store, app: app)
            Divider()
            Button("Reset to Defaults") { store.reset(app) }
                .disabled(settings == AppSettings())
        } label: {
            HStack(spacing: 2) {
                Text(percent(settings.volume))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(hovering ? .primary : .secondary)
                if hovering {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 5)
            .frame(height: 20)
            .background(hovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: Capsule())
            .frame(width: Layout.level, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .padding(.trailing, 8)
        .help("Boost, output, and reset")
        .accessibilityLabel("\(app.name) options")
        .accessibilityValue(percent(settings.volume))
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
