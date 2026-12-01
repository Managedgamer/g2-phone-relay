// swift-tools-version:5.9
// Only for `swift test`: checks the protocol code against the Python app's bytes.
// The iPhone app itself is built from project.yml (XcodeGen), which compiles the
// same Sources/G2Protocol files straight into the app.

import PackageDescription

let package = Package(
    name: "G2Protocol",
    platforms: [.macOS(.v13), .iOS(.v17)],
    targets: [
        .target(name: "G2Protocol", path: "Sources/G2Protocol"),
        .testTarget(
            name: "G2ProtocolTests", dependencies: ["G2Protocol"], path: "Tests/G2ProtocolTests"),
    ]
)
