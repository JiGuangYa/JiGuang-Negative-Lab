// swift-tools-version: 6.3

import PackageDescription

// This manifest is copied into a temporary directory by test-core.sh. It
// intentionally contains only Foundation-based targets, allowing stable
// hosted macOS runners to execute the shared core without compiling JNLApp.
let package = Package(
    name: "JNLCorePortableTests",
    platforms: [.macOS("15.0")],
    products: [
        .library(name: "JNLCore", targets: ["JNLCore"]),
        .library(name: "JNLStudio", targets: ["JNLStudio"]),
        .executable(name: "jnl-core-cli", targets: ["JNLCoreCLI"]),
    ],
    targets: [
        .target(name: "JNLStudio", dependencies: ["JNLCore"]),
        .testTarget(name: "JNLStudioTests", dependencies: ["JNLStudio", "JNLCore"], exclude: ["Fixtures"]),
        .target(name: "JNLCore"),
        .executableTarget(name: "JNLCoreCLI", dependencies: ["JNLCore"]),
        .testTarget(name: "JNLCoreTests", dependencies: ["JNLCore"]),
    ]
)
