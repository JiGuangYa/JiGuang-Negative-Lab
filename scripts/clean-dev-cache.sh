#!/bin/zsh
set -euo pipefail

script_dir=${0:A:h}
project_dir=${script_dir:h}
clear_swiftpm=false
clear_build_products=false
keep_fixtures=false

usage() {
    cat <<'EOF'
Usage: ./scripts/clean-dev-cache.sh [options]

Default: clear .build, JNL runtime cache, fixture cache, DerivedData and
project-local .jnl-cache directories.

  --swiftpm         Also remove the project-local .swiftpm directory.
  --build-products  Also remove the project-local Build directory, including
                    ad-hoc apps and release archives.
  --keep-fixtures   Preserve Tests/.fixture-cache downloads.
  --all             Equivalent to --swiftpm --build-products.
  --help            Show this help.
EOF
}

while (( $# > 0 )); do
    case "$1" in
        --swiftpm)
            clear_swiftpm=true
            ;;
        --build-products)
            clear_build_products=true
            ;;
        --keep-fixtures)
            keep_fixtures=true
            ;;
        --all)
            clear_swiftpm=true
            clear_build_products=true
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
    shift
done

delete_tree() {
    # `path` is a special tied array in zsh; declaring it locally replaces
    # PATH inside this function and makes commands such as find disappear.
    local target_path="$1"
    [[ ! -e "$target_path" ]] || /usr/bin/find "$target_path" -depth -delete
    if [[ -e "$target_path" ]]; then
        print -u2 "缓存路径未能完整清理：$target_path"
        return 1
    fi
}

cd "$project_dir"
if command -v swift >/dev/null 2>&1; then
    swift package clean
fi

build_cache="$project_dir/.build"
if [[ "$build_cache" == "$project_dir/.build" && -d "$build_cache" ]]; then
    delete_tree "$build_cache"
fi

project_cache="$HOME/Library/Caches/com.jiguang.negative-lab"
if [[ "$project_cache" == */Library/Caches/com.jiguang.negative-lab && -d "$project_cache" ]]; then
    delete_tree "$project_cache"
fi

fixture_cache="$project_dir/Tests/.fixture-cache"
if [[ "$keep_fixtures" != true && "$fixture_cache" == "$project_dir/Tests/.fixture-cache" && -d "$fixture_cache" ]]; then
    delete_tree "$fixture_cache"
fi

while IFS= read -r -d '' local_cache; do
    delete_tree "$local_cache"
done < <(/usr/bin/find "$project_dir" -maxdepth 2 -type d \( -name "DerivedData" -o -name ".jnl-cache" \) -prune -print0)

if [[ "$clear_swiftpm" == true ]]; then
    swiftpm_cache="$project_dir/.swiftpm"
    if [[ "$swiftpm_cache" == "$project_dir/.swiftpm" && -d "$swiftpm_cache" ]]; then
        delete_tree "$swiftpm_cache"
    fi
fi

if [[ "$clear_build_products" == true ]]; then
    local_build="$project_dir/Build"
    if [[ "$local_build" == "$project_dir/Build" && -d "$local_build" ]]; then
        delete_tree "$local_build"
    fi
fi

print "JNL 开发缓存已清理"
[[ "$clear_swiftpm" != true ]] || print "· 已清理 .swiftpm"
[[ "$clear_build_products" != true ]] || print "· 已清理 Build/（本地 app 与发布包）"
[[ "$keep_fixtures" != true ]] || print "· 已保留 Tests/.fixture-cache"
