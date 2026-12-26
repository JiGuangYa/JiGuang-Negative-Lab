#!/bin/zsh
set -euo pipefail

# Fast deterministic pass (the normal suite):
#   ./scripts/fuzz-inputs.sh
# Long pass with macOS runtime checks:
#   ./scripts/fuzz-inputs.sh --sanitizers

project_dir="${0:A:h:h}"
iterations="${JNL_FUZZ_ITERATIONS:-20000}"
sanitizers=false

while (( $# > 0 )); do
  case "$1" in
    --sanitizers)
      sanitizers=true
      shift
      ;;
    --iterations)
      (( $# >= 2 )) || { print -u2 -- "--iterations 缺少次数"; exit 2; }
      iterations="$2"
      shift 2
      ;;
    --help|-h)
      print -- "用法：$0 [--sanitizers] [--iterations COUNT]"
      exit 0
      ;;
    *)
      print -u2 -- "未知参数：$1"
      exit 2
      ;;
  esac
done

[[ "$iterations" == <-> && "$iterations" -gt 0 ]] || {
  print -u2 -- "次数必须是正整数：$iterations"
  exit 2
}

export DEVELOPER_DIR=/Applications/Xcode-beta.app/Contents/Developer
export HTTPS_PROXY=http://127.0.0.1:7897
export HTTP_PROXY=http://127.0.0.1:7897
export JNL_FUZZ_ITERATIONS="$iterations"

portable_package=$(mktemp -d /tmp/jnl-fuzz-package.XXXXXX)
trap 'rm -rf "$portable_package"' EXIT
mkdir -p "$portable_package/Sources" "$portable_package/Tests"
/usr/bin/ditto "$project_dir/Sources/JNLCore" "$portable_package/Sources/JNLCore"
/usr/bin/ditto "$project_dir/Sources/JNLStudio" "$portable_package/Sources/JNLStudio"
/usr/bin/ditto "$project_dir/Sources/JNLCoreCLI" "$portable_package/Sources/JNLCoreCLI"
/usr/bin/ditto "$project_dir/Tests/JNLCoreTests" "$portable_package/Tests/JNLCoreTests"
/usr/bin/ditto "$project_dir/Tests/JNLStudioTests" "$portable_package/Tests/JNLStudioTests"
cp "$project_dir/scripts/JNLCorePortable.Package.swift" "$portable_package/Package.swift"

run_tests() {
  local sanitizer="$1"
  local -a arguments=(swift test -j 8 --filter 'FormatFuzzTests')
  if [[ "$sanitizer" != none ]]; then arguments+=(--sanitize "$sanitizer"); fi
  (cd "$portable_package" && /tmp/jnl-r6/slot.sh swift "${arguments[@]}")
}

if [[ "$sanitizers" == true ]]; then
  run_tests address
  run_tests undefined
else
  run_tests none
fi
