// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NotchDesk",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "NotchDesk", targets: ["NotchDesk"])],
    targets: [
        .target(
            name: "DisplayBridge",
            publicHeadersPath: "include",
            cSettings: [.unsafeFlags(["-fobjc-arc"])],
            linkerSettings: [.linkedFramework("CoreGraphics"), .linkedFramework("Foundation")]
        ),
        .target(name: "DeskCore"),
        .executableTarget(
            name: "NotchDesk",
            dependencies: ["DisplayBridge", "DeskCore"],
            resources: [.copy("Rendering/PassThrough.metal")],
            linkerSettings: [
                .linkedFramework("AppKit"), .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon"), .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"), .linkedFramework("IOSurface"),
                .linkedFramework("MetalKit"), .linkedFramework("ScreenCaptureKit")
            ]
        ),
        .testTarget(name: "DeskCoreTests", dependencies: ["DeskCore", "DisplayBridge", "NotchDesk"])
    ],
    swiftLanguageModes: [.v5]
)
