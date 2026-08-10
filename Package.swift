// swift-tools-version: 6.4

import PackageDescription

let package = Package(
    name: "JiGuangNegativeLab",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v27)
    ],
    products: [
        .library(name: "JNLCore", targets: ["JNLCore"]),
        .executable(name: "JiGuangNegativeLab", targets: ["JNLApp"])
    ],
    targets: [
        .target(
            name: "JNLCore",
            path: "Sources/JNLCore"
        ),
        .executableTarget(
            name: "JNLApp",
            dependencies: ["JNLCore"],
            path: "Sources/JNLApp"
        )
    ]
)
