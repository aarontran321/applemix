// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "OrchardMixer",
    platforms: [.macOS("14.4")],
    targets: [
        .target(
            name: "OrchardMixerCore",
            path: "Sources/OrchardMixerCore",
            linkerSettings: [.linkedFramework("Accelerate")]
        ),
        .executableTarget(
            name: "OrchardMixer",
            dependencies: ["OrchardMixerCore"],
            path: "Sources/OrchardMixer",
            swiftSettings: [.unsafeFlags(["-Osize"], .when(configuration: .release))],
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("IOBluetooth"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
            ]
        ),
        .testTarget(
            name: "OrchardMixerTests",
            dependencies: ["OrchardMixerCore"],
            path: "Tests/OrchardMixerTests",
            linkerSettings: [.linkedFramework("Accelerate")]
        ),
    ]
)
