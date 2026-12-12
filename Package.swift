// swift-tools-version: 5.9
import Foundation
import PackageDescription

// Supply the native macOS prefix to exercise the same bridge as the iPad build.
let openCVPrefix = ProcessInfo.processInfo.environment["MOTIONSTUDIO_OPENCV_PREFIX"]
var targets: [Target] = []
var bridgeDependencies: [Target.Dependency] = []
var swiftSettings: [SwiftSetting] = []
if let prefix = openCVPrefix {
    let thirdPartyDirectory = "\(prefix)/lib/opencv4/3rdparty"
    var nativeLinkerSettings: [LinkerSetting] = [
        .unsafeFlags(["-L", "\(prefix)/lib"]),
        .linkedLibrary("opencv_video"), .linkedLibrary("opencv_calib3d"),
        .linkedLibrary("opencv_features2d"), .linkedLibrary("opencv_flann"),
        .linkedLibrary("opencv_imgproc"), .linkedLibrary("opencv_core"),
        .linkedLibrary("c++"), .linkedLibrary("z"), .linkedFramework("CoreVideo")
    ]
    // OpenCV's macOS ARM64 build supplies its selected HAL as a separate archive.
    if FileManager.default.fileExists(atPath: "\(thirdPartyDirectory)/libtegra_hal.a") {
        nativeLinkerSettings += [.unsafeFlags(["-L", thirdPartyDirectory]), .linkedLibrary("tegra_hal")]
    }
    targets.append(.target(
        name: "OpenCVTrackingBridge",
        path: "Native/OpenCVTrackingBridge",
        publicHeadersPath: "include",
        cxxSettings: [.unsafeFlags(["-I", "\(prefix)/include/opencv4"])],
        linkerSettings: nativeLinkerSettings
    ))
    bridgeDependencies.append("OpenCVTrackingBridge")
    swiftSettings.append(.define("MOTIONSTUDIO_OPENCV"))
}
targets += [
    .target(name: "MotionStudio", dependencies: bridgeDependencies, path: "MotionStudio",
            exclude: ["App", "Editor"], swiftSettings: swiftSettings),
    .testTarget(name: "MotionStudioTests", dependencies: ["MotionStudio"], path: "MotionStudioTests",
                resources: [.process("Fixtures")], swiftSettings: swiftSettings)
]

let package = Package(
    name: "MotionStudio",
    platforms: [.macOS(.v14)],
    targets: targets,
    cxxLanguageStandard: .cxx17
)
