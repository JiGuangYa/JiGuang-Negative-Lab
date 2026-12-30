#!/bin/zsh
set -euo pipefail

# Exercise only the local checks, in a disposable repository with no remotes.
project_dir="${0:A:h:h}"
fixture=$(mktemp -d /tmp/jnl-publish-diagnostics.XXXXXX)
trap 'find "$fixture" -depth -delete' EXIT
cd "$fixture"
mkdir -p scripts Sources/JNLApp/Services Support bin
cp "$project_dir"/scripts/{release-preflight,build-app,build-metal-kernels,make-dmg}.sh scripts/
cp -R "$project_dir/packaging" .
# Test the exact local gates without putting any publishing code in the fixture.
sed '/^# 5\. Installed copies/,$d' "$project_dir/scripts/publish-update.sh" > scripts/check-local-update.sh
grep -q '^if .*check_only' scripts/check-local-update.sh
! grep -Eq '^(ssh|scp|curl) ' scripts/check-local-update.sh || exit 1
chmod +x scripts/check-local-update.sh
cp -R "$project_dir/Sources/JNLApp/Kernels" Sources/JNLApp/
cp "$project_dir/Support/Info.plist" Support/
# build-app.sh checks the pinned encoder archive before it compiles.
mkdir -p Vendor/AVIF/macos-arm64
cp "$project_dir/Vendor/AVIF/macos-arm64/libavif.a" Vendor/AVIF/macos-arm64/
cp -R "$project_dir/Support/AVIF-Licenses" Support/
# The app build puts the four languages into the bundle with Node.
cp -R "$project_dir/scripts/lib" "$project_dir/scripts/localize-mac.mjs" scripts/
cp -R "$project_dir/Support/Localization" Support/
ln -s "$(command -v node)" bin/node
plutil -replace CFBundleShortVersionString -string 0.2.0 Support/Info.plist
touch Support/ThirdPartyNotices.md
print '0.2.0' > VERSION
print '当前版本为 `0.2.0`' > README.md
print '## 0.2.0' > CHANGELOG.md
print -l 'Build/' '.build/' '.swiftpm/' > .gitignore

# Compile a real Swift literal and sign the bundle without using a keychain.
cat > Package.swift <<'EOF'
// swift-tools-version: 6.3
import PackageDescription
let package = Package(name: "Fixture", targets: [
    .executableTarget(name: "JiGuangNegativeLab", path: "Sources/JNLApp", exclude: ["Kernels"]),
    .executableTarget(name: "jnl", path: "Sources/JNLCommandLine"),
    .executableTarget(name: "jnl-studio-cli", path: "Sources/JNLStudioCLI")
])
EOF
config_source=Sources/JNLApp/Services/UpdateInstaller.swift
print 'enum UpdateConfiguration { static let publicKey = "0123456789abcdef0123456789abcdef0123456789A=" }' > "$config_source"
print 'print(UpdateConfiguration.publicKey)' > Sources/JNLApp/main.swift
mkdir -p Sources/JNLStudioCLI
print 'print("cli")' > Sources/JNLStudioCLI/main.swift
mkdir -p Sources/JNLCommandLine
print 'print("0.2.0")' > Sources/JNLCommandLine/main.swift
cat > scripts/update-signing.swift <<'EOF'
precondition(CommandLine.arguments.last == "public-key")
print("0123456789abcdef0123456789abcdef0123456789A=")
EOF
for tool in curl ssh scp; do
  print -l '#!/bin/zsh' 'touch "$JNL_NETWORK_ATTEMPT"' 'exit 1' > "bin/$tool"
  chmod +x "bin/$tool"
done
export JNL_NETWORK_ATTEMPT="$fixture/network-attempt" PATH="$fixture/bin:/usr/bin:/bin:/usr/sbin:/sbin"
unset UPDATE_FEED_URL UPDATE_REMOTE_DIR UPDATE_SSH_TARGET APP_VERSION APP_BUILD GITHUB_REF_TYPE GITHUB_REF_NAME
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
unset GIT_SHALLOW_FILE GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null

