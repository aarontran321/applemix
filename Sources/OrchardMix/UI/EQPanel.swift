import AppKit
import OrchardMixCore
import SwiftUI

/// Opens an app's equalizer under its row. Orange, like boost, while the EQ changes the sound.
struct EQButton: View {
    let app: AudioApp
    let active: Bool
    let open: Bool
    let toggle: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: toggle) {
            Image(systemName: "slider.vertical.3")
                .foregroundStyle(active ? Color.orange : hovering || open ? Ink.primary : Ink.tertiary)
                .rowButton(hovering: hovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(open ? "Hide equalizer" : "Equalizer")
        .accessibilityLabel(open ? "Hide equalizer for \(app.name)" : "Equalizer for \(app.name)")
        .accessibilityValue(active ? "On" : "Off")
    }
}

/// One app's 10-band EQ. Flat is off, so it needs no switch.
struct EQPanel: View {
    let app: AudioApp
    let store: MixerStore

    var body: some View {
        let options = store.options(for: app)
        let eq = options.eq
        VStack(spacing: Layout.snug) {
            HStack(spacing: Layout.snug) {
                Text("Equalizer")
                    .font(Fonts.caption)
                    .foregroundStyle(Ink.secondary)
                    .legibleOnGlass()
                Spacer(minLength: Layout.tight)
                EQPresetMenu(app: app, store: store, current: EQPreset.matching(eq), custom: options.customEQ)
            }
            .frame(height: Layout.line)
            HStack(spacing: 0) {
                ForEach(0..<EQSettings.bandCount, id: \.self) { index in
                    EQBandSlider(label: EQSettings.frequencyLabels[index], gain: eq.bands[index]) { gain in
                        store.setEQBand(index, gain, for: app)
                    }
                }
            }
        }
        .frame(height: Layout.eqPanel, alignment: .top)
        .accessibilityElement(children: .contain)
    }
}

private struct EQPresetMenu: View {
    let app: AudioApp
    let store: MixerStore
    let current: EQPreset?
    let custom: EQSettings?
    @State private var hovering = false

    var body: some View {
        let name = current?.name ?? "Custom"
        MixerMenu(minWidth: 160, alignment: .trailing) {
            MixerMenuGroup {
                ForEach(EQPreset.allCases) { preset in
                    MixerMenuRow(title: preset.name, checked: current == preset, kind: .choice) {
                        store.applyEQ(preset.settings, for: app)
                    }
                }
                if let custom {
                    MixerMenuRow(title: "Custom", checked: current == nil, kind: .choice) {
                        store.applyEQ(custom, for: app)
                    }
                }
            }
        } label: {
            HStack(spacing: Layout.tight) {
                Text(name)
                    .font(Fonts.caption)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .hoverLift(hovering)
            }
            .foregroundStyle(hovering ? Ink.primary : Ink.secondary)
            .legibleOnGlass()
            .frame(height: Layout.line)
            .contentShape(Rectangle().inset(by: -Layout.tight))
        }
        .fixedSize()
        .onHover { hovering = $0 }
        .help("EQ preset")
        .accessibilityLabel("EQ preset for \(app.name)")
        .accessibilityValue(name)
    }
}

/// One band, -12 to +12 dB: the volume slider stood on end, filled from the 0 dB middle.
/// A double-click puts it back to 0.
private struct EQBandSlider: View {
    let label: String
    let gain: Float
    let onChange: (Float) -> Void

    private static let track: CGFloat = 4
    private static let thumbWidth: CGFloat = 14
    private static let thumbHeight: CGFloat = 10
    private static let travel = Layout.eqTrack - thumbHeight

    var body: some View {
        // Distance of the thumb from the middle. Positive is up.
        let rise = CGFloat(gain / EQSettings.maxGainDB) * Self.travel / 2
        VStack(spacing: Layout.hair) {
            Text(readout)
                .font(.system(size: 9, weight: .medium).monospacedDigit())
                .foregroundStyle(Ink.primary)
                .opacity(gain == 0 ? 0 : 1)
                .frame(height: Layout.eqLabel)
            ZStack {
                Capsule()
                    .fill(Color.white.opacity(Ink.track))
                    .frame(width: Self.track)
                Rectangle()
                    .fill(Color.white.opacity(Ink.track))
                    .frame(width: Self.thumbWidth, height: 1)
                Rectangle()
                    .fill(.white)
                    .frame(width: Self.track, height: abs(rise))
                    .offset(y: -rise / 2)
                Capsule()
                    .fill(.white)
                    .frame(width: Self.thumbWidth, height: Self.thumbHeight)
                    .shadow(color: .black.opacity(0.28), radius: 2, y: 1)
                    .offset(y: -rise)
            }
            .frame(maxWidth: .infinity)
            .frame(height: Layout.eqTrack)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let fromMiddle = Layout.eqTrack / 2 - drag.location.y
                        onChange(Float(fromMiddle / (Self.travel / 2)) * EQSettings.maxGainDB)
                    }
                    .onEnded { drag in
                        if drag.translation == .zero, NSApp.currentEvent?.clickCount == 2 { onChange(0) }
                    }
            )
            Text(label)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(Ink.secondary)
                .frame(height: Layout.eqLabel)
        }
        .legibleOnGlass()
        .help("\(label) Hz. Double-click for 0 dB.")
        .accessibilityElement()
        .accessibilityLabel("\(label) hertz")
        .accessibilityValue("\(readout) decibels")
        .accessibilityAdjustableAction { direction in
            onChange(gain + (direction == .increment ? 1 : -1))
        }
    }

    private var readout: String {
        gain > 0 ? "+\(Int(gain.rounded()))" : "\(Int(gain.rounded()))"
    }
}
