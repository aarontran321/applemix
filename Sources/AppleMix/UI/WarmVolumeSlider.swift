import SwiftUI

/// Volume slider in the macOS 26 shape: a rounded track with a wide pill thumb.
struct WarmVolumeSlider: View {
    @Binding var value: Float
    var muted = false
    var onEditingChanged: (Bool) -> Void = { _ in }

    @State private var dragging = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Thumb width. The thumb is a pill, `thumbHeight` tall.
    private let thumb: CGFloat = 20
    private let thumbHeight: CGFloat = 13
    private let track: CGFloat = 5

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, thumb)
            let travel = max(width - thumb, 1)
            let x = CGFloat(min(max(value, 0), 1)) * travel
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(Ink.track))
                    .frame(height: track)
                Capsule()
                    .fill(muted ? Color.white.opacity(0.45) : .white)
                    .frame(width: x + thumb / 2, height: track)
                Capsule()
                    .fill(Color.white)
                    .frame(width: thumb, height: thumbHeight)
                    .shadow(color: .black.opacity(0.28), radius: 2, y: 1)
                    .scaleEffect(dragging && !reduceMotion ? 1.15 : 1)
                    .animation(.easeOut(duration: 0.18), value: dragging)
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