# Ignore Git context inherited from the caller, including hooks and signing rules.
fixture_git() {
  env -i PATH="$PATH" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
    git -C "$fixture" -c user.name=JNL -c user.email=diagnostics@example.invalid "$@"
}
fixture_git init -q
fixture_git add .
tree=$(fixture_git write-tree)
first=$(fixture_git commit-tree "$tree" -m first)
second=$(fixture_git commit-tree "$tree" -p "$first" -m second)
sibling=$(fixture_git commit-tree "$tree" -p "$first" -m sibling)
fixture_git update-ref HEAD "$second"
app="Build/JiGuang Negative Lab.app"
archive="Build/JiGuang-Negative-Lab-0.2.0-macOS.zip"
staged="Build/stage/${app:t}"
plist="$staged/Contents/Info.plist"

failed=0
check_result() {
  local expected=$1 pattern=$2 result=0 output
  shift 2
  output=$("$@" 2>&1) || result=$?
  print -r -- "· ${1:t} ($result) $output"
  [[ ! -e "$JNL_NETWORK_ATTEMPT" ]] || exit 1
  if [[ "$result" != "$expected" || "$output" != *"$pattern"* ]]; then
    print -u2 -- "应返回 $expected 并包含“$pattern”"
    failed=1
  fi
}

check_publish() {
  local expected=$1 pattern=$2
  shift 2
  check_result "$expected" "$pattern" scripts/check-local-update.sh --check-only "$@"
}

# Keep the external app intact. Each negative case has a valid signature and checksum.
pack_stage() {
  codesign --force --sign - "$staged"
  rm -f "$archive"
  ditto -c -k --norsrc Build/stage "$archive"
  (cd Build && shasum -a 256 -b "${archive:t}") > "$archive.sha256"
}

