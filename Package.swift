// swift-tools-version: 5.9
import PackageDescription

// Run the shared media and data tests on a macOS runner without booting an iPad.
let package = Package(
    name: "MotionStudio",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "MotionStudio",
            path: "MotionStudio",
            exclude: ["App", "Editor"]
        ),
        .testTarget(
            name: "MotionStudioTests",
            dependencies: ["MotionStudio"],
            path: "MotionStudioTests",
            resources: [.process("Fixtures")]
        )
    ]
)
