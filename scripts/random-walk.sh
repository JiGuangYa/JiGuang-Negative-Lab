#!/usr/bin/env bash
# Random commands and sliders on made-up libraries, many more than the normal
# tests run: undo, redo, saving, locked photos and the trash must hold.
#   scripts/random-walk.sh [walks, default 400] [first walk, default 1]
# A walk always does the same for the same number. JNL_WALK_STEPS sets its length.
set -euo pipefail
cd "$(dirname "$0")/.."
JNL_WALK_COUNT="${1:-400}" JNL_WALK_START="${2:-1}" swift test --filter RandomWalkTests
