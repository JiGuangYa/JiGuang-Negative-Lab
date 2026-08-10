#!/bin/zsh
set -euo pipefail

project_dir="${0:A:h:h}"
diagnostics_dir="$project_dir/.build/jnl-diagnostics"
mkdir -p "$diagnostics_dir"

xcrun swiftc \
  -parse-as-library \
  -emit-module \
  -emit-library \
  -module-name JNLCore \
  "$project_dir/Sources/JNLCore/FilmAnalysis.swift" \
  -emit-module-path "$diagnostics_dir/JNLCore.swiftmodule" \
  -o "$diagnostics_dir/libJNLCore.dylib"

xcrun swiftc \
  -parse-as-library \
  "$project_dir/Sources/JNLApp/Models/FilmModels.swift" \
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
