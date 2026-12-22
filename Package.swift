// swift-tools-version:5.9
// Used only to unit-test the protocol code. The iOS app itself is generated from project.yml.
import PackageDescription

let package = Package(
    name: "CameraCore",
    platforms: [.macOS(.v13), .iOS(.v16)],
    targets: [
        .target(name: "CameraCore", path: "Core"),
        .testTarget(name: "CameraCoreTests", dependencies: ["CameraCore"], path: "Tests/CameraCoreTests"),
    ]
)
