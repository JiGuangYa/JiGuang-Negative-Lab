#!/bin/zsh
set -euo pipefail

# Publishes the archive from package-release.sh as the update every installed
# copy picks up. See docs/auto-update.md.
#
#   ./scripts/publish-update.sh [--check-only] [release-notes.txt]
#
# UPDATE_SSH_TARGET, UPDATE_REMOTE_DIR and UPDATE_FEED_URL point it elsewhere,
# e.g. at the negative-lab-e2e test feed.

project_dir="${0:A:h:h}"
app_name="JiGuang Negative Lab"
app_path="$project_dir/Build/$app_name.app"
notes_file=""
check_only=false
ssh_target="${UPDATE_SSH_TARGET:-root@64.81.112.34}"
remote_dir="${UPDATE_REMOTE_DIR:-/var/www/updates/negative-lab}"
feed_url="${UPDATE_FEED_URL:-https://apps.jiguang.fun/updates/negative-lab/update.json}"
signing_script="$project_dir/scripts/update-signing.swift"
config_source="$project_dir/Sources/JNLApp/Services/UpdateInstaller.swift"

fail() {
  print -u2 -- "publish-update：$1"
  exit 1
}

info_value() {
  /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist"
}

for argument in "$@"; do
  case "$argument" in
    --check-only) check_only=true ;;
    -*) fail "未知参数：$argument" ;;
    *)
      [[ -z "$notes_file" ]] || fail "只能指定一个更新说明文件"
      notes_file="$argument"
      ;;
  esac
done

