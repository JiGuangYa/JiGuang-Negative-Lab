#!/usr/bin/env bash
set -euo pipefail

# Runs the Foundation-only JNLCore tests and CLI checks on Linux
# (swift-corelibs-foundation). The hosted Linux workflow runs this inside the
# official Swift image; the same check can be reproduced locally with:
#
#   docker run --rm -v "$PWD:/jnl:ro" -w /jnl swift:6.3.2-noble \
#     ./scripts/test-core-linux.sh
#
# On Linux, Package.swift contains only JNLCore, JNLCoreCLI and JNLCoreTests,
# so no AppKit or Windows target is parsed.

project_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

if [[ "$(uname -s)" != "Linux" ]]; then
  echo "test-core-linux.sh 只用于 Linux；macOS 请运行 ./scripts/test-core.sh" >&2
  exit 2
fi

# A private scratch directory keeps Linux build products out of a macOS
# checkout's .build when the source tree is bind-mounted into a container,
# and lets the source mount stay read-only.
scratch_path=$(mktemp -d "${TMPDIR:-/tmp}/jnl-linux-core.XXXXXX")
trap 'rm -rf "$scratch_path"' EXIT

swiftpm_args=(--package-path "$project_dir" --scratch-path "$scratch_path")

swift --version

swift test "${swiftpm_args[@]}"

swift build "${swiftpm_args[@]}" --product jnl-core-cli
cli="$(swift build "${swiftpm_args[@]}" --show-bin-path)/jnl-core-cli"

# The CLI prints pretty-printed, key-sorted JSON; top-level members are
# indented by exactly two spaces, which keeps nested aperture fields such as
# "width" from satisfying a top-level check.
require_field() {
  local report="$1" key="$2" value="$3" message="$4"
  if ! grep -Eq "^  \"$key\" *: *$value,?\$" <<<"$report"; then
    echo "$message" >&2
    exit 1
  fi
}

self_test_report=$("$cli" self-test)
printf '%s\n' "$self_test_report"
require_field "$self_test_report" status '"pass"' \
  "JNLCore self-test 没有报告 pass"
require_field "$self_test_report" flatImageUsedSafeFallback true \
  "JNLCore self-test 的平场安全回退检查未通过"
require_field "$self_test_report" ppmRoundTripPassed true \
  "JNLCore self-test 的 PPM 往返检查未通过"
require_field "$self_test_report" negativeDevelopmentPassed true \
  "JNLCore self-test 的负片显影检查未通过"

# Exercise Foundation file I/O on Linux: write a 2×1 P6 file, analyze it and
# develop it to a second PPM, as the Windows workflow does for WIC input.
fixture="$scratch_path/jnl-linux-smoke.ppm"
developed="$scratch_path/jnl-linux-developed.ppm"
printf 'P6\n2 1\n255\n\xff\x00\x00\x00\xff\x00' > "$fixture"

analysis_report=$("$cli" analyze "$fixture")
printf '%s\n' "$analysis_report"
require_field "$analysis_report" width 2 "PPM 分析返回了错误的宽度"
require_field "$analysis_report" height 1 "PPM 分析返回了错误的高度"

development_report=$("$cli" develop "$fixture" "$developed")
printf '%s\n' "$development_report"
require_field "$development_report" inputWidth 2 "PPM 显影返回了错误的宽度"
require_field "$development_report" inputHeight 1 "PPM 显影返回了错误的高度"
if [[ "$(head -c 2 "$developed" 2>/dev/null)" != "P6" ]]; then
  echo "PPM 显影没有写出 P6 文件" >&2
  exit 1
fi
