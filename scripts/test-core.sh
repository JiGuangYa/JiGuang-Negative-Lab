#!/bin/zsh
set -euo pipefail

project_dir="${0:A:h:h}"
portable_scratch=$(mktemp -d /tmp/jnl-portable-tests.XXXXXX)
diagnostics_dir=$(mktemp -d /tmp/jnl-diagnostics.XXXXXX)

cleanup() {
  [[ ! -d "$portable_scratch" ]] || find "$portable_scratch" -depth -delete
  [[ ! -d "$diagnostics_dir" ]] || find "$diagnostics_dir" -depth -delete
}
trap cleanup EXIT

# Swift 6.4 Command Line Tools currently ship Swift Testing outside the
# default runtime search paths. Keep this local workaround in the script; the
# official Windows toolchain does not require these macOS-only flags.
xcrun swift test \
  --scratch-path "$portable_scratch" \
  --filter JNLCoreTests \
  -Xswiftc -plugin-path \
  -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing \
  -Xlinker -rpath \
  -Xlinker /Library/Developer/CommandLineTools/Library/Developer/Frameworks \
  -Xlinker -rpath \
  -Xlinker /Library/Developer/CommandLineTools/Library/Developer/usr/lib

xcrun swift run \
  --scratch-path "$portable_scratch" \
  jnl-core-cli self-test

xcrun swiftc \
  -parse-as-library \
  -emit-module \
  -emit-library \
  -module-name JNLCore \
  "$project_dir"/Sources/JNLCore/*.swift \
  -emit-module-path "$diagnostics_dir/JNLCore.swiftmodule" \
  -o "$diagnostics_dir/libJNLCore.dylib"

xcrun swiftc \
  -parse-as-library \
  "$project_dir/Sources/JNLApp/Models/FilmModels.swift" \
  "$project_dir/Sources/JNLApp/Models/ExportQueueModels.swift" \
  "$project_dir/Sources/JNLApp/Services/ImagePipeline.swift" \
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

"$diagnostics_dir/jnl-core-diagnostics"
