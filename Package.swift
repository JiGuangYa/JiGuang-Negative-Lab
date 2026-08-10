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

var cliDependencies: [Target.Dependency] = ["JNLCore"]

var targets: [Target] = [
    .target(
        name: "JNLCore",
        path: "Sources/JNLCore"
    ),
    .testTarget(
        name: "JNLCoreTests",
        dependencies: ["JNLCore"],
        path: "Tests/JNLCoreTests"
    )
]

#if os(Windows)
products.append(.library(name: "JNLWindowsImage", targets: ["JNLWindowsImage"]))
cliDependencies.append("JNLWindowsImage")
targets.append(
    .target(
        name: "CJNLWindowsImage",
        path: "Sources/CJNLWindowsImage",
        publicHeadersPath: "include",
        linkerSettings: [
            .linkedLibrary("ole32"),
            .linkedLibrary("windowscodecs")
        ]
    )
)
targets.append(
    .target(
        name: "JNLWindowsImage",
        dependencies: ["JNLCore", "CJNLWindowsImage"],
        path: "Sources/JNLWindowsImage"
    )
)
targets.append(
    .testTarget(
        name: "JNLWindowsImageTests",
        dependencies: ["JNLWindowsImage"],
        path: "Tests/JNLWindowsImageTests"
    )
)
#endif

targets.append(
    .executableTarget(
        name: "JNLCoreCLI",
        dependencies: cliDependencies,
        path: "Sources/JNLCoreCLI"
    )
)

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
