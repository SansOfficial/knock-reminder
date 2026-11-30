// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "KnockReminder",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "KnockReminder", targets: ["KnockReminder"])
    ],
    targets: [
        .executableTarget(
            name: "KnockReminder",
            resources: [
                .copy("Resources")
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("ImageIO"),
                .linkedFramework("QuartzCore")
            ]
        )
    ]
)
