#!/bin/zsh
set -euo pipefail

project_dir="${0:A:h:h}"
baseline_ref="main"
keep_dir=""
with_public_fixtures=false

usage() {
  cat <<'EOF'
Usage: ./scripts/gpu-render-parity.sh [--baseline REF] [--keep DIR] [--with-public-fixtures] [--legacy-tone]

Renders the same scenarios through the full GPU ImagePipeline twice, once
built from the baseline Git revision and once from the working tree, then
compares every preview and 16-bit TIFF export pixel by pixel. Fails when any
output differs by more than 1/255. Run it after editing the Core Image kernels.

  --baseline REF          Revision to compare against (default: main).
  --keep DIR              Keep both render folders in DIR for inspection. DIR
                          must not already hold a baseline or candidate folder.
  --legacy-tone           Render every scenario without a tone model, as
                          photos saved before 0.22 are stored, to compare
                          their rendering with a baseline older than 0.22.
  --with-public-fixtures  Fetch the pinned CC0 fixtures first; otherwise the
                          Ektar and ColorChecker scenarios run only if cached.
EOF
}

while (( $# > 0 )); do
  case "$1" in
    --baseline)
      if (( $# < 2 )); then
        print -u2 -- "--baseline 缺少 Git 修订"
        exit 2
      fi
      baseline_ref="$2"
      shift 2
      ;;
    --keep)
      if (( $# < 2 )); then
        print -u2 -- "--keep 缺少目录"
        exit 2
      fi
      keep_dir="${2:A}"
      shift 2
      ;;
    --with-public-fixtures)
      with_public_fixtures=true
      shift
      ;;
    --legacy-tone)
      export JNL_RENDER_PRE_022_TONE=1
      shift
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

# Never delete what is already in the caller's folder.
if [[ -n "$keep_dir" && ( -e "$keep_dir/baseline" || -e "$keep_dir/candidate" ) ]]; then
  print -u2 "$keep_dir 中已有 baseline 或 candidate，请换一个目录或先自行移走。"
  exit 2
fi

cd "$project_dir"
baseline_commit=$(git rev-parse --verify --quiet "$baseline_ref^{commit}") || {
  print -u2 "无法解析基线修订：$baseline_ref"
  exit 2
}

# Compare only a metallib that matches the working-tree kernel source.
"$project_dir/scripts/build-metal-kernels.sh" --check

if [[ "$with_public_fixtures" == true ]]; then
  "$project_dir/scripts/fetch-public-fixtures.sh"
fi

work_dir=$(mktemp -d /tmp/jnl-gpu-parity.XXXXXX)
cleanup() {
  [[ ! -d "$work_dir" ]] || find "$work_dir" -depth -delete
}
# zsh 5.9 skips the EXIT trap when `set -e` fires inside a function such as
# build_renderer, so clean up on ZERR too.
trap cleanup EXIT ZERR

# Builds Tests/JNLRenderDigest.swift and its fixtures (always from the
# working tree) against the JNLCore and app sources under $1, the way
# test-core.sh builds the diagnostics.
build_renderer() {
  local sources="$1"
  local out="$2"
  local -a warning_flags=("${@:3}")
  mkdir -p "$out"
  swiftc \
    -parse-as-library \
    -emit-module \
    -emit-library \
    -package-name JNL \
    -module-name JNLCore \
    "${warning_flags[@]}" \
    "$sources"/JNLCore/*.swift \
    -emit-module-path "$out/JNLCore.swiftmodule" \
    -o "$out/libJNLCore.dylib"

  local -a model_sources=()
  if [[ -d "$sources/JNLStudio" ]]; then
    "$project_dir/scripts/build-studio-diagnostics.sh" "$sources" "$out" "${warning_flags[@]}"
    model_sources=(-package-name JNL -lJNLStudio)
  else
    model_sources=("$sources/JNLApp/Models/FilmModels.swift" "$sources/JNLApp/Models/ExportQueueModels.swift")
  fi

  local -a kernel_sources=()
  local metallib="$sources/JNLApp/Kernels/JNLKernels.metallib"
  if [[ -f "$metallib" ]]; then
    "$project_dir/scripts/build-metal-kernels.sh" --swift-shim "$metallib" "$out/PackageResources.swift"
    kernel_sources+=("$out/PackageResources.swift")
  fi

  # Without the codec module this file is a stub, the digest writes no AVIF.
  local -a codec_sources=()
  [[ -f "$sources/JNLApp/Services/AVIFEncoder.swift" ]] && codec_sources+=("$sources/JNLApp/Services/AVIFEncoder.swift")

  swiftc \
    -parse-as-library \
    "${warning_flags[@]}" \
    "${model_sources[@]}" \
    "$sources/JNLApp/Services/ImagePipeline.swift" \
    "${codec_sources[@]}" \
    "${kernel_sources[@]}" \
    "$project_dir/Tests/JNLRenderFixtures.swift" \
    "$project_dir/Tests/JNLRenderDigest.swift" \
    -I "$out" \
    -L "$out" \
    -lJNLCore \
    -Xlinker -rpath \
    -Xlinker "$out" \
    -framework AppKit \
    -framework CoreImage \
    -framework ImageIO \
    -framework Metal \
    -framework UniformTypeIdentifiers \
    -o "$out/jnl-render-digest"
}

baseline_sources="$work_dir/baseline-tree"
mkdir -p "$baseline_sources"
git archive "$baseline_commit" Sources | tar -x -C "$baseline_sources"

print "· 基线 ${baseline_ref} (${baseline_commit[1,12]})"
# Older revisions may still use APIs that are deprecated today; their
# warnings are not actionable here.
build_renderer "$baseline_sources/Sources" "$work_dir/baseline-build" -suppress-warnings
print "· 工作树"
build_renderer "$project_dir/Sources" "$work_dir/candidate-build"

"$work_dir/baseline-build/jnl-render-digest" render "$work_dir/baseline"
"$work_dir/candidate-build/jnl-render-digest" render "$work_dir/candidate"

compare_status=0
"$work_dir/candidate-build/jnl-render-digest" compare "$work_dir/baseline" "$work_dir/candidate" || compare_status=$?

if [[ -n "$keep_dir" ]]; then
  mkdir -p "$keep_dir"
  cp -R "$work_dir/baseline" "$work_dir/candidate" "$keep_dir/"
  print "· 渲染结果已保留在 $keep_dir"
fi
exit $compare_status
