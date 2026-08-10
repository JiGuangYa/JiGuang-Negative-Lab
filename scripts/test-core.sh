#!/bin/zsh
set -euo pipefail

project_dir="${0:A:h:h}"
diagnostics_dir="$project_dir/.build/jnl-diagnostics"
mkdir -p "$diagnostics_dir"

xcrun swiftc \
  -parse-as-library \
  "$project_dir/Sources/JNLApp/Models/FilmModels.swift" \
  "$project_dir/Sources/JNLApp/Services/ImagePipeline.swift" \
  "$project_dir/Tests/JNLCoreDiagnostics.swift" \
  -framework AppKit \
  -framework CoreImage \
  -framework ImageIO \
  -framework Metal \
  -framework UniformTypeIdentifiers \
  -o "$diagnostics_dir/jnl-core-diagnostics"

"$diagnostics_dir/jnl-core-diagnostics"
