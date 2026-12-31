#!/bin/zsh
set -euo pipefail

# Publishes the archive from package-release.sh as the update every installed
# copy picks up, and its disk image as the installer that apps.jiguang.fun's
# download button serves. See docs/auto-update.md.
#
#   ./scripts/publish-update.sh [--check-only] [release-notes.txt]
#
# UPDATE_SSH_TARGET, UPDATE_REMOTE_DIR and UPDATE_FEED_URL point it elsewhere,
# e.g. at the negative-lab-e2e test feed.

project_dir="${0:A:h:h}"
app_name="JiGuang Negative Lab"
app_path="$project_dir/Build/$app_name.app"
app_plist="$app_path/Contents/Info.plist"
notes_file=""
check_only=false
ssh_target="${UPDATE_SSH_TARGET:-root@apps.jiguang.fun}"
remote_dir="${UPDATE_REMOTE_DIR:-/var/www/updates/negative-lab}"
feed_url="${UPDATE_FEED_URL:-https://apps.jiguang.fun/updates/negative-lab/update.json}"
signing_script="$project_dir/scripts/update-signing.swift"
config_source="$project_dir/Sources/JNLApp/Services/UpdateInstaller.swift"

fail() {
  print -u2 -- "publish-update：$1"
  exit 1
}

