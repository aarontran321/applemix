#!/usr/bin/env swift
// Renders assets/icon.svg, which the README shows directly, to the app's icon.
// Run from the repo root after editing the SVG: swift scripts/make-icon.swift
//
// The app gets two files. macOS 26 reads Resources/Assets.car, where the glass effects are turned off:
// given only an .icns, it adds its own gloss to the bars and a gray frame at small sizes. Older versions
// read Resources/AppIcon.icns. Both are committed, so building the app doesn't need Xcode 26; this does.
import AppKit

guard let svg = NSImage(contentsOfFile: "assets/icon.svg") else { fatalError("Can't read assets/icon.svg") }

/// The artwork with the margin macOS expects around an app icon: 100 points of 1024 on each side.
func png(_ pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!.retagging(with: .sRGB)!
    let size = CGFloat(pixels), margin = size * 100 / 1024
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    svg.draw(in: NSRect(x: 0, y: 0, width: size, height: size).insetBy(dx: margin, dy: margin))
    NSGraphicsContext.current?.flushGraphics()
    return rep.representation(using: .png, properties: [:])!
}

func run(_ tool: String, _ arguments: [String]) throws {
    let process = try Process.run(URL(fileURLWithPath: "/usr/bin/\(tool)"), arguments: arguments)
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { fatalError("\(tool) failed") }
}

let files = FileManager.default
let work = files.temporaryDirectory.appendingPathComponent("OrchardMixer-icon-\(UUID().uuidString)")
defer { try? files.removeItem(at: work) }

// AppIcon.icns
let iconset = work.appendingPathComponent("AppIcon.iconset")
try files.createDirectory(at: iconset, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    try png(points).write(to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
    try png(points * 2).write(to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}
try run("iconutil", ["-c", "icns", iconset.path, "-o", "Resources/AppIcon.icns"])

// Assets.car. The system draws the tile, so it gets the tile's color and the artwork without the tile.
let source = try String(contentsOfFile: "assets/icon.svg", encoding: .utf8)
guard let tile = source.firstMatch(of: ##/<path id="tile" fill="#([0-9a-f]{6})"[^>]*/>/##),
      let rgb = Int(tile.1, radix: 16) else { fatalError("assets/icon.svg has no tile path") }
let mark = source.replacingOccurrences(of: String(tile.0), with: "")
    .replacingOccurrences(of: "<svg ", with: "<svg width=\"1024\" height=\"1024\" ")
let color = [16, 8, 0].map { String(format: "%.5f", Double((rgb >> $0) & 0xff) / 255) }.joined(separator: ",")
let icon = work.appendingPathComponent("AppIcon.icon"), compiled = work.appendingPathComponent("compiled")
try files.createDirectory(at: icon.appendingPathComponent("Assets"), withIntermediateDirectories: true)
try files.createDirectory(at: compiled, withIntermediateDirectories: true)
try mark.write(to: icon.appendingPathComponent("Assets/mark.svg"), atomically: true, encoding: .utf8)
try """
{
  "fill": { "solid": "srgb:\(color),1.00000" },
  "groups": [{
    "layers": [{ "glass": false, "image-name": "mark.svg", "name": "mark" }],
    "shadow": { "kind": "none", "opacity": 0 },
    "specular": false,
    "translucency": { "enabled": false, "value": 0.5 }
  }],
  "supported-platforms": { "squares": ["macOS"] }
}
""".write(to: icon.appendingPathComponent("icon.json"), atomically: true, encoding: .utf8)
try run("xcrun", ["actool", icon.path, "--compile", compiled.path, "--platform", "macosx",
                  "--minimum-deployment-target", "14.4", "--app-icon", "AppIcon", "--errors",
                  "--output-partial-info-plist", work.appendingPathComponent("partial.plist").path])
try Data(contentsOf: compiled.appendingPathComponent("Assets.car")).write(to: URL(fileURLWithPath: "Resources/Assets.car"))

print("Wrote Resources/AppIcon.icns and Resources/Assets.car")
