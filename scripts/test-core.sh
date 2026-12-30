#!/bin/zsh
set -euo pipefail

project_dir="${0:A:h:h}"
node "$project_dir/scripts/check-parity.mjs" --strict
node "$project_dir/scripts/check-localization.mjs"
shared_only=false
store_only=false
deployment_target=""

usage() {
  cat <<'EOF'
Usage: ./scripts/test-core.sh [--shared-only | --store-only] [--deployment-target VERSION]

  --shared-only               Run portable JNLCore and JNLStudio tests and CLI self-test only.
  --store-only                Build and run the headless macOS store diagnostics only.
  --deployment-target VERSION Override SwiftPM's macOS target for hosted CI.
EOF
}

while (( $# > 0 )); do
  case "$1" in
    --shared-only)
      shared_only=true
      shift
      ;;
    --store-only)
      store_only=true
      shift
      ;;
    --deployment-target)
      if (( $# < 2 )); then
        print -u2 -- "--deployment-target 缺少版本号"
        exit 2
      fi
      deployment_target="$2"
      shift 2
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    *)
      print -u2 "未知参数：$1"
      usage >&2
      exit 2
      ;;
  esac
done

if [[ "$store_only" == true && ( "$shared_only" == true || -n "$deployment_target" ) ]]; then
  usage >&2
  exit 2
fi

portable_scratch=$(mktemp -d /tmp/jnl-portable-tests.XXXXXX)
diagnostics_dir=$(mktemp -d /tmp/jnl-diagnostics.XXXXXX)
portable_package=""
stitch_package=$(mktemp -d /tmp/jnl-stitch-package.XXXXXX)

cleanup() {
  [[ ! -d "$stitch_package" ]] || find "$stitch_package" -depth -delete
  [[ ! -d "$portable_scratch" ]] || find "$portable_scratch" -depth -delete
  [[ ! -d "$diagnostics_dir" ]] || find "$diagnostics_dir" -depth -delete
  [[ -z "$portable_package" || ! -d "$portable_package" ]] || find "$portable_package" -depth -delete
}
trap cleanup EXIT

swift_compiler=$(command -v swiftc)
kernel_resources="$diagnostics_dir/PackageResources.swift"

# Build against the host OS with swiftc. This keeps the macOS 27 SwiftUI
# executable out of the headless tests on the hosted runner.
build_store_diagnostics() {
  # Compile each shared module in one pass instead of parsing it once
  # per file. Keep the diagnostics unoptimized with assertions enabled.
  local -a module_flags=(-whole-module-optimization -Onone)
  # The app's Core Image kernels ship as a prebuilt metallib. Refuse to test a
  # library that no longer matches its Metal source.
  "$project_dir/scripts/build-metal-kernels.sh" --check
  # SwiftPM embeds the metallib as PackageResources; these direct swiftc builds
  # get the same declaration from a generated file.
  "$project_dir/scripts/build-metal-kernels.sh" --swift-shim \
    "$project_dir/Sources/JNLApp/Kernels/JNLKernels.metallib" \
    "$kernel_resources"

  $swift_compiler \
    "${module_flags[@]}" \
    -parse-as-library \
    -emit-module \
    -emit-library \
    -package-name JNL \
    -module-name JNLCore \
    "$project_dir"/Sources/JNLCore/*.swift \
    -emit-module-path "$diagnostics_dir/JNLCore.swiftmodule" \
    -o "$diagnostics_dir/libJNLCore.dylib"

  "$project_dir/scripts/build-studio-diagnostics.sh" "$project_dir/Sources" "$diagnostics_dir" \
    "${module_flags[@]}" -D JNL_STORE_DIAGNOSTICS

  $swift_compiler \
    -parse-as-library \
    -D JNL_STORE_DIAGNOSTICS \
    -package-name JNL -lJNLStudio \
    "$project_dir/Sources/JNLApp/Services/ImagePipeline.swift" \
    "$project_dir/Sources/JNLApp/Services/CoreImageStudioEngine.swift" \
    "$project_dir/Sources/JNLApp/Services/CoreTextRasterizer.swift" \
    "$project_dir/Sources/JNLApp/Services/AppKitPlatformServices.swift" \
    "$project_dir/Sources/JNLApp/Services/AVIFEncoder.swift" \
    "$project_dir/Sources/JNLApp/Services/AVFoundationVideoEncoder.swift" \
    "$project_dir/Sources/JNLApp/Services/SystemPrinter.swift" \
    "$project_dir/Sources/JNLApp/Views/Components/HealSpotOutline.swift" \
    "$kernel_resources" \
    "$project_dir/Tests/JNLStoreDiagnostics.swift" \
    -I "$diagnostics_dir" \
    -L "$diagnostics_dir" \
    -lJNLCore \
    -Xlinker -rpath \
    -Xlinker "$diagnostics_dir" \
    -framework AppKit \
    -framework CoreImage \
    -framework ImageIO \
    -framework Metal \
    -framework UniformTypeIdentifiers \
    -o "$diagnostics_dir/jnl-store-diagnostics"
}

if [[ "$store_only" == true ]]; then
  build_store_diagnostics
  "$diagnostics_dir/jnl-store-diagnostics"
  exit 0
fi

package_under_test="$project_dir"
if [[ "$shared_only" == true ]]; then
  # `swift test` builds every macOS package product, even when a test filter is
  # supplied. Stage a minimal package graph so the stable macOS 26 CI runner
  # never parses or compiles the macOS 27 AppKit target.
  portable_package=$(mktemp -d /tmp/jnl-shared-package.XXXXXX)
  mkdir -p "$portable_package/Sources" "$portable_package/Tests"
  /usr/bin/ditto "$project_dir/Sources/JNLCore" "$portable_package/Sources/JNLCore"
  /usr/bin/ditto "$project_dir/Sources/JNLCoreCLI" "$portable_package/Sources/JNLCoreCLI"
  /usr/bin/ditto "$project_dir/Tests/JNLCoreTests" "$portable_package/Tests/JNLCoreTests"
  /usr/bin/ditto "$project_dir/Sources/JNLStudio" "$portable_package/Sources/JNLStudio"
  /usr/bin/ditto "$project_dir/Tests/JNLStudioTests" "$portable_package/Tests/JNLStudioTests"
  /usr/bin/ditto "$project_dir/Support/Localization" "$portable_package/Support/Localization"
  cp "$project_dir/scripts/JNLCorePortable.Package.swift" "$portable_package/Package.swift"
  package_under_test="$portable_package"
fi

swift_driver=$(command -v swift)
swiftpm_platform_args=()
if [[ -n "$deployment_target" ]]; then
  if [[ "$deployment_target" != <->(|.<->)(|.<->) ]]; then
    print -u2 "无效的 macOS 部署版本：$deployment_target"
    exit 2
  fi
  machine_arch=$(uname -m)
  if [[ "$machine_arch" != "arm64" && "$machine_arch" != "x86_64" ]]; then
    print -u2 "无法为架构 $machine_arch 构造 macOS target triple"
    exit 2
  fi
  swiftpm_platform_args=(--triple "$machine_arch-apple-macosx$deployment_target")
fi

toolchain_args=("${swiftpm_platform_args[@]}")

# Apple Swift 6.4 Command Line Tools place Swift Testing outside the default
# runtime search path. Apply the workaround only for that exact toolchain; a
# Swift toolchain installed by CI remains selected through PATH.
swift_version=$($swift_driver --version)
testing_plugin="/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
testing_frameworks="/Library/Developer/CommandLineTools/Library/Developer/Frameworks"
testing_runtime="/Library/Developer/CommandLineTools/Library/Developer/usr/lib"
if [[ "$swift_version" == *"Swift version 6.4"* && -d "$testing_plugin" ]]; then
  toolchain_args+=(
    -Xswiftc -plugin-path
    -Xswiftc "$testing_plugin"
    -Xlinker -rpath
    -Xlinker "$testing_frameworks"
    -Xlinker -rpath
    -Xlinker "$testing_runtime"
  )
fi

# Joining shots compares many pairs of pictures: minutes in a debug build,
# seconds in an optimised one. It needs nothing but JNLCore.
mkdir -p "$stitch_package/Sources" "$stitch_package/Tests/JNLCoreTests"
/usr/bin/ditto "$project_dir/Sources/JNLCore" "$stitch_package/Sources/JNLCore"
cp "$project_dir/Tests/JNLCoreTests/StitchingTests.swift" "$stitch_package/Tests/JNLCoreTests/"
cat > "$stitch_package/Package.swift" <<'EOF'
// swift-tools-version: 6.3
import PackageDescription
let package = Package(name: "JNLStitching", platforms: [.macOS("15.0")], targets: [
    .target(name: "JNLCore"), .testTarget(name: "JNLCoreTests", dependencies: ["JNLCore"]),
])
EOF
JNL_STITCH_ALL=1 $swift_driver test -c release -Xswiftc -enable-testing \
  --package-path "$stitch_package" "${toolchain_args[@]}" > "$stitch_package/log" 2>&1 &
stitching=$!

$swift_driver test \
  --package-path "$package_under_test" \
  --scratch-path "$portable_scratch" \
  --filter 'JNL(Core|Studio|StudioBridge)Tests' \
  "${toolchain_args[@]}"

if ! wait $stitching; then
  cat "$stitch_package/log"
  exit 1
fi
grep -E '^STITCH|Test run with' "$stitch_package/log"

$swift_driver run \
  --package-path "$package_under_test" \
  --scratch-path "$portable_scratch" \
  "${swiftpm_platform_args[@]}" \
  jnl-core-cli self-test

if [[ "$shared_only" == true ]]; then
  exit 0
fi

(cd "$project_dir" && node scripts/generate-bridge.mjs --check)

build_store_diagnostics

$swift_compiler \
  -parse-as-library \
  -package-name JNL -lJNLStudio \
  "$project_dir/Sources/JNLApp/Services/ImagePipeline.swift" \
  "$project_dir/Sources/JNLApp/Services/AVIFEncoder.swift" \
  "$kernel_resources" \
  "$project_dir/Tests/JNLRenderFixtures.swift" \
  "$project_dir/Tests/JNLKernelRenderDiagnostics.swift" \
  "$project_dir/Tests/JNLCoreDiagnostics.swift" \
  -I "$diagnostics_dir" \
  -L "$diagnostics_dir" \
  -lJNLCore \
  -Xlinker -rpath \
  -Xlinker "$diagnostics_dir" \
  -framework AppKit \
  -framework CoreImage \
  -framework ImageIO \
  -framework Metal \
  -framework UniformTypeIdentifiers \
  -o "$diagnostics_dir/jnl-core-diagnostics"

# Automatic updates: manifest, signatures, staging, the atomic swap and the
# localized strings. Needs no network and no installed app.
$swift_compiler \
  -parse-as-library \
  -package-name JNL -I "$diagnostics_dir" -L "$diagnostics_dir" -lJNLStudio -lJNLCore \
  -Xlinker -rpath -Xlinker "$diagnostics_dir" \
  "$project_dir/Sources/JNLApp/Services/UpdateInstaller.swift" \
  "$project_dir/Sources/JNLApp/Services/UpdateDownload.swift" \
  "$project_dir/Tests/JNLUpdateDiagnostics.swift" \
  -framework AppKit \
  -framework Security \
  -o "$diagnostics_dir/jnl-update-diagnostics"

"$diagnostics_dir/jnl-update-diagnostics" "$project_dir"
/bin/zsh "$project_dir/Tests/JNLPublishDiagnostics.sh"

"$diagnostics_dir/jnl-store-diagnostics"

"$diagnostics_dir/jnl-core-diagnostics"
