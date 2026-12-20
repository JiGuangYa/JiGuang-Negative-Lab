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
    .library(name: "JNLStudioBridge", targets: ["JNLStudioBridge"]),
    .executable(name: "jnl-bridge-gen", targets: ["JNLBridgeGenerator"]),
    .library(name: "JNLRender", targets: ["JNLRender"]),
    .executable(name: "jnl-render-bench", targets: ["JNLRenderBench"]),
    .library(name: "JNLCore", targets: ["JNLCore"]),
    .library(name: "JNLStudio", targets: ["JNLStudio"]),
    .executable(name: "jnl-core-cli", targets: ["JNLCoreCLI"])
]

var cliDependencies: [Target.Dependency] = ["JNLCore"]

var targets: [Target] = [
    .target(name: "JNLStudioBridge", dependencies: ["JNLCore", "JNLStudio", "JNLRender"]),
    .executableTarget(name: "JNLBridgeGenerator", dependencies: ["JNLStudioBridge", "JNLCore", "JNLStudio"]),
    .testTarget(name: "JNLStudioBridgeTests", dependencies: ["JNLStudioBridge", "JNLCore", "JNLStudio", "JNLRender"]),
    .target(name: "JNLStudio", dependencies: ["JNLCore"]),
    .testTarget(name: "JNLStudioTests", dependencies: ["JNLStudio", "JNLCore"]),
    .target(name: "JNLRender", dependencies: ["JNLCore"]),
    .testTarget(name: "JNLRenderTests", dependencies: ["JNLRender", "JNLCore"]),
    .executableTarget(name: "JNLRenderBench", dependencies: ["JNLRender", "JNLCore"]),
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
products.append(.executable(name: "JiGuangNegativeLabWindows", targets: ["JNLWindowsApp"]))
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
targets.append(
    .target(
        name: "CJNLWindowsShell",
        path: "Sources/CJNLWindowsShell",
        publicHeadersPath: "include",
        linkerSettings: [
            .linkedLibrary("advapi32"),
            .linkedLibrary("ole32"),
            .linkedLibrary("oleaut32"),
            .linkedLibrary("shell32"),
            .linkedLibrary("shlwapi"),
            .linkedLibrary("uuid"),
            .linkedLibrary("version"),
            .linkedLibrary("windowscodecs"),
            .linkedLibrary("dwmapi"),
            .linkedLibrary("gdi32"),
            .linkedLibrary("user32")
        ]
    )
)
import Foundation
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
targets.append(.target(name: "CJNLJPEG", path: "Sources/JNLWindowsApp/JPEG",
                       linkerSettings: [.linkedLibrary("windowscodecs"), .linkedLibrary("ole32")]))
targets.append(.target(name: "JNLWindowsBridge", path: "Sources/JNLWindowsApp/Bridge"))
targets.append(.testTarget(name: "JNLWindowsBridgeTests", dependencies: ["JNLWindowsBridge"]))
targets.append(
    .executableTarget(
        name: "JNLWindowsApp",
        dependencies: ["JNLCore", "JNLWindowsImage", "CJNLWindowsShell", "CJNLJPEG", "JNLWindowsBridge", "JNLStudioBridge", "JNLStudio", "JNLRender"],
        path: "Sources/JNLWindowsApp",
        exclude: ["Bridge", "JPEG"],
        linkerSettings: [.unsafeFlags([
            "-Xlinker", "\(root)/Vendor/WebView2/x64/WebView2LoaderStatic.lib",
            "-Xlinker", "\(root)/.build/windows/JNL.res",
            "-Xlinker", "/MANIFEST:NO",
            "-Xlinker", "/SUBSYSTEM:WINDOWS",
            "-Xlinker", "/ENTRY:mainCRTStartup"
        ])]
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
products.append(.executable(name: "jnl-devhost", targets: ["JNLDevHost"]))
targets.append(.executableTarget(name: "JNLDevHost", dependencies: ["JNLStudioBridge", "JNLCore", "JNLStudio", "JNLRender"]))
products.append(.executable(name: "JiGuangNegativeLab", targets: ["JNLApp"]))
targets.append(
    .executableTarget(
        name: "JNLApp",
        dependencies: ["JNLCore", "JNLStudio"],
        path: "Sources/JNLApp",
        exclude: [
            "Kernels/JNLKernels.ci.metal",
            "Kernels/JNLKernels.sha256"
        ],
        resources: [
            // Core Image kernels precompiled by scripts/build-metal-kernels.sh.
            // Embedding them in the binary keeps Command Line Tools-only
            // builds working, since those have no Metal compiler.
            .embedInCode("Kernels/JNLKernels.metallib")
        ]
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
