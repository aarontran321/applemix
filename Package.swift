// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "AppleMix",
    platforms: [.macOS("14.4")],
    targets: [
        .executableTarget(
            name: "AppleMix",
            path: "Sources/AppleMix",
            swiftSettings: [.unsafeFlags(["-Osize"], .when(configuration: .release))],
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("IOBluetooth"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
            ]
        )
    ]
)
