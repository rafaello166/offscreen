// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Offscreen",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "Offscreen",
            path: "Sources/Offscreen",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("IOKit"),
            ]
        )
    ]
)
