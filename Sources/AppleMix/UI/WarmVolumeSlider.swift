import SwiftUI

/// Thin volume slider like the macOS HUD: white fill, quieter empty track, small thumb.
struct WarmVolumeSlider: View {
    @Binding var value: Float
    var muted = false
    var onEditingChanged: (Bool) -> Void = { _ in }

    @State private var dragging = false

    private let thumb: CGFloat = 11
    private let track: CGFloat = 3

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, thumb)
            let travel = max(width - thumb, 1)
            let x = CGFloat(min(max(value, 0), 1)) * travel
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.18))
                    .frame(height: track)
                Capsule()
                    .fill(muted ? Color.white.opacity(0.45) : Color.white.opacity(0.96))
                    .frame(width: x + thumb / 2, height: track)
                Circle()
                    .fill(Color.white)
                    .frame(width: thumb, height: thumb)
                    .offset(x: x)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        if !dragging {
                            dragging = true
                            onEditingChanged(true)
                        }
                        let next = Float((drag.location.x - thumb / 2) / travel)
                        value = min(max(next, 0), 1)
                    }
                    .onEnded { _ in
                        dragging = false
                        onEditingChanged(false)
                    }
            )
        }
        .frame(height: 16)
        .opacity(muted ? 0.55 : 1)
        .accessibilityElement()
        .accessibilityValue("\(Int(round(value * 100)))%")
        .accessibilityAdjustableAction { direction in
            let step: Float = 0.05
            switch direction {
            case .increment: value = min(value + step, 1)
            case .decrement: value = max(value - step, 0)
            @unknown default: break
            }
        }
    }
}
