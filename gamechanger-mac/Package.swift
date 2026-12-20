// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "GameChanger",
    platforms: [.macOS(.v14)],
    targets: [
        // Protocol, preset format, wiring rules and the preset library. No UI, no USB.
        .target(name: "GCCore"),
        // The Mac app: SwiftUI interface and the USB (IOKit HID) connection.
        .executableTarget(
            name: "GameChanger",
            dependencies: ["GCCore"],
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreMIDI"), .linkedFramework("Network")]
        ),
        .testTarget(name: "GCCoreTests", dependencies: ["GCCore"]),
    ]
)
