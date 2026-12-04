// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AmazoflowSDK",
    platforms: [
        .iOS(.v13),
        .macOS(.v10_15),
    ],
    products: [
        .library(name: "AmazoflowSDK", targets: ["AmazoflowSDK"]),
        // Foundation-only logic, for hosts that bring their own platform glue and for Linux CI.
        .library(name: "AmazoflowCore", targets: ["AmazoflowCore"]),
    ],
    targets: [
        .target(name: "AmazoflowCore"),
        .target(
            name: "AmazoflowSDK",
            dependencies: ["AmazoflowCore"],
            resources: [
                // Privacy manifest: declares UserDefaults use (CA92.1) for the pending-events store.
                .process("PrivacyInfo.xcprivacy"),
            ]
        ),
        .testTarget(
            name: "AmazoflowCoreTests",
            dependencies: ["AmazoflowCore"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "AmazoflowSDKTests",
            dependencies: ["AmazoflowSDK"]
        ),
    ]
)
