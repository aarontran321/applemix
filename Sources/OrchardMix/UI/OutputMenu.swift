import SwiftUI

/// Title of the output tile: the system output device. Switching devices and connecting paired Bluetooth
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
            HStack(spacing: Layout.leadGap) {
                Image(systemName: selected?.symbol ?? "speaker.wave.2")
                    .font(Fonts.symbol)
                    .frame(width: Layout.lead)
                HStack(spacing: Layout.tight) {
                    Text(name)
                        .font(Fonts.title)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(hovering ? Ink.primary : Ink.tertiary)
                        .hoverLift(hovering)
                }
            }
            .foregroundStyle(Ink.primary)
            .legibleOnGlass()
            .frame(height: Layout.line)
            .contentShape(Rectangle().inset(by: -Layout.tight))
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
            HStack(alignment: .firstTextBaseline, spacing: Layout.leadGap) {
                if bluetooth.connecting.contains(device.id) {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: Layout.lead)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Connecting to \(device.name)…")
                            .foregroundStyle(.secondary)
                        Text("Bluetooth can take several seconds. The mixer stays usable.")
                            .foregroundStyle(.tertiary)
                    }
                } else if let error = bluetooth.errors[device.id] {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .frame(width: Layout.lead)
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
    @State private var hovering = false

    var body: some View {
        let uid = store.options(for: app).deviceUID
        let selected = store.outputs.first { $0.uid == uid }
        let known = selected != nil
        // Blue only when the app really plays somewhere other than the Mac's own output.
        let elsewhere = known && uid != store.defaultUID
        MixerMenu(minWidth: 220, alignment: .trailing) {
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
                    MixerMenuRow(title: "Disconnected Output", symbol: "exclamationmark.triangle", checked: true, enabled: false, kind: .choice) {}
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
                .foregroundStyle(uid != nil && !known ? Color.orange
                    : elsewhere ? Color.blue
                    : hovering || uid != nil ? Ink.primary : Ink.tertiary)
                .rowButton(hovering: hovering)
        }
        .onHover { hovering = $0 }
        .help(uid == nil ? "System Default" : "Plays through \(selected?.name ?? "a disconnected output")")
        .accessibilityLabel("\(app.name) output")
        .accessibilityValue(selected?.name ?? "System Default")
    }
}
