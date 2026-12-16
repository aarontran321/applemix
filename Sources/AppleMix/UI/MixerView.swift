import ServiceManagement
import SwiftUI

struct MixerView: View {
    let store: MixerStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                OutputMenu(store: store)
                VolumeControl(name: "System", volume: store.systemVolume, muted: store.systemMuted,
                              setVolume: store.setSystemVolume, toggleMute: store.toggleSystemMute)
                    .disabled(!store.canSetVolume)
                BluetoothSection(bluetooth: store.bluetooth)
            }
            Divider()
            if store.permissionNeeded {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Allow system audio recording to adjust app volume.")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Open Privacy Settings", action: store.openAudioPrivacySettings)
                        .buttonStyle(.link)
                }
            }
            appList
            Divider()
            MixerFooter(store: store)
        }
        .padding(14)
        .frame(width: 310)
        .onAppear(perform: store.menuOpened)
        .onChange(of: store.outputs) { store.bluetooth.refresh() }
        .onReceive(BluetoothDevices.powerChanges) { _ in store.bluetooth.refresh() }
    }

    @ViewBuilder private var appList: some View {
        let rows = store.rows
        if rows.isEmpty {
            Text("No apps are playing audio")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 48)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { app in
                        AppRow(app: app, store: store)
                            .frame(height: 56)
                    }
                }
            }
            .frame(height: CGFloat(min(rows.count, 6)) * 56)
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

private struct AppRow: View {
    let app: AudioApp
    let store: MixerStore

    var body: some View {
        let settings = store.settings(for: app)
        HStack(spacing: 9) {
            Image(nsImage: Self.icon(for: app))
                .resizable()
                .frame(width: 30, height: 30)
                .accessibilityHidden(true)
            VStack(spacing: 3) {
                HStack(spacing: 6) {
                    Text(app.name)
                        .lineLimit(1)
                        .help(app.name)
                    if app.isPlaying {
                        Image(systemName: "waveform")
                            .font(.caption)
                            .foregroundStyle(.tint)
                            .accessibilityLabel("Playing")
                    }
                    if let error = store.errors[app.id] {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .help(error)
                            .accessibilityLabel(error)
                    }
                    Spacer(minLength: 0)
                    if settings != AppSettings() {
                        Button { store.reset(app) } label: {
                            Image(systemName: "arrow.counterclockwise")
                                .frame(width: 20, height: 16)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Reset to 100%, unmute, remove boost, and use system default")
                        .accessibilityLabel("Reset \(app.name) volume, mute, boost, and output")
                    }
                    boostButton(settings.boost)
                    OutputMenu(store: store, app: app)
                        .frame(width: 22, height: 20)
                }
                VolumeControl(name: app.name, volume: settings.volume, muted: settings.muted, boost: settings.boost,
                              setVolume: { store.setVolume($0, for: app) },
                              toggleMute: { store.toggleMute(app) })
            }
        }
        .opacity(settings.muted ? 0.6 : 1)
    }

    private func boostButton(_ boost: Float) -> some View {
        let color = boost > 1 ? Color.orange : Color.secondary
        let next = AppSettings.boostLevels.first { $0 > boost } ?? 1
        return Button { store.setBoost(next, for: app) } label: {
            Text("\(Int(boost))×")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(color)
                .frame(width: 30, height: 17)
                .background(color.opacity(0.14), in: Capsule())
        }
        .buttonStyle(.plain)
        .help("Set volume boost to \(Int(next))×")
        .accessibilityLabel("\(app.name) volume boost")
        .accessibilityValue("\(Int(boost)) times")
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

private struct VolumeControl: View {
    let name: String
    let volume: Float
    let muted: Bool
    var boost: Float = 1
    let setVolume: (Float) -> Void
    let toggleMute: () -> Void

    var body: some View {
        let percentage = volume.formatted(.percent.precision(.fractionLength(0)))
        let level = boost > 1 ? "\(percentage) ×\(Int(boost))" : percentage
        HStack(spacing: 6) {
            Button(action: toggleMute) {
                Image(systemName: MixerStore.speakerSymbol(volume: volume, muted: muted))
                    .frame(width: 22, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(muted ? "Unmute" : "Mute")
            .accessibilityLabel(muted ? "Unmute \(name)" : "Mute \(name)")
            Slider(value: Binding(get: { volume }, set: { setVolume($0) }), in: 0...1)
                .controlSize(.small)
                .accessibilityLabel("\(name) volume")
                .accessibilityValue(level)
            Text(level)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: boost > 1 ? 58 : 38, alignment: .trailing)
                .accessibilityHidden(true)
        }
    }
}

private struct MixerFooter: View {
    @Bindable var store: MixerStore

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Toggle("Show only playing apps", isOn: $store.showOnlyPlaying)
            HStack {
                Toggle("Launch at login", isOn: Binding(get: { store.launchAtLogin },
                                                       set: { store.setLaunchAtLogin($0) }))
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut("q", modifiers: .command)
                    .accessibilityLabel("Quit AppleMix")
            }
            if store.loginNeedsApproval {
                Button("Approve in Login Items") {
                    SMAppService.openSystemSettingsLoginItems()
                }
                .buttonStyle(.link)
            } else if let error = store.loginError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.checkbox)
        .controlSize(.small)
    }
}
