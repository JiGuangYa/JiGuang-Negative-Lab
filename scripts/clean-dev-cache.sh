#!/bin/zsh
set -euo pipefail

script_dir=${0:A:h}
project_dir=${script_dir:h}

cd "$project_dir"
xcrun swift package clean

build_cache="$project_dir/.build"
if [[ "$build_cache" == "$project_dir/.build" && -d "$build_cache" ]]; then
    rm -rf "$build_cache"
fi

project_cache="$HOME/Library/Caches/com.jiguang.negative-lab"
if [[ "$project_cache" == */Library/Caches/com.jiguang.negative-lab && -d "$project_cache" ]]; then
    rm -rf "$project_cache"
fi

fixture_cache="$project_dir/Tests/.fixture-cache"
if [[ "$fixture_cache" == "$project_dir/Tests/.fixture-cache" && -d "$fixture_cache" ]]; then
    find "$fixture_cache" -depth -delete
fi

find "$project_dir" -maxdepth 2 -type d \( -name "DerivedData" -o -name ".jnl-cache" \) -prune -exec rm -rf {} +
echo "JNL 开发缓存已清理"
