// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "AppleMix",
    platforms: [.macOS("14.4")],
    targets: [
        .target(
            name: "AppleMixCore",
            path: "Sources/AppleMixCore",
            linkerSettings: [.linkedFramework("Accelerate")]
        ),
        .executableTarget(
            name: "AppleMix",
            dependencies: ["AppleMixCore"],
            path: "Sources/AppleMix",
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
            name: "AppleMixTests",
            dependencies: ["AppleMixCore"],
            path: "Tests/AppleMixTests",
            linkerSettings: [.linkedFramework("Accelerate")]
        ),
    ]
)
