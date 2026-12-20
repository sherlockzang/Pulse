// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Pulse",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .library(name: "PulseCore", targets: ["PulseCore"]),
        .library(name: "PulseMacServices", targets: ["PulseMacServices"]),
        .library(name: "PulseWidgetShared", targets: ["PulseWidgetShared"]),
        .executable(name: "Pulse", targets: ["PulseApp"])
    ],
    dependencies: [],
    targets: [
        .binaryTarget(
            name: "Sparkle",
            path: "Vendor/Sparkle/Sparkle.xcframework"
        ),
        .target(
            name: "PulseCore",
            dependencies: [],
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .target(
            name: "PulseMacServices",
            dependencies: ["PulseCore", "Sparkle"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreServices"),
                .linkedFramework("Network"),
                .linkedFramework("Security"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UserNotifications")
            ]
        ),
        .target(
            name: "PulseWidgetShared",
            dependencies: []
        ),
        .executableTarget(
            name: "PulseApp",
            dependencies: ["PulseCore", "PulseMacServices", "PulseWidgetShared"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Charts"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("WidgetKit")
            ]
        ),
        .testTarget(
            name: "PulseCoreTests",
            dependencies: ["PulseCore", "PulseWidgetShared"]
        )
    ]
)
