#!/bin/zsh
set -euo pipefail

project_dir="${0:A:h:h}"
version=$(tr -d '[:space:]' < "$project_dir/VERSION")
app_path="$project_dir/Build/JiGuang Negative Lab.app"
archive_path="$project_dir/Build/JiGuang-Negative-Lab-$version-macOS.zip"
verify_dir=$(mktemp -d /tmp/jnl-release-verify.XXXXXX)
trap 'rm -rf "$verify_dir"' EXIT

"$project_dir/scripts/build-app.sh" release >/dev/null
xattr -cr "$app_path"
codesign --force --deep --sign - "$app_path"
codesign --verify --deep --strict "$app_path"

ditto -c -k --norsrc --keepParent "$app_path" "$archive_path"
ditto -x -k "$archive_path" "$verify_dir"
codesign --verify --deep --strict "$verify_dir/JiGuang Negative Lab.app"

echo "$archive_path"