pack_with_plist() {
  ditto "$app" "$staged"
  plutil -replace JNLSourceCommit -string "$second" "$plist"
  if (( $# > 0 )); then
    plutil "$@" "$plist"
  fi
  pack_stage
}

scripts/build-app.sh release >/dev/null
codesign --verify --strict "$app/Contents/MacOS/jnl"
[[ "$("$app/Contents/MacOS/jnl" --version)" == "0.2.0" ]]
app_plist="$app/Contents/Info.plist"
if [[ "$(plutil -extract JNLSourceCommit raw -expect string -o - "$app_plist")" != "$second" ]] \
    || plutil -type JNLSourceDirty "$app_plist" >/dev/null 2>&1; then
  print -u2 "干净构建必须记录完整提交且不带 JNLSourceDirty"
  failed=1
fi
for language in en ja zh-Hant; do
  if ! grep -q 'added by scripts/localize-mac.mjs' "$app/Contents/Resources/$language.lproj/Localizable.strings"; then
    print -u2 "成品缺少 $language 的界面文案"
    failed=1
  fi
done
pack_with_plist
check_publish 1 "没有标签 v0.2.0"
check_result 0 "本地候选构建未要求标签" scripts/release-preflight.sh --metadata-only
fixture_git tag -a v0.2.0 "$first" -m 'wrong build'
check_publish 1 "标签 v0.2.0 对应 build 1，成品为 build 2"
fixture_git update-ref refs/tags/v0.2.0 "$second"
check_publish 1 "不接受 lightweight tag"
check_result 1 "不接受 lightweight tag" scripts/release-preflight.sh --metadata-only --require-tag
check_result 1 "不接受 lightweight tag" scripts/release-preflight.sh --metadata-only
fixture_git tag -a -f v0.2.0 "$second" -m 'fixture' >/dev/null
check_result 0 "发布标签：v0.2.0" scripts/release-preflight.sh --metadata-only --require-tag

# A depth-one boundary lets a truncated build agree with the local tag count.
print -r -- "$second" > .git/shallow
[[ "$(fixture_git rev-parse --is-shallow-repository)" == true && "$(fixture_git rev-list --count HEAD)" == 1 ]]
check_result 1 "完整历史" scripts/release-preflight.sh --metadata-only --require-tag
plutil -replace CFBundleVersion -string 1 "$app_plist"
pack_with_plist
check_publish 1 "完整历史"
rm .git/shallow
plutil -replace CFBundleVersion -string 2 "$app_plist"
codesign --force --sign - "$app"
pack_with_plist

mv "$archive.sha256" saved.sha256
check_publish 1 "缺少 ${archive:t}.sha256"
(cd Build && shasum -a 256 -b ../VERSION) > "$archive.sha256"
check_publish 1 "与它的 .sha256 不符"
mv saved.sha256 "$archive.sha256"
cp "$config_source" Build/saved.swift
print 'static let publicKey = "unrelated"' > "$config_source"
check_publish 1 "签名密钥与 UpdateConfiguration.publicKey 不一致"
mv Build/saved.swift "$config_source"

[[ "$(fixture_git rev-list --count "$sibling")" == 2 ]]
pack_with_plist -replace JNLSourceCommit -string "$sibling"
check_publish 1 "JNLSourceCommit 与标签"
pack_with_plist -insert JNLSourceDirty -bool true
check_publish 1 "JNLSourceDirty"
pack_with_plist -remove JNLSourceCommit
check_publish 1 "缺少 JNLSourceCommit"
pack_with_plist -replace CFBundleIdentifier -string com.jiguang.diagnostics
check_publish 1 "CFBundleIdentifier"
pack_with_plist -replace CFBundleIdentifier -string $'com.jiguang.negative-lab\n'
check_publish 1 "CFBundleIdentifier"
pack_with_plist -replace LSMinimumSystemVersion -string 28.0
check_publish 1 "LSMinimumSystemVersion"
plutil -replace LSMinimumSystemVersion -string 27.bad "$app_plist"
pack_with_plist
check_publish 1 "LSMinimumSystemVersion"
plutil -replace LSMinimumSystemVersion -string 27.0 "$app_plist"
codesign --force --sign - "$app"
pack_with_plist -replace CFBundleVersion -integer 2
check_publish 1 "CFBundleVersion"
mkdir Build/stage/.extra.app
pack_with_plist
check_publish 1 "正好有一个 .app"
rmdir Build/stage/.extra.app
ditto "$app" "$staged"
cp /usr/bin/true "$staged/Contents/MacOS/JiGuangNegativeLab"
pack_stage
check_publish 1 "主可执行文件中找不到更新公钥"

# Simulate only the reference Team ID. Real codesign must reject the ad-hoc archive.
ditto "$app" "$staged"
pack_stage
cat > bin/codesign <<'EOF'
#!/bin/zsh
if [[ "$1" == -dv ]]; then
  print -u2 'TeamIdentifier=ABCDE12345'
  exit 0
fi
exec /usr/bin/codesign "$@"
EOF
chmod +x bin/codesign
check_publish 1 "签名团队不符"
rm bin/codesign

# The disk image must exist, match its checksum and hold the zip's signed app.
image="Build/JiGuang-Negative-Lab-0.2.0-macOS.dmg"
pack_image() {
  rm -f "$image" "$image.sha256"
  scripts/make-dmg.sh "$1" "$image" >/dev/null
  (cd Build && shasum -a 256 -b "${image:t}") > "$image.sha256"
}
check_publish 1 "缺少 ${image:t}"
other="Build/other/${app:t}"
ditto "$staged" "$other"
plutil -replace JNLSourceCommit -string "$sibling" "$other/Contents/Info.plist"
codesign --force --sign - "$other"
pack_image "$other"
check_publish 1 "不是同一份"
pack_image "$staged"
mv "$image.sha256" saved.sha256
check_publish 1 "缺少 ${image:t}.sha256"
(cd Build && shasum -a 256 -b "${archive:t}") > "$image.sha256"
check_publish 1 "与它的 .sha256 不符"
mv saved.sha256 "$image.sha256"

# A later checkout is fine if the signed archive still matches the annotated tag.
fixture_git update-ref HEAD "$(fixture_git commit-tree "$tree" -p "$second" -m third)"
print '离线测试' > notes.txt
check_publish 0 "本地核对通过" notes.txt

scripts/build-app.sh release >/dev/null
if [[ "$(plutil -extract JNLSourceCommit raw -expect string -o - "$app_plist")" != "$(fixture_git rev-parse HEAD)" \
    || "$(plutil -extract JNLSourceDirty raw -expect bool -o - "$app_plist")" != true ]]; then
  print -u2 "有未跟踪文件的构建必须记录提交和 JNLSourceDirty"
  failed=1
fi
(( failed == 0 )) || exit 1
print "✓ 发布前核对完整历史、附注标签、构建来源、校验文件、归档应用身份和安装磁盘映像，全程离线"
