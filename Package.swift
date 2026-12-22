// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "OrchardMix",
    platforms: [.macOS("14.4")],
    targets: [
        .target(
            name: "OrchardMixCore",
            path: "Sources/OrchardMixCore",
            linkerSettings: [.linkedFramework("Accelerate")]
        ),
        .executableTarget(
            name: "OrchardMix",
            dependencies: ["OrchardMixCore"],
            path: "Sources/OrchardMix",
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
            name: "OrchardMixTests",
            dependencies: ["OrchardMixCore"],
            path: "Tests/OrchardMixTests",
            linkerSettings: [.linkedFramework("Accelerate")]
        ),
    ]
)
