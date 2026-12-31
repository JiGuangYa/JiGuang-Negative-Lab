#!/bin/zsh
set -euo pipefail

# Publishes the Windows installer that the tag workflow attached to the
# GitHub Release as the update every installed Windows copy picks up.
# See docs/releasing.md and Tests/WindowsServices/README.md.
#
#   ./scripts/publish-windows-update.sh [--check-only] [--installer PATH] [release-notes.txt]
#
# Without --installer the script downloads
# JiGuang-Negative-Lab-<version>-Windows-x64-Setup.exe and its .sha256 from the
# Release for v<version> (draft or published). UPDATE_SSH_TARGET,
# UPDATE_REMOTE_DIR and UPDATE_FEED_URL point it elsewhere, e.g. at the
# negative-lab-windows-e2e test feed.

project_dir="${0:A:h:h}"
notes_file=""
installer=""
check_only=false
ssh_target="${UPDATE_SSH_TARGET:-root@apps.jiguang.fun}"
remote_dir="${UPDATE_REMOTE_DIR:-/var/www/updates/negative-lab-windows}"
feed_url="${UPDATE_FEED_URL:-https://apps.jiguang.fun/updates/negative-lab-windows/update.json}"
feed_tool="$project_dir/packaging/windows/feed.mjs"

fail() {
  print -u2 -- "publish-windows-update：$1"
  exit 1
}

while (( $# )); do
  case "$1" in
    --check-only) check_only=true ;;
    --installer)
      (( $# >= 2 )) || fail "--installer 需要一个路径"
      installer="${2:A}"
      shift
      ;;
    -*) fail "未知参数：$1" ;;
    *)
      [[ -z "$notes_file" ]] || fail "只能指定一个更新说明文件"
      notes_file="${1:A}"
      ;;
  esac
  shift
done

# Local checks must neither fetch missing objects nor count a truncated history.
export GIT_NO_LAZY_FETCH=1
[[ "$(git -C "$project_dir" rev-parse --is-shallow-repository)" == false ]] \
  || fail "发布核对需要完整历史，不能使用浅克隆计算 build 号"
