#!/usr/bin/env bash
set -euo pipefail

# Long deterministic library-store model run. The normal gate remains the
# default 100 rounds × 40 steps. Override both values when a shorter diagnostic
# run is useful, for example JNL_MODEL_ROUNDS=20 JNL_MODEL_STEPS=80 "$0".
rounds="${JNL_MODEL_ROUNDS:-4000}"
steps="${JNL_MODEL_STEPS:-40}"
start="${JNL_MODEL_START:-0}"

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode-beta.app/Contents/Developer}"
export HTTPS_PROXY="${HTTPS_PROXY:-http://127.0.0.1:7897}"
export HTTP_PROXY="${HTTP_PROXY:-http://127.0.0.1:7897}"

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
exec /tmp/jnl-r6/slot.sh swift env JNL_MODEL_START="$start" JNL_MODEL_ROUNDS="$rounds" JNL_MODEL_STEPS="$steps" \
    swift test -j 8 --filter 'LibraryModelBasedTests'
