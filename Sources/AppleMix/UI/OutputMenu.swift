import SwiftUI

/// The header changes the system output. An app can either follow it or pin a device.
struct OutputMenu: View {
    let store: MixerStore
    var app: AudioApp?

    private var selection: Binding<String?> {
        Binding {
            if let app { return store.settings(for: app).deviceUID }
            return store.defaultUID
        } set: { uid in
            if let app {
                store.setDevice(uid, for: app)
            } else if let uid {
                store.setDefaultOutput(uid)
            }
        }
    }

    var body: some View {
        let uid = selection.wrappedValue
        let selected = store.outputs.first { $0.uid == uid }
        let title = app.map { "\($0.name) output" } ?? "System output"
        let fallback = uid == nil ? "System default" : "Disconnected output"
        let name = selected?.name ?? (app == nil ? store.deviceName : fallback)
        Menu {
            Picker(title, selection: selection) {
                if app != nil {
                    Text("System default").tag(nil as String?)
                    if let uid, selected == nil {
                        Text("Disconnected output").tag(Optional(uid)).disabled(true)
                    }
                    Divider()
                }
                ForEach(store.outputs) { output in
                    Label(output.name, systemImage: output.symbol).tag(Optional(output.uid))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            if app == nil {
                Label(name, systemImage: selected?.symbol ?? "speaker.wave.2")
                    .labelStyle(.titleAndIcon)
                    .font(.headline)
                    .lineLimit(1)
            } else {
                Image(systemName: selected?.symbol ?? "airplayaudio")
                    .foregroundStyle(uid == nil ? Color.secondary : Color.accentColor)
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(app == nil ? .visible : .hidden)
        .help("\(title): \(name)")
        .accessibilityLabel(title)
        .accessibilityValue(name)
    }
}

struct BluetoothSection: View {
    let bluetooth: BluetoothDevices

    var body: some View {
        let devices = bluetooth.pairedDisconnected
        if bluetooth.isBluetoothOn && !devices.isEmpty {
            Text("Connect")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(devices) { device in
                        let connecting = bluetooth.connecting.contains(device.id)
                        Button { bluetooth.connect(device.id) } label: {
                            HStack {
                                Label(device.name, systemImage: "headphones")
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                if connecting {
                                    ProgressView()
                                        .controlSize(.small)
                                        .accessibilityLabel("Connecting")
                                } else if let error = bluetooth.errors[device.id] {
                                    Text(error)
                                        .font(.caption)
                                        .foregroundStyle(.orange)
                                        .fixedSize()
                                }
                            }
                            .frame(height: 24)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(connecting)
                        .help("Connect to \(device.name)")
                        .accessibilityLabel("Connect to \(device.name)")
                        .accessibilityValue(connecting ? "Connecting" : bluetooth.errors[device.id] ?? "")
                    }
                }
            }
            .frame(height: CGFloat(min(devices.count, 3)) * 24)
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}
