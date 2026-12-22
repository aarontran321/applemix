import AppKit
import SwiftUI

/// The mixer's design system. Views take every size, gap, radius, font and tint from here, so the
/// output tile, app rows, banners and footer stay on one grid.
///
/// The grid: `panel inset | tile padding | leading column | gap | content | level | tile padding`.
/// Device icon, speaker, app icons and gear are centred in the leading column. Device name, app names
/// and every slider start at the content edge.
enum Layout {
    // Spacing steps. Use one of these before adding a new number.
    static let hair: CGFloat = 2
    static let tight: CGFloat = 4
    static let snug: CGFloat = 8
    static let base: CGFloat = 12

    // Panel
    static let width: CGFloat = 320
    static let panelInset: CGFloat = 10
    /// Gap between tiles.
    static let rowGap: CGFloat = 8

    // Tile
    static let tilePadH: CGFloat = base
    static let tilePadV: CGFloat = 10
    static let lead: CGFloat = 22
    static let leadGap: CGFloat = 10
    static let line: CGFloat = 20
    static let lineGap: CGFloat = 4
    static let icon: CGFloat = 22
    static let row: CGFloat = 2 * line + lineGap + tilePadV * 2
    /// Percent column. "100%" at 11 pt needs about 33.
    static let level: CGFloat = 36

    // Inline controls
    /// How far a hover capsule reaches past its label. The same on both sides, and less than
    /// `tilePadH`, so the capsule never touches the label or the tile edge.
    static let chipOutset: CGFloat = 8
    static let chipHeight: CGFloat = 26
    /// Round icon buttons on an app row. Taller than the line, so it takes no extra row height.
    static let rowButton: CGFloat = 26
    /// Clickable boost level. It overhangs the icon column a little and stops short of the icon.
    static let boostWidth: CGFloat = 28
    static let boostHeight: CGFloat = 22

    static let caption: CGFloat = 22
    /// Two wrapped caption lines for a route error under the slider.
    static let routeError: CGFloat = 30
    static let maxList: CGFloat = 6 * row + 6 * rowGap + caption
    static let volumeStep: Float = 0.05
    /// Expanded 10-band panel under one app row. Unused while the equalizer is backlogged.
    static let eqPanel: CGFloat = 200
}

/// Corner radii. Nested corners are concentric: inner radius = outer radius - inset.
enum Radius {
    static let panel: CGFloat = 28
    static let tile: CGFloat = panel - Layout.panelInset
    static let menu: CGFloat = 18
    static let menuRow: CGFloat = menu - MixerMenuLayout.platePadding
}

enum Fonts {
    static let title = Font.system(size: 13, weight: .semibold)
    static let symbol = Font.system(size: 12, weight: .medium)
    static let boost = Font.system(size: 12, weight: .bold).monospacedDigit()
    static let rowButton = Font.system(size: 14, weight: .medium)
    static let level = Font.system(size: 11, weight: .medium).monospacedDigit()
    static let caption = Font.system(size: 11, weight: .semibold)
    static let detail = Font.system(size: 10)
}

/// How much white or black is laid over the glass. Gray only as `glassTone`.
/// Any colour in the panel is the desktop showing through.
enum Ink {
    static let primary = Color.white
    static let secondary = Color.white.opacity(0.78)
    /// An available control that is off.
    static let tertiary = Color.white.opacity(0.58)

    static let tile: Double = 0.04
    static let tileHover: Double = 0.075
    /// Keyboard focus.
    static let tileFocus: Double = 0.18
    static let chip: Double = 0.10
    static let chipHover: Double = 0.14
    static let track: Double = 0.24

    /// Blur and black over the middle of the Liquid Glass panel (macOS 26). Less of either is clearer;
    /// check white text over a white window before lowering them.
    static let glassBlur: Double = 0.95
    /// A near-black gray. Pure black makes the glass vanish over a dark window. Matching the system's
    /// volume popup (0.24) was tried and looked milky, so this sits between the two on purpose.
    static let glassTone: Double = 0.12
    static let glassShade: Double = 0.50
    /// Dropdowns lie on the mixer, which is already shaded. More than this makes them look darker than it.
    static let glassMenuShade: Double = 0.40

    /// Hairline between groups in a dropdown.
    static let divider: Double = 0.14

    /// Light gathered inside the edge. The system's glass only bends what is behind it, so over a plain
    /// window it looks flat without this.
    static let glow: Double = 0.24

    /// Gloss on tiles, chips and rows. Keep it faint: white over the panel fogs the glass.
    static let sheen: Double = 0.04
    /// Softer than the system's volume popup on purpose: at its strength, nested outlines look busy.
    static let rimLit: Double = 0.22
    static let tileRim: Double = 0.18
    static let plateRim: Double = 0.35

    /// Black over the older blur (before macOS 26), which is already dark.
    static let blurShade: Double = 0.06
    static let blurMenuShade: Double = 0.24
}
