import SwiftUI

/// Header chip: the system output device. Switching devices and connecting paired Bluetooth
/// headphones both live in its menu, so neither needs a permanent section.
struct DeviceMenu: View {
    let store: MixerStore
    @State private var hovering = false

    var body: some View {
        let bluetooth = store.bluetooth
        let devices = bluetooth.isBluetoothOn ? bluetooth.pairedDisconnected : []
        let selected = store.outputs.first { $0.uid == store.defaultUID }
        let name = selected?.name ?? (store.deviceName.isEmpty ? "Output" : store.deviceName)
        Menu {
            Picker("System output", selection: Binding {
                store.defaultUID
            } set: { uid in
                if let uid { store.setDefaultOutput(uid) }
            }) {
                ForEach(store.outputs) { output in
                    Label(output.name, systemImage: output.symbol).tag(Optional(output.uid))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            if !devices.isEmpty {
                Section("Connect") {
                    ForEach(devices) { device in
                        let connecting = bluetooth.connecting.contains(device.id)
                        Button { bluetooth.connect(device.id) } label: {
                            Label(connecting ? "\(device.name) — Connecting…" : device.name,
                                  systemImage: "headphones")
                        }
                        .disabled(connecting)
                        .accessibilityLabel("Connect to \(device.name)")
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: selected?.symbol ?? "speaker.wave.2")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: Layout.icon)
                Text(name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.trailing, 8)
            .frame(height: 26)
            .background(hovering ? AnyShapeStyle(Color.white.opacity(0.12)) : AnyShapeStyle(.clear),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .onHover { hovering = $0 }
        .help("System output: \(name)")
        .accessibilityLabel("System output")
        .accessibilityValue(name)
    }
}

/// Shown under the system volume only while a Bluetooth connection is in flight or failed.
struct BluetoothStatus: View {
    let bluetooth: BluetoothDevices

    var body: some View {
        let devices = bluetooth.pairedDisconnected.filter {
            bluetooth.connecting.contains($0.id) || bluetooth.errors[$0.id] != nil
        }
        ForEach(devices) { device in
            HStack(spacing: 6) {
                if bluetooth.connecting.contains(device.id) {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: Layout.icon)
                    Text("Connecting to \(device.name)…")
                        .foregroundStyle(.secondary)
                } else if let error = bluetooth.errors[device.id] {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .frame(width: Layout.icon)
                    Text("\(device.name): \(error)")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption)
            .lineLimit(1)
            .accessibilityElement(children: .combine)
        }
    }
}

/// Per-app single-output choice as an icon button on the row (System Default or one device).
struct AppOutputButton: View {
    let store: MixerStore
    let app: AudioApp

    var body: some View {
        let settings = store.settings(for: app)
        let uid = settings.deviceUID
        let selected = store.outputs.first { $0.uid == uid }
        let known = selected != nil
        Menu {
            Picker("Output", selection: Binding {
                store.settings(for: app).deviceUID
            } set: { store.setDevice($0, for: app) }) {
                Label("System Default", systemImage: "speaker.wave.2").tag(nil as String?)
                if let uid, !known {
                    Text("Disconnected Output").tag(Optional(uid)).disabled(true)
                }
                Divider()
                ForEach(store.outputs) { output in
                    Label(output.name, systemImage: output.symbol).tag(Optional(output.uid))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Image(systemName: selected?.symbol ?? "speaker.wave.2")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(uid == nil ? AnyShapeStyle(.secondary) : (known ? AnyShapeStyle(.tint) : AnyShapeStyle(.orange)))
                .frame(width: 20, height: Layout.line)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help(uid == nil ? "System Default" : "Plays through \(selected?.name ?? "a disconnected output")")
        .accessibilityLabel("\(app.name) output")
        .accessibilityValue(selected?.name ?? "System Default")
    }
}
