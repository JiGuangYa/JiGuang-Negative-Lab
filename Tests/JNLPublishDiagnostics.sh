#!/bin/zsh
set -euo pipefail

# Exercise only the local checks, in a disposable repository with no remotes.
project_dir="${0:A:h:h}"
fixture=$(mktemp -d /tmp/jnl-publish-diagnostics.XXXXXX)
trap 'find "$fixture" -depth -delete' EXIT
cd "$fixture"
mkdir -p scripts Sources/JNLApp/Services bin
cp "$project_dir/scripts/publish-update.sh" scripts/
print 'static let publicKey = "fixture"' > Sources/JNLApp/Services/UpdateInstaller.swift
cat > scripts/update-signing.swift <<'EOF'
precondition(CommandLine.arguments.last == "public-key")
print("fixture")
EOF
for tool in curl ssh scp; do
  print -l '#!/bin/zsh' 'touch "$JNL_NETWORK_ATTEMPT"' 'exit 1' > "bin/$tool"
  chmod +x "bin/$tool"
done
export JNL_NETWORK_ATTEMPT="$fixture/network-attempt" PATH="$fixture/bin:/usr/bin:/bin:/usr/sbin:/sbin"
unset UPDATE_FEED_URL UPDATE_REMOTE_DIR UPDATE_SSH_TARGET
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

# Ignore Git context inherited from the caller, including hooks and signing rules.
fixture_git() {
  env -i PATH="$PATH" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
    git -C "$fixture" -c user.name=JNL -c user.email=diagnostics@example.invalid "$@"
}
fixture_git init -q
tree=$(fixture_git mktree </dev/null)
first=$(fixture_git commit-tree "$tree" -m first)
second=$(fixture_git commit-tree "$tree" -p "$first" -m second)
fixture_git update-ref HEAD "$second"
print '0.2.0' > VERSION
app="Build/JiGuang Negative Lab.app"
archive="Build/JiGuang-Negative-Lab-0.2.0-macOS.zip"
mkdir -p "$app/Contents/MacOS"
cp /usr/bin/true "$app/Contents/MacOS/JNL"
plist="$app/Contents/Info.plist"
plutil -create xml1 "$plist"
plutil -insert CFBundleExecutable -string JNL "$plist"
plutil -insert CFBundleIdentifier -string com.jiguang.diagnostics "$plist"
plutil -insert CFBundlePackageType -string APPL "$plist"
plutil -insert CFBundleShortVersionString -string 0.2.0 "$plist"
plutil -insert CFBundleVersion -string 2 "$plist"
plutil -insert LSMinimumSystemVersion -string 27.0 "$plist"
codesign --force --sign - "$app"
ditto -c -k --norsrc --keepParent "$app" "$archive"

failed=0
check_publish() {
  local expected=$1 pattern=$2 result=0 output
  shift 2
  output=$(scripts/publish-update.sh --check-only "$@" 2>&1) || result=$?
  print -r -- "· check-only ($result) $output"
  [[ ! -e "$JNL_NETWORK_ATTEMPT" ]] || exit 1
  if [[ "$result" != "$expected" || "$output" != *"$pattern"* ]]; then
    print -u2 -- "应返回 $expected 并包含“$pattern”"
    failed=1
  fi
}

(cd Build && shasum -a 256 -b "${archive:t}") > "$archive.sha256"
check_publish 1 "没有标签 v0.2.0"
fixture_git update-ref refs/tags/v0.2.0 "$first"
check_publish 1 "标签 v0.2.0 对应 build 1，成品为 build 2"
fixture_git tag -a -f v0.2.0 "$second" -m 'fixture' >/dev/null
mv "$archive.sha256" saved.sha256
check_publish 1 "缺少 ${archive:t}.sha256"
(cd Build && shasum -a 256 -b ../VERSION) > "$archive.sha256"
check_publish 1 "与它的 .sha256 不符"
mv saved.sha256 "$archive.sha256"
print 'static let publicKey = "unrelated"' > Sources/JNLApp/Services/UpdateInstaller.swift
check_publish 1 "签名密钥与 UpdateConfiguration.publicKey 不一致"
print 'static let publicKey = "fixture"' > Sources/JNLApp/Services/UpdateInstaller.swift
fixture_git update-ref HEAD "$(fixture_git commit-tree "$tree" -p "$second" -m third)"
print '离线测试' > notes.txt
check_publish 0 "本地核对通过" notes.txt
(( failed == 0 )) || exit 1
print "✓ 发布前核对校验文件、版本标签和成品 build，全程离线"