plist_string() {
  # Keep the client's String type check. A sentinel exposes trailing newlines
  # that command substitution would silently strip from a different ID or SHA.
  local value
  value=$(plutil -extract "$2" raw -expect string -n -o - "$1" && print -n .) || return 1
  [[ "$value" != *[[:cntrl:]]* ]] || return 1
  print -rn -- "${value%.}"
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

# Local checks must neither fetch missing objects nor count a truncated history.
export GIT_NO_LAZY_FETCH=1
[[ "$(git -C "$project_dir" rev-parse --is-shallow-repository)" == false ]] \
  || fail "发布核对需要完整历史，不能使用浅克隆计算 build 号"

[[ -d "$app_path" ]] || fail "缺少 $app_path；请先运行 ./scripts/package-release.sh"
[[ -z "$notes_file" || -f "$notes_file" ]] || fail "找不到更新说明文件：$notes_file"
[[ "$remote_dir" == /var/www/updates/?* && "$remote_dir" != *[[:space:]\'\"]* ]] \
  || fail "远端目录必须位于 /var/www/updates/ 下且不含空格或引号：$remote_dir"

version="$(tr -d '[:space:]' < "$project_dir/VERSION")"
[[ "$version" == <->.<->.<-> && "$(plist_string "$app_plist" CFBundleShortVersionString)" == "$version" ]] \
  || fail "成品版本与 VERSION（$version）不一致；请核对打包时的提交"
build="$(plist_string "$app_plist" CFBundleVersion)" || fail "成品 CFBundleVersion 应为字符串"
[[ "$build" == <-> ]] || fail "build 号不是整数：$build"
zip_path="$project_dir/Build/JiGuang-Negative-Lab-$version-macOS.zip"
archive_name="JiGuang-Negative-Lab-$version-$build.zip"
[[ -f "$zip_path" ]] || fail "缺少 ${zip_path:t}；请先运行 ./scripts/package-release.sh"
[[ -f "$zip_path.sha256" ]] || fail "缺少 ${zip_path:t}.sha256；请使用打包时生成的校验文件"
disk_image_path="$project_dir/Build/JiGuang-Negative-Lab-$version-macOS.dmg"
# The website links this fixed name; nginx serves it uncached.
installer_name="JiGuang-Negative-Lab.dmg"

work_dir=$(mktemp -d /tmp/jnl-publish-update.XXXXXX)
cleanup() {
  [[ ! -d "$work_dir/image" ]] || hdiutil detach -quiet "$work_dir/image" 2>/dev/null || true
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
unpacked_apps=("$work_dir"/unpacked/*.app(DN))
(( ${#unpacked_apps} == 1 )) || fail "${zip_path:t} 里应当正好有一个 .app"
unpacked_app="${unpacked_apps[1]}"
unpacked_plist="$unpacked_app/Contents/Info.plist"
[[ "$(plist_string "$unpacked_plist" CFBundleVersion)" == "$build" \
  && "$(plist_string "$unpacked_plist" CFBundleShortVersionString)" == "$version" ]] \
  || fail "${zip_path:t} 中的版本或 CFBundleVersion 与 $version (build $build) 不符，请重新打包"
bundle_id="$(plist_string "$project_dir/Support/Info.plist" CFBundleIdentifier)"
[[ -n "$bundle_id" && "$(plist_string "$unpacked_plist" CFBundleIdentifier)" == "$bundle_id" ]] \
  || fail "${zip_path:t} 中的 CFBundleIdentifier 与 Support/Info.plist（$bundle_id）不一致"
minimum_system="$(plist_string "$unpacked_plist" LSMinimumSystemVersion)" \
  || fail "${zip_path:t} 缺少有效的 LSMinimumSystemVersion"
[[ "$minimum_system" == <->(|.<->)(|.<->) && "$minimum_system" == "$(plist_string "$app_plist" LSMinimumSystemVersion)" ]] \
  || fail "${zip_path:t} 中的 LSMinimumSystemVersion 无效或与 Build 中的应用不一致"

# Use the packaged app as the local reference for UpdateInstaller's optional team requirement.
team=$(codesign -dv "$app_path" 2>&1 | sed -n 's/^TeamIdentifier=//p') \
  || fail "无法读取 Build 中应用的签名身份"
requirement=()
if [[ "$team" != "not set" ]]; then
  [[ "$team" =~ '^[A-Z0-9]{10}$' ]] || fail "Build 中应用的签名团队标识无效"
  requirement=("-R=anchor apple generic and certificate leaf[subject.OU] = \"$team\"")
fi
codesign --verify --deep --strict --all-architectures "${requirement[@]}" "$unpacked_app" \
  || fail "${zip_path:t} 里的应用签名不完整或签名团队不符"

# 2. Counts order updates but can coincide on different branches. HEAD may have moved.
tag_ref="refs/tags/v$version"
tag_type=$(git -C "$project_dir" cat-file -t "$tag_ref" 2>/dev/null) \
  || fail "没有标签 v$version；请先给这个版本打标签"
[[ "$tag_type" == tag ]] || fail "v$version 必须是 annotated tag，不接受 lightweight tag"
tag_commit=$(git -C "$project_dir" rev-parse -q --verify "${tag_ref}^{commit}") \
  || fail "标签 v$version 无法解析到提交"
tag_build=$(git -C "$project_dir" rev-list --count "$tag_commit") \
  || fail "无法计算标签 v$version 对应的 build"
[[ "$build" == "$tag_build" ]] \
  || fail "标签 v$version 对应 build $tag_build，成品为 build $build；打包时 HEAD 可能不在标签上，请在该标签对应的提交重新打包"
source_commit=$(plist_string "$unpacked_plist" JNLSourceCommit 2>/dev/null) \
  || fail "${zip_path:t} 缺少 JNLSourceCommit，请使用新版构建脚本重新打包"
[[ "$source_commit" == "$tag_commit" ]] \
  || fail "${zip_path:t} 中的 JNLSourceCommit 与标签 v$version 指向的提交 $tag_commit 不一致，请重新打包"
if plutil -type JNLSourceDirty "$unpacked_plist" >/dev/null 2>&1; then
  fail "${zip_path:t} 带有 JNLSourceDirty，请在干净的工作树中重新打包"
fi

# 3. A key other than the one compiled into the app would make every
# installed copy refuse the update.
embedded_key="$(sed -n 's/.*static let publicKey = "\([^"]*\)".*/\1/p' "$config_source")"
signing_key="$(xcrun swift "$signing_script" public-key)"
[[ -n "$embedded_key" && "$signing_key" == "$embedded_key" ]] \
  || fail "钥匙串里的签名密钥与 UpdateConfiguration.publicKey 不一致"
executable=$(plist_string "$unpacked_plist" CFBundleExecutable) || fail "缺少 CFBundleExecutable"
binary="$unpacked_app/Contents/MacOS/$executable"
[[ "$executable" != */* && -f "$binary" && -x "$binary" && ! -L "$binary" ]] \
  || fail "${zip_path:t} 的主可执行文件无效"
LC_ALL=C grep -aFq -- "$embedded_key" "$binary" \
  || fail "${zip_path:t} 的主可执行文件中找不到更新公钥，请核对构建来源并重新打包"

# 4. The disk image holds the very app in the zip: same signed code, same Info.plist.
[[ -f "$disk_image_path" ]] || fail "缺少 ${disk_image_path:t}；请先运行 ./scripts/package-release.sh"
[[ -f "$disk_image_path.sha256" ]] || fail "缺少 ${disk_image_path:t}.sha256；请使用打包时生成的校验文件"
image_checksum="$(<"$disk_image_path.sha256")"
image_digest=$(/usr/bin/shasum -a 256 "$disk_image_path" | awk '{print $1}')
[[ "$image_checksum" == "$image_digest *${disk_image_path:t}" || "$image_checksum" == "$image_digest  ${disk_image_path:t}" ]] \
  || fail "${disk_image_path:t} 与它的 .sha256 不符"
mkdir "$work_dir/image"
hdiutil attach -quiet -nobrowse -noautoopen -readonly -mountpoint "$work_dir/image" "$disk_image_path" \
  || fail "无法挂载 ${disk_image_path:t}"
image_app="$work_dir/image/$app_name.app"
cdhash() {
  codesign -dvvv "$1" 2>&1 | sed -n 's/^CDHash=//p'
}
[[ -d "$image_app" ]] && codesign --verify --deep --strict --all-architectures "${requirement[@]}" "$image_app" \
  || fail "${disk_image_path:t} 里没有签名完整的 $app_name.app"
zip_cdhash="$(cdhash "$unpacked_app")"
[[ -n "$zip_cdhash" && "$(cdhash "$image_app")" == "$zip_cdhash" ]] \
  && cmp -s "$unpacked_plist" "$image_app/Contents/Info.plist" \
  || fail "${disk_image_path:t} 里的应用与 ${zip_path:t} 里的不是同一份，请重新打包"
hdiutil detach -quiet "$work_dir/image"
rmdir "$work_dir/image"

if [[ "$check_only" == true ]]; then
  print "✓ 本地核对通过：$app_name $version (build $build)，未连接服务器或上传"
  exit 0
fi

# 5. Installed copies only take a higher build.
published_build=0
feed_status="$(curl -sS --max-time 20 -o "$work_dir/published.json" -w '%{http_code}' "$feed_url")" \
  || fail "无法读取 $feed_url"
case "$feed_status" in
  200) published_build="$(plutil -extract build raw -o - "$work_dir/published.json")" ;;
  404) ;;
  *) fail "读取 $feed_url 时服务器返回 $feed_status" ;;
esac
(( build > published_build )) || fail "build $build 不比已发布的 build $published_build 新"

# 6. The manifest, written by plutil so every value is escaped correctly.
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

# 7. The archive goes up first and update.json is renamed into place, so no
# client ever sees a manifest whose archive isn't there yet.
ssh -o BatchMode=yes "$ssh_target" "mkdir -p '$remote_dir'"
scp -q -o BatchMode=yes "$zip_path" "$ssh_target:$remote_dir/$archive_name"
# An interrupted installer upload must leave the old feed in place. The same
# build cannot be published twice, so check the staged image before either rename.
scp -q -o BatchMode=yes "$disk_image_path" "$ssh_target:$remote_dir/.$installer_name.tmp"
staged_digest="$(ssh -o BatchMode=yes "$ssh_target" "sha256sum '$remote_dir/.$installer_name.tmp'" | awk '{print $1}')"
[[ "$staged_digest" == "$image_digest" ]] || fail "SHA-256 mismatch for $installer_name"
scp -q -o BatchMode=yes "$manifest" "$ssh_target:$remote_dir/.update.json.tmp"
ssh -o BatchMode=yes "$ssh_target" \
  "cd '$remote_dir' && chmod 644 '$archive_name' '.$installer_name.tmp' .update.json.tmp && mv -f '.$installer_name.tmp' '$installer_name' && mv -f .update.json.tmp update.json"

# 8. What the server now serves must be this build and these exact bytes.
served_build="$(curl -fsS --max-time 20 "$feed_url" | plutil -extract build raw -o - -)"
archive_url="${feed_url%/*}/$archive_name"
curl -fsS --max-time 120 "$archive_url" -o "$work_dir/served.zip"
[[ "$served_build" == "$build" ]] && cmp -s "$zip_path" "$work_dir/served.zip" \
  || fail "服务器没有正确提供 build $build"

installer_url="${feed_url%/*}/$installer_name"
served_digest="$(ssh -o BatchMode=yes "$ssh_target" "sha256sum '$remote_dir/$installer_name'" | awk '{print $1}')"
served_length="$(curl -fsSI --max-time 20 "$installer_url" | tr -d '\r' | awk 'tolower($1) == "content-length:" {print $2}')"
[[ "$served_digest" == "$image_digest" && "$served_length" == "$(stat -f %z "$disk_image_path")" ]] \
  || fail "服务器没有正确提供 $installer_name"

print "✓ 已发布 $app_name $version (build $build)"
print "  $feed_url"
print "  $archive_url"
print "  $installer_url"
