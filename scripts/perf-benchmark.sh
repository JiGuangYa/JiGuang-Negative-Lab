#!/bin/zsh
set -euo pipefail

project_dir="${0:A:h:h}"
quick=0
keep=0
only=export,preview,library,dust,detail,region
output=""
compare=""
count=""
library_count=""

usage() {
  cat <<'EOF'
Usage: ./scripts/perf-benchmark.sh [--quick] [--only export,preview,library,dust,detail,region]
                                  [--count N] [--library-count N] [--output DIR] [--compare results.json] [--keep]

  --quick     缩小输入，检查全部路径
  --only      只跑指定项目，多个项目用英文逗号分隔
  --count     胶卷张数（默认 24，快速模式 2）
  --output    保存 results.json 和 results.md 的目录（默认 .build/perf-benchmark/ 下的新目录）
  --compare   对比同规模旧结果，标出变化超过 ±15% 的数值
  --keep      保留临时目录，包括合成原片、导出和编译产物
EOF
}

while (( $# )); do
  case "$1" in
    --quick) quick=1 ;;
    --keep) keep=1 ;;
    --only|--output|--compare|--count|--library-count)
      if (( $# < 2 )) || [[ -z "$2" || "$2" == --* ]]; then
        print -u2 -- "$1 缺少参数"
        exit 2
      fi
      case "$1" in
        --only) only="$2" ;;
        --output) output="${2:a}" ;;
        --compare) compare="${2:a}" ;;
        --count) count="$2" ;;
        --library-count) library_count="$2" ;;
      esac
      shift ;;
    --help|-h) usage; exit 0 ;;
    *) print -u2 -- "未知参数：$1"; usage >&2; exit 2 ;;
  esac
  shift
done

if [[ "$only" == ,* || "$only" == *, || "$only" == *,,* ]]; then
  usage >&2
  exit 2
fi
for item in "${(@s:,:)only}"; do
  case "$item" in
    export|preview|library|dust|detail|region) ;;
    *) print -u2 -- "未知项目：$item"; usage >&2; exit 2 ;;
  esac
done
if [[ -n "$count" && "$count" != <1-> ]]; then
  print -u2 -- "--count 需要正整数"
  exit 2
fi
if [[ -n "$library_count" && "$library_count" != <1-> ]]; then
  print -u2 -- "--library-count 需要正整数"
  exit 2
fi
if [[ -n "$compare" && ! -f "$compare" ]]; then
  print -u2 -- "找不到旧结果：$compare"
  exit 2
fi

cd "$project_dir"
export JNL_PERF_COMMIT=$(git rev-parse HEAD)
changes=$(git status --porcelain)
export JNL_PERF_DIRTY=$(( ${#changes} > 0 ))
export JNL_PERF_MODEL=$(sysctl -n hw.model)
export JNL_PERF_CPU=$(sysctl -n machdep.cpu.brand_string)
export JNL_PERF_QUICK=$quick JNL_PERF_ONLY=$only JNL_PERF_COUNT=$count JNL_PERF_LIBRARY_COUNT=$library_count

temp_root="${TMPDIR:-/tmp}"
work=$(mktemp -d "${temp_root%/}/jnl-perf.XXXXXX")
cleanup() {
  if (( keep )); then
    print -- "保留临时目录：$work"
  elif [[ -d "$work" ]]; then
    find "$work" -depth -delete
  fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP
export TMPDIR="$work/" JNL_PERF_ROOT="$work"
if [[ -z "$output" ]]; then
  output="$project_dir/.build/perf-benchmark/$(date +%Y%m%d-%H%M%S)-${work:e}"
fi

./scripts/build-metal-kernels.sh --check
./scripts/build-metal-kernels.sh --swift-shim \
  Sources/JNLApp/Kernels/JNLKernels.metallib "$work/PackageResources.swift"

# Keep split service files and new views in the same build as the benchmark.
app_sources=()
for file in Sources/JNLApp/**/*.swift; do
  if ! grep -Eq '^[[:space:]]*@main([[:space:]]|$)' "$file"; then
    app_sources+=("$file")
  fi
done

flags=(-O -parse-as-library -swift-version 6 -j 8)
swiftc "${flags[@]}" -emit-module -emit-library -module-name JNLCore \
  Sources/JNLCore/*.swift -emit-module-path "$work/JNLCore.swiftmodule" \
  -o "$work/libJNLCore.dylib"

./scripts/build-studio-diagnostics.sh Sources "$work" -swift-version 6 -O -D JNL_PERF_BENCHMARK
bin="$work/jnl-perf"
swiftc "${flags[@]}" -package-name JNL -lJNLStudio -D JNL_PERF_BENCHMARK "${app_sources[@]}" "$work/PackageResources.swift" \
  Tests/JNLPerf*.swift -I "$work" -L "$work" -lJNLCore \
  -Xlinker -rpath -Xlinker "$work" \
  -framework AppKit -framework CoreImage -framework ImageIO -framework Metal \
  -framework UniformTypeIdentifiers -framework Security -o "$bin"

# Release all fixture generation buffers and start each large render cold.
"$bin" prepare
while IFS= read -r scenario; do
  "$bin" "$scenario"
done < "$work/scenarios"
"$bin" report "$output" "$compare"
