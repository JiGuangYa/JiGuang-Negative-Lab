// swift-tools-version: 6.3

import PackageDescription

#if os(macOS)
let supportedPlatforms: [SupportedPlatform]? = [
    .macOS("27.0")
]
#else
// JNLApp remains a native macOS target. Windows receives only the shared
// library, verifier CLI and tests below.
let supportedPlatforms: [SupportedPlatform]? = nil
#endif

var products: [Product] = [
    .library(name: "JNLCore", targets: ["JNLCore"]),
    .executable(name: "jnl-core-cli", targets: ["JNLCoreCLI"])
]

var targets: [Target] = [
    .target(
        name: "JNLCore",
        path: "Sources/JNLCore"
    ),
    .executableTarget(
        name: "JNLCoreCLI",
        dependencies: ["JNLCore"],
        path: "Sources/JNLCoreCLI"
    ),
    .testTarget(
        name: "JNLCoreTests",
        dependencies: ["JNLCore"],
        path: "Tests/JNLCoreTests"
    )
]

#if os(macOS)
products.append(.executable(name: "JiGuangNegativeLab", targets: ["JNLApp"]))
targets.append(
    .executableTarget(
        name: "JNLApp",
        dependencies: ["JNLCore"],
        path: "Sources/JNLApp"
    )
)
#endif

let package = Package(
    name: "JiGuangNegativeLab",
    defaultLocalization: "zh-Hans",
    platforms: supportedPlatforms,
    products: products,
    targets: targets
)
