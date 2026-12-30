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
    .executable(name: "jnl-studio-cli", targets: ["JNLStudioCLI"]),
    .executable(name: "jnl-core-cli", targets: ["JNLCoreCLI"])
]

var cliDependencies: [Target.Dependency] = ["JNLCore"]
import Foundation
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path

var targets: [Target] = [
    .target(name: "JNLStudioBridge", dependencies: ["JNLCore", "JNLStudio", "JNLRender"]),
    .executableTarget(name: "JNLBridgeGenerator", dependencies: ["JNLStudioBridge", "JNLCore", "JNLStudio"]),
    .testTarget(name: "JNLStudioBridgeTests", dependencies: ["JNLStudioBridge", "JNLCore", "JNLStudio", "JNLRender"]),
    .target(name: "JNLStudio", dependencies: ["JNLCore"]),
    .testTarget(name: "JNLStudioTests", dependencies: ["JNLStudio", "JNLCore"],
                exclude: ["Fixtures"]),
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

targets.append(.target(name: "JNLWindowsBridge", path: "Sources/JNLWindowsApp/Bridge"))
targets.append(.testTarget(name: "JNLWindowsBridgeTests", dependencies: ["JNLWindowsBridge"]))

var updateDependencies: [Target.Dependency] = ["JNLStudio", "CMonocypher"]
targets.append(.target(name: "CMonocypher", path: "Vendor/Monocypher", exclude: ["LICENCE.md"]))

#if os(Windows)
updateDependencies.append("CJNLWindowsUpdate")
targets.append(.target(name: "CJNLWindowsUpdate", linkerSettings: [
    .linkedLibrary("winhttp"), .linkedLibrary("bcrypt"), .linkedLibrary("version")
]))
let codecs = "\(root)/.build/windows/codecs"
products.append(.executable(name: "jnl-update-check", targets: ["JNLUpdateDiagnostic"]))
targets.append(.executableTarget(name: "JNLUpdateDiagnostic",
    dependencies: ["JNLStudio", "JNLWindowsUpdate"], path: "Tests/WindowsServices/Update"))
targets.append(.target(name: "JNLWindowsCodecs",
    dependencies: ["JNLCore", "JNLStudio", "JNLStudioBridge", "JNLRender", "JNLWindowsImage"]))
products.append(.executable(name: "jnl-windows-perf", targets: ["JNLWindowsPerf"]))
targets.append(.executableTarget(name: "JNLWindowsPerf",
    dependencies: ["JNLCore", "JNLStudio", "JNLStudioBridge", "JNLRender", "JNLWindowsCodecs", "JNLWindowsImage"],
    path: "Tests/WindowsServices/Performance"))
products.append(.executable(name: "jnl-codec-check", targets: ["JNLCodecDiagnostic"]))
targets.append(.executableTarget(name: "JNLCodecDiagnostic",
    dependencies: ["JNLCore", "JNLStudio", "JNLRender", "JNLWindowsImage"],
    path: "Tests/WindowsServices/Codec"))
products.append(.library(name: "JNLWindowsImage", targets: ["JNLWindowsImage"]))
products.append(.executable(name: "JiGuangNegativeLabWindows", targets: ["JNLWindowsApp"]))
cliDependencies.append("JNLWindowsImage")
targets.append(
    .target(
        name: "CJNLWindowsImage",
        path: "Sources/CJNLWindowsImage",
        publicHeadersPath: "include",
        cSettings: [.unsafeFlags(["-I\(codecs)/LibRaw-0.22.3", "-I\(codecs)/Little-CMS-lcms2.18/include"])],
        cxxSettings: [.unsafeFlags(["-fexceptions", "-fcxx-exceptions", "-D_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH"])],
        linkerSettings: [
            .linkedLibrary("gdi32"),
            .linkedLibrary("ole32"),
            .linkedLibrary("windowscodecs"),
            .linkedLibrary("mfplat"),
            .linkedLibrary("mfreadwrite"),
            .linkedLibrary("mfuuid"),
            .linkedLibrary("ws2_32"),
            .unsafeFlags([
                "-Xlinker", "\(codecs)/LibRaw-0.22.3/lib/libraw_static.lib",
                "-Xlinker", "\(codecs)/jpeg-9f/jpeg.lib",
                "-Xlinker", "\(codecs)/zlib-1.4/zlib.lib",
                "-Xlinker", "\(codecs)/Little-CMS-lcms2.18/lcms2.lib"
            ])
        ]
    )
)
targets.append(
    .target(
        name: "JNLWindowsImage",
        dependencies: ["JNLCore", "JNLRender", "JNLStudio", "CJNLWindowsImage", "CJNLAVIF"],
        path: "Sources/JNLWindowsImage"
    )
)
targets.append(
    .testTarget(
        name: "JNLWindowsImageTests",
        dependencies: ["JNLCore", "JNLStudio", "JNLRender", "JNLWindowsImage", "CJNLWindowsImage"],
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
            .linkedLibrary("comdlg32"),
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
targets.append(
    .target(
        name: "CJNLWindowsShare",
        path: "Sources/CJNLWindowsShare",
        publicHeadersPath: "include",
        linkerSettings: [
            .linkedLibrary("ole32"),
            .linkedLibrary("shell32"),
            .linkedLibrary("user32"),
            .linkedLibrary("uuid"),
            .linkedLibrary("windowscodecs")
        ]
    )
)
targets.append(
    .testTarget(
        name: "JNLWindowsShareTests",
        dependencies: ["CJNLWindowsShare"],
        path: "Tests/JNLWindowsShareTests"
    )
)
targets.append(
    .executableTarget(
        name: "JNLWindowsApp",
        dependencies: ["JNLCore", "JNLWindowsCodecs", "JNLWindowsImage", "CJNLWindowsShare", "CJNLWindowsShell", "JNLWindowsBridge", "JNLStudioBridge", "JNLStudio", "JNLRender", "JNLWindowsUpdate"],
        path: "Sources/JNLWindowsApp",
        exclude: ["Bridge"],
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

#if os(macOS) || os(Windows)
products.append(.executable(name: "jnl", targets: ["JNLCommandLine"]))
var proofTests: [Target.Dependency] = ["JNLCore", "JNLStudio", "JNLStudioBridge", "JNLRender"]
#if os(macOS)
proofTests.append("JNLApp")
#else
proofTests += ["JNLWindowsImage", "JNLWindowsCodecs"]
#endif
targets.append(.testTarget(name: "JNLExportProofTests", dependencies: proofTests))

var commandDependencies: [Target.Dependency] = ["JNLCore", "JNLStudio"]
var commandTests: [Target.Dependency] = ["JNLCommandLine", "JNLCore", "JNLStudio"]
var commandResources: [Resource] = [.embedInCode("../../VERSION"), .embedInCode("command.json")]
var commandExcludes: [String] = []
#if os(macOS)
commandDependencies.append("CJNLAVIF")
// Compile the very same adapter, pipeline and kernels as JNLApp (relative
// source links, as in JNLStudioCLI). No application entry point or library.
commandResources.append(.embedInCode("Mac/JNLKernels.metallib"))
commandTests += ["JNLApp", "JNLStudioBridge"]
#else
commandExcludes.append("Mac")
commandDependencies += ["JNLStudioBridge", "JNLWindowsImage", "JNLWindowsCodecs"]
commandTests += ["JNLStudioBridge", "JNLWindowsImage", "JNLWindowsCodecs"]
#endif
targets.append(.executableTarget(name: "JNLCommandLine", dependencies: commandDependencies,
                                 exclude: commandExcludes, resources: commandResources))
targets.append(.testTarget(name: "JNLCommandLineTests", dependencies: commandTests))
#endif

var studioCLI: [Target.Dependency] = ["JNLCore", "JNLStudio", "JNLStudioBridge", "JNLRender"]
#if os(Windows)
studioCLI += ["JNLWindowsImage", "JNLWindowsCodecs"]
#endif

#if os(macOS) || os(Windows)
targets.append(
    .target(
        name: "CJNLAVIF",
        path: "Sources/CJNLAVIF",
        publicHeadersPath: "include",
        cSettings: [.unsafeFlags(["-I\(root)/Vendor/AVIF/include"])],
        linkerSettings: {
            #if os(macOS)
            [.unsafeFlags(["\(root)/Vendor/AVIF/macos-arm64/libavif.a", "-Xlinker", "-dead_strip"])]
            #else
            [.unsafeFlags(["-Xlinker", "\(codecs)/libavif-1.2.1/libavif.lib"])]
            #endif
        }()
    )
)
#endif
#if os(macOS)
targets.append(.executableTarget(name: "JNLStudioCLI", dependencies: studioCLI))
#else
targets.append(.executableTarget(name: "JNLStudioCLI", dependencies: studioCLI,
                                 exclude: ["ImageIOCodec.swift", "CoreTextRasterizer.swift"]))
#endif

targets.append(.target(name: "JNLWindowsUpdate", dependencies: updateDependencies))
targets.append(.testTarget(name: "JNLWindowsUpdateTests", dependencies: ["JNLWindowsUpdate", "JNLStudio"]))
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
// Read the files back with ImageIO on macOS, including the same EXIF and
// TIFF directory writers used after WIC has compressed the pixels.
targets.append(.target(name: "WindowsImageTags", dependencies: ["JNLCore", "JNLStudio"],
                       path: "Sources/JNLWindowsImage",
                       exclude: ["LinearDecoder.swift", "WindowsImageDecoder.swift", "WindowsImageEncoder.swift", "AVIFEncoder.swift", "WindowsTextRasterizer.swift"]))
targets.append(.testTarget(name: "JNLExportWriterTests",
                           dependencies: ["JNLApp", "JNLStudio", "JNLCore", "JNLRender", "JNLStudioBridge", "WindowsImageTags"]))
targets.append(.testTarget(name: "JNLAppTests", dependencies: ["JNLApp", "JNLStudio", "JNLCore"]))
products.append(.executable(name: "JiGuangNegativeLab", targets: ["JNLApp"]))
targets.append(
    .executableTarget(
        name: "JNLApp",
        dependencies: ["JNLCore", "JNLStudio", "CJNLAVIF"],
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