[[ -d "$app_path" ]] || fail "缺少 $app_path；请先运行 ./scripts/package-release.sh"
[[ -z "$notes_file" || -f "$notes_file" ]] || fail "找不到更新说明文件：$notes_file"
[[ "$remote_dir" == /var/www/updates/?* && "$remote_dir" != *[[:space:]\'\"]* ]] \
  || fail "远端目录必须位于 /var/www/updates/ 下且不含空格或引号：$remote_dir"

version="$(tr -d '[:space:]' < "$project_dir/VERSION")"
[[ -n "$version" && "$(info_value "$app_path" CFBundleShortVersionString)" == "$version" ]] \
  || fail "成品版本与 VERSION（$version）不一致；请核对打包时的提交"
build="$(info_value "$app_path" CFBundleVersion)"
minimum_system="$(info_value "$app_path" LSMinimumSystemVersion)"
[[ "$build" == <-> ]] || fail "build 号不是整数：$build"
zip_path="$project_dir/Build/JiGuang-Negative-Lab-$version-macOS.zip"
archive_name="JiGuang-Negative-Lab-$version-$build.zip"
[[ -f "$zip_path" ]] || fail "缺少 ${zip_path:t}；请先运行 ./scripts/package-release.sh"
[[ -f "$zip_path.sha256" ]] || fail "缺少 ${zip_path:t}.sha256；请使用打包时生成的校验文件"

work_dir=$(mktemp -d /tmp/jnl-publish-update.XXXXXX)
cleanup() {
  [[ ! -d "$work_dir" ]] || find "$work_dir" -depth -delete
}
trap cleanup EXIT

# 1. The zip holds exactly the build just packaged, with an intact signature.
# A valid checksum for another file must not pass verification of this zip.
checksum="$(<"$zip_path.sha256")"
digest=$(/usr/bin/shasum -a 256 "$zip_path" | awk '{print $1}')
[[ "$checksum" == "$digest *${zip_path:t}" || "$checksum" == "$digest  ${zip_path:t}" ]] \
  || fail "${zip_path:t} 与它的 .sha256 不符"
ditto -x -k "$zip_path" "$work_dir/unpacked"
unpacked_apps=("$work_dir"/unpacked/*.app(N))
(( ${#unpacked_apps} == 1 )) || fail "${zip_path:t} 里应当正好有一个 .app"
unpacked_app="${unpacked_apps[1]}"
[[ "$(info_value "$unpacked_app" CFBundleVersion)" == "$build" \
  && "$(info_value "$unpacked_app" CFBundleShortVersionString)" == "$version" ]] \
  || fail "${zip_path:t} 不是刚打包的 $version (build $build)；请重新打包"
codesign --verify --deep --strict "$unpacked_app" || fail "${zip_path:t} 里的应用签名不完整"

# 2. Match build-app.sh's commit count at the tag, even if HEAD has moved.
# A partial clone must not fetch missing objects during local checks.
export GIT_NO_LAZY_FETCH=1
tag_commit="refs/tags/v${version}^{commit}"
git -C "$project_dir" rev-parse -q --verify "$tag_commit" >/dev/null \
  || fail "没有标签 v$version；请先给这个版本打标签"
tag_build=$(git -C "$project_dir" rev-list --count "$tag_commit") \
  || fail "无法计算标签 v$version 对应的 build"
[[ "$build" == "$tag_build" ]] \
  || fail "标签 v$version 对应 build $tag_build，成品为 build $build；打包时 HEAD 可能不在标签上，请在该标签对应的提交重新打包"

# 3. A key other than the one compiled into the app would make every
# installed copy refuse the update.
embedded_key="$(sed -n 's/.*static let publicKey = "\([^"]*\)".*/\1/p' "$config_source")"
signing_key="$(xcrun swift "$signing_script" public-key)"
[[ -n "$embedded_key" && "$signing_key" == "$embedded_key" ]] \
  || fail "钥匙串里的签名密钥与 UpdateConfiguration.publicKey 不一致"

if [[ "$check_only" == true ]]; then
  print "✓ 本地核对通过：$app_name $version (build $build)，未连接服务器或上传"
  exit 0
fi

# 4. Installed copies only take a higher build.
published_build=0
feed_status="$(curl -sS --max-time 20 -o "$work_dir/published.json" -w '%{http_code}' "$feed_url")" \
  || fail "无法读取 $feed_url"
case "$feed_status" in
  200) published_build="$(plutil -extract build raw -o - "$work_dir/published.json")" ;;
  404) ;;
  *) fail "读取 $feed_url 时服务器返回 $feed_status" ;;
esac
(( build > published_build )) || fail "build $build 不比已发布的 build $published_build 新"

# 5. The manifest, written by plutil so every value is escaped correctly.
signature="$(xcrun swift "$signing_script" sign "$zip_path")"
manifest="$work_dir/update.json"
plutil -create xml1 "$manifest"
plutil -insert version -string "$version" "$manifest"
plutil -insert build -integer "$build" "$manifest"
plutil -insert minimumSystemVersion -string "$minimum_system" "$manifest"
plutil -insert archive -string "$archive_name" "$manifest"
plutil -insert length -integer "$(stat -f %z "$zip_path")" "$manifest"
plutil -insert signature -string "$signature" "$manifest"
if [[ -n "$notes_file" ]]; then
  plutil -insert notes -string "$(<"$notes_file")" "$manifest"
fi
plutil -convert json -r "$manifest"

# 6. The archive goes up first and update.json is renamed into place, so no
# client ever sees a manifest whose archive isn't there yet.
ssh -o BatchMode=yes "$ssh_target" "mkdir -p '$remote_dir'"
scp -q -o BatchMode=yes "$zip_path" "$ssh_target:$remote_dir/$archive_name"
scp -q -o BatchMode=yes "$manifest" "$ssh_target:$remote_dir/.update.json.tmp"
ssh -o BatchMode=yes "$ssh_target" \
  "cd '$remote_dir' && chmod 644 '$archive_name' .update.json.tmp && mv -f .update.json.tmp update.json"

# 7. What the server now serves must be this build and these exact bytes.
served_build="$(curl -fsS --max-time 20 "$feed_url" | plutil -extract build raw -o - -)"
archive_url="${feed_url%/*}/$archive_name"
curl -fsS --max-time 120 "$archive_url" -o "$work_dir/served.zip"
[[ "$served_build" == "$build" ]] && cmp -s "$zip_path" "$work_dir/served.zip" \
  || fail "服务器没有正确提供 build $build"

print "✓ 已发布 $app_name $version (build $build)"
print "  $feed_url"
print "  $archive_url"
