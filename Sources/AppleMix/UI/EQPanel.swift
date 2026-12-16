import AppleMixCore
import SwiftUI

/// One 10-band EQ for an app. The switch starts off; the curve starts flat.
struct EQPanel: View {
    let app: AudioApp
    let store: MixerStore
    var playing: Bool

    var body: some View {
        let eq = store.settings(for: app).eq
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Toggle(isOn: Binding(
                    get: { store.settings(for: app).eq.isEnabled },
                    set: { store.setEQEnabled($0, for: app) }
                )) {
                    Text("EQ")
                        .font(.system(size: 12, weight: .semibold))
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .accessibilityLabel("EQ for \(app.name)")
                Spacer(minLength: 4)
                presetMenu(eq)
            }
            Text(status(eq))
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
            HStack(spacing: 0) {
                ForEach(0..<EQSettings.bandCount, id: \.self) { index in
                    EQBandSlider(
                        label: EQSettings.frequencyLabels[index],
                        gain: eq.bands[index]
                    ) { gain in
                        store.setEQBand(index, gain, for: app)
                    }
                }
            }
            .opacity(eq.isEnabled ? 1 : 0.35)
            .allowsHitTesting(eq.isEnabled)
            .animation(.easeOut(duration: 0.15), value: eq.isEnabled)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 8)
        .frame(height: Layout.eqPanel, alignment: .top)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private func status(_ eq: EQSettings) -> String {
        if !eq.isEnabled { return "Off" }
        if eq.isFlat { return "Flat" }
        if !playing { return "On when \(app.name) plays" }
        return "On"
    }

    private func presetMenu(_ eq: EQSettings) -> some View {
        let current = EQPreset.matching(eq.bands)
        return Menu {
            ForEach(EQPreset.Category.allCases) { category in
                Section(category.rawValue) {
                    ForEach(EQPreset.presets(for: category)) { preset in
                        Button {
                            store.applyEQPreset(preset, for: app)
                        } label: {
                            if current == preset {
                                Label(preset.name, systemImage: "checkmark")
                            } else {
                                Text(preset.name)
                            }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text(current?.name ?? "Custom")
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .bold))
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("EQ preset")
        .accessibilityLabel("EQ preset for \(app.name)")
        .accessibilityValue(current?.name ?? "Custom")
    }
}

/// Vertical −12…+12 dB band. A release near the center snaps to 0 dB so flat is a real detent.
private struct EQBandSlider: View {
    let label: String
    let gain: Float
    let onChange: (Float) -> Void

    var body: some View {
        VStack(spacing: 2) {
            Text(dbText(gain))
                .font(.system(size: 8, weight: .medium).monospacedDigit())
                .foregroundStyle(abs(gain) < EQSettings.flatThreshold ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                .frame(height: 11)
            GeometryReader { geo in
                let height = geo.size.height
                let span = EQSettings.maxGainDB - EQSettings.minGainDB
                let fraction = CGFloat((gain - EQSettings.minGainDB) / span)
                let y = height * (1 - min(1, max(0, fraction)))
                ZStack {
                    Capsule()
                        .fill(.quaternary)
                        .frame(width: 3)
                    Rectangle()
                        .fill(.primary.opacity(0.28))
                        .frame(width: 12, height: 1)
                    Circle()
                        .fill(.primary)
                        .frame(width: 9, height: 9)
                        .position(x: geo.size.width / 2, y: y)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            onChange(gain(at: value.location.y, height: height))
                        }
                        .onEnded { value in
                            var next = gain(at: value.location.y, height: height)
                            if abs(next) < 0.35 { next = 0 }
                            onChange(next)
                        }
                )
                .onTapGesture(count: 2) { onChange(0) }
            }
            .frame(height: 96)
            Text(label)
                .font(.system(size: 8))
                .foregroundStyle(.secondary)
                .frame(height: 11)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement()
        .accessibilityLabel("\(label) hertz")
        .accessibilityValue("\(dbText(gain)) decibels")
        .help("\(label) Hz, \(dbText(gain)) dB")
        .accessibilityAdjustableAction { direction in
            let step: Float = direction == .increment ? 1 : -1
            var next = EQSettings.clamp(gain + step)
            if abs(next) < 0.35 { next = 0 }
            onChange(next)
        }
    }

    private func gain(at y: CGFloat, height: CGFloat) -> Float {
        let span = EQSettings.maxGainDB - EQSettings.minGainDB
        let fraction = Float(1 - min(1, max(0, y / max(height, 1))))
        return EQSettings.clamp(EQSettings.minGainDB + fraction * span)
    }

    private func dbText(_ gain: Float) -> String {
        let rounded = Int(gain.rounded())
        if rounded == 0 { return "0" }
        return rounded > 0 ? "+\(rounded)" : "\(rounded)"
    }
}
