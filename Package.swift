// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "capcap",
    defaultLocalization: "en",
    platforms: [
        // 12.3 is the lowest macOS that ships ScreenCaptureKit (SCStream et al).
        // SwiftPM platform versions accept arbitrary version strings, so we
        // pin the deployment target to 12.3 instead of the coarse `.v12`
        // (which would be 12.0) — this matches Info.plist's
        // LSMinimumSystemVersion and keeps the Swift compiler honest about
        // which APIs need #available guards.
        .macOS("12.3")
    ],
    targets: [
        .target(
            name: "SystemSettingsKit",
            path: "ThirdParty/PermissionFlow/Sources/SystemSettingsKit"
        ),
        .target(
            name: "PermissionFlow",
            dependencies: ["SystemSettingsKit"],
            path: "ThirdParty/PermissionFlow/Sources/PermissionFlow",
            resources: [
                .process("Resources")
            ]
        ),
        .executableTarget(
            name: "capcap",
            dependencies: [
                "PermissionFlow"
            ],
            path: "capcap",
            exclude: ["App/Info.plist", "Assets.xcassets"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Vision"),
                .linkedFramework("CoreImage"),
                .linkedFramework("ImageIO"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("Carbon"),
                .linkedFramework("VideoToolbox"),
            ]
        )
    ]
)
