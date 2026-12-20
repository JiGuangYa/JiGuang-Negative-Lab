#!/bin/zsh
set -euo pipefail

project_dir="${0:A:h:h}"
# A file called a Release package is never allowed to bypass the reproducible
# public-fixture gate or the exact annotated-tag gate. The two legacy flags are
# still accepted below as harmless no-ops so old release notes remain runnable.
preflight_args=(--with-public-fixtures --require-tag)

usage() {
    cat <<'EOF'
Usage: ./scripts/package-release.sh [options]

Always runs the complete release preflight and rebuilds the app before creating
an archive. Pinned public fixtures and the exact annotated v<VERSION> tag are
mandatory. Only release-strength options are accepted:

  --real-raw PATH         Require the private real camera-RAW integration gate.
  --with-public-fixtures  Accepted for compatibility; already mandatory.
  --require-tag           Accepted for compatibility; already mandatory.
  --help                  Show this help without building or packaging.

--metadata-only and --allow-dirty are intentionally rejected because they can
weaken a release package gate.
EOF
}

while (( $# > 0 )); do
    case "$1" in
        --with-public-fixtures|--require-tag)
            shift
            ;;
        --real-raw)
            if (( $# < 2 )); then
                print -u2 -- "--real-raw 缺少文件路径"
                exit 2
            fi
            preflight_args+=("$1" "$2")
            shift 2
            ;;
        --metadata-only|--allow-dirty)
            print -u2 "package-release 拒绝会弱化正式发布门禁的参数：$1"
            exit 2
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

version=$(tr -d '[:space:]' < "$project_dir/VERSION")
# Pin the tagged commit now. The checkout must not move while the preflight
# tests and builds, and the packaged app must name exactly this commit.
release_commit=$(git -C "$project_dir" rev-parse -q --verify "refs/tags/v$version^{commit}") || {
    print -u2 "没有标签 v$version；请先按 docs/releasing.md 打 annotated tag"
    exit 1
}
require_release_head() {
    if [[ "$(git -C "$project_dir" rev-parse HEAD)" != "$release_commit" ]]; then
        print -u2 "HEAD 不在标签 v$version 指向的提交 $release_commit 上（$1）"
        exit 1
    fi
}
require_release_head "打包前"
# build-app.sh numbers each build by its commit count.
build_number=$(git -C "$project_dir" rev-list --count "$release_commit")
app_path="$project_dir/Build/JiGuang Negative Lab.app"
archive_path="$project_dir/Build/JiGuang-Negative-Lab-$version-macOS.zip"
checksum_path="$archive_path.sha256"
disk_image_path="$project_dir/Build/JiGuang-Negative-Lab-$version-macOS.dmg"
disk_image_checksum_path="$disk_image_path.sha256"
stage_dir=$(mktemp -d /tmp/jnl-release-stage.XXXXXX)
verify_dir=$(mktemp -d /tmp/jnl-release-verify.XXXXXX)
staged_app="$stage_dir/JiGuang Negative Lab.app"
verified_app="$verify_dir/JiGuang Negative Lab.app"

cleanup() {
    [[ ! -d "$stage_dir" ]] || find "$stage_dir" -depth -delete
    [[ ! -d "$verify_dir" ]] || find "$verify_dir" -depth -delete
}
trap cleanup EXIT

# No existing Build app can be packaged: the full preflight always runs the
# complete test suite and build-app.sh replaces the app bundle before returning.
"$project_dir/scripts/release-preflight.sh" "${preflight_args[@]}"
require_release_head "预检之后"
if [[ ! -d "$app_path" ]]; then
    print -u2 "发布预检未生成 app：$app_path"
    exit 1
fi

# The project may live in a File Provider-backed Documents folder, which can
# immediately restore FinderInfo after xattr removal. Sign the release copy in
# /tmp so the archive remains deterministic and codesign-safe.
ditto "$app_path" "$staged_app"
xattr -cr "$staged_app"
codesign --force --deep --sign - "$staged_app"
codesign --verify --deep --strict "$staged_app"

[[ ! -e "$archive_path" ]] || rm -f -- "$archive_path"
[[ ! -e "$checksum_path" ]] || rm -f -- "$checksum_path"
[[ ! -e "$disk_image_path" ]] || rm -f -- "$disk_image_path"
[[ ! -e "$disk_image_checksum_path" ]] || rm -f -- "$disk_image_checksum_path"
ditto -c -k --norsrc --keepParent "$staged_app" "$archive_path"
ditto -x -k "$archive_path" "$verify_dir"
codesign --verify --deep --strict "$verified_app"

verified_plist="$verified_app/Contents/Info.plist"
verified_version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$verified_plist")
verified_build=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$verified_plist")
if [[ "$verified_version" != "$version" || "$verified_build" != "$build_number" ]]; then
    print -u2 "解压产物版本不一致：$verified_version ($verified_build)"
    exit 1
fi
verified_commit=$(/usr/libexec/PlistBuddy -c "Print :JNLSourceCommit" "$verified_plist" 2>/dev/null || true)
if [[ "$verified_commit" != "$release_commit" ]]; then
    print -u2 "解压产物的 JNLSourceCommit（${verified_commit:-缺失}）不是标签 v$version 的提交 $release_commit"
    exit 1
fi
if /usr/libexec/PlistBuddy -c "Print :JNLSourceDirty" "$verified_plist" >/dev/null 2>&1; then
    print -u2 "解压产物带有 JNLSourceDirty：构建期间工作树有改动，请在干净的检出中重新打包"
    exit 1
fi

archive_sha256=$(/usr/bin/shasum -a 256 "$archive_path" | awk '{print $1}')
print -r -- "$archive_sha256 *${archive_path:t}" > "$checksum_path"
(
    cd "${archive_path:h}"
    /usr/bin/shasum -a 256 -c "${checksum_path:t}"
)

# The installer disk image wraps the same signed copy as the zip. make-dmg.sh
# checks the app inside the image after creating it.
"$project_dir/scripts/make-dmg.sh" "$staged_app" "$disk_image_path" >/dev/null
disk_image_sha256=$(/usr/bin/shasum -a 256 "$disk_image_path" | awk '{print $1}')
print -r -- "$disk_image_sha256 *${disk_image_path:t}" > "$disk_image_checksum_path"
(
    cd "${disk_image_path:h}"
    /usr/bin/shasum -a 256 -c "${disk_image_checksum_path:t}"
)
print "✓ 发布包版本：$verified_version (build $verified_build)"
print "SHA-256: $archive_sha256"
print "$archive_path"
print "$checksum_path"
print "SHA-256: $disk_image_sha256"
print "$disk_image_path"
print "$disk_image_checksum_path"
