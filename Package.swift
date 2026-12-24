// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "YuanshuMac",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "YuanshuCore", targets: ["YuanshuCore"]),
        .executable(name: "YuanshuApp", targets: ["YuanshuApp"])
    ],
    targets: [
        .target(
            name: "YuanshuCore",
            path: "Sources/YuanshuCore",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Security")
            ]
        ),
        .executableTarget(
            name: "YuanshuApp",
            dependencies: ["YuanshuCore"],
            path: "Sources/YuanshuApp",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI")
            ]
        ),
        .testTarget(
            name: "YuanshuCoreTests",
            dependencies: ["YuanshuCore"],
            path: "Tests/YuanshuCoreTests"
        )
    ]
)
