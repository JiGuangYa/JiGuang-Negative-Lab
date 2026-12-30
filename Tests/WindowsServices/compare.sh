#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h:h}"
work="$PWD/.build/codec-diagnostic"
mkdir -p "$work" "$2" "$3"
export JNL_LIBRARY_PATH="$work/library" JNL_PRESETS_PATH="$work/presets" JNL_DEFAULTS_SUITE="jnl.codec.$(uuidgen)"
export JNL_FILM_STRIP_TEMPLATES_PATH="$work/templates" JNL_COLOR_LOOKS_PATH="$work/looks"
export JNL_EXPORT_QUEUE_PATH="$work/queue" JNL_EXPORT_DESTINATION_PATH="$work/output"
for target in JNLStudio JNLRender; do nice -n 10 swift build -c release --target "$target" -j 3; done
bin=$(swift build -c release --show-bin-path)
scripts/build-metal-kernels.sh --swift-shim Sources/JNLApp/Kernels/JNLKernels.metallib "$work/PackageResources.swift"
{ cat Sources/JNLApp/Services/ImagePipeline.swift; echo; sed '/    func reference(/,$d' Tests/PortableReference.swift; echo '}'; } > "$work/Reference.swift"
package=$(basename "$PWD" | LC_ALL=C tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9_]/_/g')
nice -n 10 swiftc -O -parse-as-library -package-name "$package" "$work/Reference.swift" "$work/PackageResources.swift" \
  Sources/JNLApp/Services/AVIFEncoder.swift \
  Tests/WindowsServices/Codec/Diagnostic.swift -I "$bin" "$bin"/JNL{Core,Studio,Render}.o -o "$work/compare"
nice -n 10 "$work/compare" "$@"
if [[ "$1" == fixtures ]]; then
  cwebp -quiet -lossless "$2/rgb8.png" -o "$2/photo.webp"
  nice -n 10 ffmpeg -loglevel error -y -i "$2/rgb8.png" -frames:v 1 -c:v libaom-av1 -still-picture 1 "$2/photo.avif"
fi
