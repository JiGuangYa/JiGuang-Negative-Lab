#!/bin/zsh
# Shared by the direct swiftc diagnostics, the benchmark and GPU parity.
# The package name makes the same package-scoped API available as SwiftPM.
set -euo pipefail
sources="$1"
out="$2"
shift 2
swiftc -parse-as-library -package-name JNL -module-name JNLStudio \
  -emit-module -emit-library -enable-testing "$@" \
  "$sources"/JNLStudio/**/*.swift -I "$out" -L "$out" -lJNLCore \
  -emit-module-path "$out/JNLStudio.swiftmodule" -o "$out/libJNLStudio.dylib"
