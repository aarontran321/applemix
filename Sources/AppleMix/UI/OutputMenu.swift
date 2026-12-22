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
        MixerMenu(minWidth: 220, alignment: .leading) {
            MixerMenuGroup {
                MixerMenuSection(title: "Output")
                ForEach(store.outputs) { output in
                    MixerMenuRow(
                        title: output.name,
                        symbol: output.symbol,
                        checked: output.uid == store.defaultUID,
                        kind: .choice
                    ) {
                        store.setDefaultOutput(output.uid)
                    }
                }
            }
            if !devices.isEmpty {
                MixerMenuGroup {
                    MixerMenuSection(title: "Connect")
                    ForEach(devices) { device in
                        let connecting = bluetooth.connecting.contains(device.id)
                        MixerMenuRow(
                            title: connecting ? "\(device.name) — Connecting…" : device.name,
                            symbol: "headphones",
                            enabled: !connecting
                        ) {
                            bluetooth.connect(device.id)
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 2) {
                Image(systemName: selected?.symbol ?? "speaker.wave.2")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: Layout.headerIcon)
                Text(name)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .legibleOnGlass()
                    .lineLimit(1)
                    .padding(.trailing, 4)
                Image(systemName: "arrowtriangle.down.fill")
                    .font(.system(size: 5))
                    .foregroundStyle(.secondary)
            }
            .padding(.trailing, 8)
            .frame(height: 26)
            .background(hovering ? AnyShapeStyle(Color.white.opacity(0.12)) : AnyShapeStyle(.clear),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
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
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if bluetooth.connecting.contains(device.id) {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: Layout.headerIcon)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Connecting to \(device.name)…")
                            .foregroundStyle(.secondary)
                        Text("Bluetooth can take several seconds. The mixer stays usable.")
                            .foregroundStyle(.tertiary)
                    }
                } else if let error = bluetooth.errors[device.id] {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .frame(width: Layout.headerIcon)
                    Text("\(device.name): \(error)")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption)
            .fixedSize(horizontal: false, vertical: true)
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
        MixerMenu(minWidth: 220, alignment: .leading) {
            MixerMenuGroup {
                MixerMenuRow(
                    title: "System Default",
                    symbol: "speaker.wave.2",
                    checked: uid == nil,
                    kind: .choice
                ) {
                    store.setDevice(nil, for: app)
                }
                if uid != nil, !known {
                    MixerMenuRow(title: "Disconnected Output", checked: true, enabled: false, kind: .choice) {}
                }
            }
            MixerMenuGroup {
                ForEach(store.outputs) { output in
                    MixerMenuRow(
                        title: output.name,
                        symbol: output.symbol,
                        checked: output.uid == uid,
                        kind: .choice
                    ) {
                        store.setDevice(output.uid, for: app)
                    }
                }
            }
        } label: {
            Image(systemName: uid == nil ? "display" : (selected?.symbol ?? "speaker.wave.2"))
                .font(.system(size: 10, weight: .regular))
                .foregroundStyle(uid == nil ? AnyShapeStyle(.secondary) : (known ? AnyShapeStyle(.primary) : AnyShapeStyle(.orange)))
                .frame(width: 20, height: Layout.line)
                .contentShape(Rectangle())
        }
        .help(uid == nil ? "System Default" : "Plays through \(selected?.name ?? "a disconnected output")")
        .accessibilityLabel("\(app.name) output")
        .accessibilityValue(selected?.name ?? "System Default")
    }
}
