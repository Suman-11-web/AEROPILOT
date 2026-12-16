// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AeroPilotApp",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "AeroPilotApp", targets: ["AeroPilotApp"])
    ],
    targets: [
        .executableTarget(
            name: "AeroPilotApp",
            path: "Sources/AeroPilotApp",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Speech")
            ]
        )
    ]
)
