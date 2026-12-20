#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
models=Sources/JNLApp/Models
services=Sources/JNLApp/Services
pipeline="$services/ImagePipeline.swift"
kernels=Sources/JNLApp/Kernels/JNLKernels.metallib
model_sources=("$models/FilmModels.swift" "$models/ExportQueueModels.swift")
work=$(mktemp -d /tmp/jnl-portable-parity.XXXXXX)
trap 'rm -rf "$work"' EXIT
export JNL_LIBRARY_PATH="$work/library" JNL_PRESETS_PATH="$work/presets" JNL_DEFAULTS_SUITE="jnl.parity.$(uuidgen)"
export JNL_FILM_STRIP_TEMPLATES_PATH="$work/templates" JNL_COLOR_LOOKS_PATH="$work/looks"
export JNL_EXPORT_QUEUE_PATH="$work/queue" JNL_EXPORT_DESTINATION_PATH="$work/output"
unset JNL_REAL_RAW_SAMPLE JNL_REAL_RAW_SAMPLE_SECOND JNL_RENDER_PRE_022_TONE
nice -n 10 swift build -c release --target JNLRender -j 3
bin=$(swift build -c release --show-bin-path)
# Swift Build emits one relocatable object per module. Classic SwiftPM
# emits separate objects under the target directories.
if [[ -f "$bin/JNLCore.o" ]]; then
    core=("$bin/JNLCore.o")
    render=("$bin/JNLRender.o")
    module_dir="$bin"
else
    core=("$bin"/JNLCore.build/*.o)
    render=("$bin"/JNLRender.build/*.o)
    module_dir="$bin/Modules"
fi
if [[ "${1:-}" == --probe ]]; then
    nice -n 10 swiftc -O -parse-as-library -I "$module_dir" "${core[@]}" Tests/PortableFilterProbe.swift -o "$work/probe"
    nice -n 10 "$work/probe" "$work"
    nice -n 10 swiftc -O -whole-module-optimization -parse-as-library -I "$module_dir" "${core[@]}" \
        Sources/JNLRender/*.swift Tests/PortableResiduals.swift -o "$work/residuals"
    nice -n 10 "$work/residuals" "$work"
    cmp "$work/Responses.swift" Sources/JNLRender/Responses.swift
    exit
fi
scripts/fetch-public-fixtures.sh
scripts/build-metal-kernels.sh --check
scripts/build-metal-kernels.sh --swift-shim "$kernels" "$work/PackageResources.swift"
{ cat "$pipeline"; echo; cat Tests/PortableReference.swift; } >"$work/Reference.swift"
nice -n 10 swiftc -O -whole-module-optimization -parse-as-library -D JNL_PORTABLE_PARITY \
  "${model_sources[@]}" "$work/Reference.swift" "$work/PackageResources.swift" \
  Sources/JNLRenderBench/BenchmarkFixture.swift Tests/JNLRenderFixtures.swift Tests/JNLRenderDigest.swift Tests/PortableRenderParity.swift \
  -I "$module_dir" "${core[@]}" "${render[@]}" \
  -framework AppKit -framework CoreImage -framework ImageIO -framework Metal -framework UniformTypeIdentifiers \
  -o "$work/parity"
nice -n 10 "$work/parity" "$work" "$@"
