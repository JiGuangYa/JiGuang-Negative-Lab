// swift-tools-version: 6.4

import PackageDescription

let package = Package(
    name: "JiGuangNegativeLab",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v27)
    ],
    products: [
        .executable(name: "JiGuangNegativeLab", targets: ["JNLApp"])
    ],
    targets: [
        .executableTarget(
            name: "JNLApp",
            path: "Sources/JNLApp"
        )
    ]
)
