#!/bin/zsh
set -euo pipefail

project_dir="${0:A:h:h}"
version=$(tr -d '[:space:]' < "$project_dir/VERSION")
app_path="$project_dir/Build/JiGuang Negative Lab.app"
archive_path="$project_dir/Build/JiGuang-Negative-Lab-$version-macOS.zip"
stage_dir=$(mktemp -d /tmp/jnl-release-stage.XXXXXX)
verify_dir=$(mktemp -d /tmp/jnl-release-verify.XXXXXX)
staged_app="$stage_dir/JiGuang Negative Lab.app"

cleanup() {
    [[ ! -d "$stage_dir" ]] || find "$stage_dir" -depth -delete
    [[ ! -d "$verify_dir" ]] || find "$verify_dir" -depth -delete
}
trap cleanup EXIT

"$project_dir/scripts/build-app.sh" release >/dev/null
# The project may live in a File Provider-backed Documents folder, which can
# immediately restore FinderInfo after xattr removal. Sign the release copy in
# /tmp so the archive remains deterministic and codesign-safe.
ditto "$app_path" "$staged_app"
xattr -cr "$staged_app"
codesign --force --deep --sign - "$staged_app"
codesign --verify --deep --strict "$staged_app"

ditto -c -k --norsrc --keepParent "$staged_app" "$archive_path"
ditto -x -k "$archive_path" "$verify_dir"
codesign --verify --deep --strict "$verify_dir/JiGuang Negative Lab.app"

echo "$archive_path"