[[ -z "$notes_file" || -f "$notes_file" ]] || fail "找不到更新说明文件：$notes_file"
[[ "$remote_dir" == /var/www/updates/?* && "$remote_dir" != *[[:space:]\'\"]* ]] \
  || fail "远端目录必须位于 /var/www/updates/ 下且不含空格或引号：$remote_dir"
command -v node >/dev/null || fail "需要 Node.js 来读取安装包版本和生成更新清单"

version="$(tr -d '[:space:]' < "$project_dir/VERSION")"
[[ "$version" == <->.<->.<-> ]] || fail "VERSION 无效：$version"
setup_name="JiGuang-Negative-Lab-$version-Windows-x64-Setup.exe"
# The website links this fixed name; nginx serves it uncached.
website_name="JiGuang-Negative-Lab-Setup.exe"
zip_name="JiGuang-Negative-Lab-$version-Windows-x64.zip"

work_dir=$(mktemp -d /tmp/jnl-publish-windows.XXXXXX)
cleanup() {
  [[ ! -d "$work_dir" ]] || find "$work_dir" -depth -delete
}
trap cleanup EXIT

# 1. The tag must be annotated and its commit must be the one CI built and tested.
tag_ref="refs/tags/v$version"
tag_type=$(git -C "$project_dir" cat-file -t "$tag_ref" 2>/dev/null) \
  || fail "没有标签 v$version；请先按 docs/releasing.md 打标签"
[[ "$tag_type" == tag ]] || fail "v$version 必须是 annotated tag，不接受 lightweight tag"
tag_commit=$(git -C "$project_dir" rev-parse -q --verify "${tag_ref}^{commit}") \
  || fail "标签 v$version 无法解析到提交"
tag_build=$(git -C "$project_dir" rev-list --count "$tag_commit") \
  || fail "无法计算标签 v$version 对应的 build"
command -v gh >/dev/null || fail "需要已登录的 GitHub CLI 来核对 Windows CI 和下载安装包"
passed=$(gh run list --workflow windows.yml --commit "$tag_commit" --status success \
  --json databaseId --jq length 2>/dev/null) || fail "无法查询 Windows CI"
(( passed > 0 )) || fail "提交 $tag_commit 没有通过的 JNL Windows 工作流"

# 2. The installer and the portable zip as CI attached them, with their checksums.
if [[ -z "$installer" ]]; then
  gh release download "v$version" -D "$work_dir/release" \
    -p "$setup_name" -p "$setup_name.sha256" -p "$zip_name" -p "$zip_name.sha256" \
    || fail "无法从 GitHub Release v$version 下载 Windows 安装包"
  installer="$work_dir/release/$setup_name"
  portable="$work_dir/release/$zip_name"
else
  [[ "${installer:t}" == "$setup_name" ]] || fail "安装包文件名应为 $setup_name"
  portable="${installer:h}/$zip_name"
fi
[[ -f "$installer" && -f "$installer.sha256" ]] || fail "缺少 $setup_name 或它的 .sha256"
[[ -f "$portable" && -f "$portable.sha256" ]] || fail "缺少 $zip_name 或它的 .sha256"
portable_digest=$(/usr/bin/shasum -a 256 "$portable" | awk '{print $1}')
[[ "$(<"$portable.sha256")" == "$portable_digest *$zip_name" ]] || fail "$zip_name 与它的 .sha256 不符"

# Version resource, build and checksum sidecar, read without signing.
info=$(node "$feed_tool" inspect "$installer") || fail "$setup_name 不是有效的 JNL 安装包"
build=$(print -r -- "$info" | node -e 'process.stdout.write(String(JSON.parse(require("fs").readFileSync(0)).build))')
archive_name=$(print -r -- "$info" | node -e 'process.stdout.write(JSON.parse(require("fs").readFileSync(0)).archive)')
[[ "$build" == "$tag_build" ]] \
  || fail "标签 v$version 对应 build $tag_build，安装包为 build $build；请核对构建来源"

# 3. Installed copies verify with the key compiled into the app. The Windows
# key, the Mac key and the Keychain signing key must agree, and the packaged
# executable must carry that literal.
key=$(node "$feed_tool" key) || fail "Windows、macOS 与钥匙串中的更新公钥不一致"
ditto -x -k "$portable" "$work_dir/portable"
executables=("$work_dir"/portable/**/JiGuangNegativeLabWindows.exe(N))
(( ${#executables} == 1 )) || fail "$zip_name 里应当正好有一个 JiGuangNegativeLabWindows.exe"
LC_ALL=C grep -aFq -- "$key" "${executables[1]}" \
  || fail "$zip_name 的主程序中找不到更新公钥，请核对构建来源"

if [[ "$check_only" == true ]]; then
  print "✓ 本地核对通过：JiGuang Negative Lab $version Windows (build $build)，未连接更新服务器或上传"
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

# 5. Signs with the release Keychain key and writes the installer and update.json.
node "$feed_tool" "$installer" "$work_dir/feed" ${notes_file:+"$notes_file"} >/dev/null \
  || fail "无法签名或生成 Windows 更新清单"
[[ -f "$work_dir/feed/$archive_name" && -f "$work_dir/feed/update.json" ]] || fail "更新清单生成不完整"

# 6. The installer goes up first and update.json is renamed into place, so no
# client ever sees a manifest whose installer isn't there yet. The website copy
# is staged and checked first, so an interrupted upload leaves the old one.
installer_digest=$(/usr/bin/shasum -a 256 "$installer" | awk '{print $1}')
ssh -o BatchMode=yes "$ssh_target" "mkdir -p '$remote_dir'"
scp -q -o BatchMode=yes "$work_dir/feed/$archive_name" "$ssh_target:$remote_dir/$archive_name"
scp -q -o BatchMode=yes "$installer" "$ssh_target:$remote_dir/.$website_name.tmp"
staged_digest="$(ssh -o BatchMode=yes "$ssh_target" "sha256sum '$remote_dir/.$website_name.tmp'" | awk '{print $1}')"
[[ "$staged_digest" == "$installer_digest" ]] || fail "$website_name 上传后 SHA-256 不符"
scp -q -o BatchMode=yes "$work_dir/feed/update.json" "$ssh_target:$remote_dir/.update.json.tmp"
ssh -o BatchMode=yes "$ssh_target" \
  "cd '$remote_dir' && chmod 644 '$archive_name' '.$website_name.tmp' .update.json.tmp && mv -f '.$website_name.tmp' '$website_name' && mv -f .update.json.tmp update.json"

# 7. What the server now serves must be this build and these exact bytes.
served_build="$(curl -fsS --max-time 20 "$feed_url" | plutil -extract build raw -o - -)"
archive_url="${feed_url%/*}/$archive_name"
curl -fsS --max-time 300 "$archive_url" -o "$work_dir/served.exe"
[[ "$served_build" == "$build" ]] && cmp -s "$installer" "$work_dir/served.exe" \
  || fail "服务器没有正确提供 build $build"
website_url="${feed_url%/*}/$website_name"
curl -fsS --max-time 300 "$website_url" -o "$work_dir/website.exe"
cmp -s "$installer" "$work_dir/website.exe" || fail "服务器没有正确提供 $website_name"

print "✓ 已发布 JiGuang Negative Lab $version Windows (build $build)"
print "  $feed_url"
print "  $archive_url"
print "  $website_url"
