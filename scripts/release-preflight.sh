#!/bin/zsh
set -euo pipefail

project_dir="${0:A:h:h}"
plist_path="$project_dir/Support/Info.plist"
allow_dirty=false
require_tag=false
require_windows_ci=false
with_public_fixtures=false
metadata_only=false
real_raw=""
verification_dir=""

cleanup() {
  [[ -z "$verification_dir" || ! -d "$verification_dir" ]] || find "$verification_dir" -depth -delete
}
trap cleanup EXIT

usage() {
  cat <<'EOF'
Usage: ./scripts/release-preflight.sh [options]

By default this validates version metadata, requires a clean Git worktree,
runs the complete macOS core/diagnostic suite and builds the release app.

  --with-public-fixtures  Download pinned CC0 fixtures and require both checks.
  --real-raw PATH         Require the optional real camera-RAW integration gate.
  --require-tag           Require the annotated v<VERSION> tag on HEAD.
                          Implies --require-windows-ci outside GitHub Actions.
  --require-windows-ci    Require a successful "JNL Windows" workflow run for
                          the exact HEAD commit (needs an authenticated gh).
  --allow-dirty           Explicitly allow a dirty tree (local/CI diagnostics).
  --metadata-only         Only validate metadata, Git state and tag policy.
  --help                  Show this help.

On GitHub tag builds, the exact tag is required automatically.
EOF
}

while (( $# > 0 )); do
  case "$1" in
    --with-public-fixtures)
      with_public_fixtures=true
      shift
      ;;
    --real-raw)
      if (( $# < 2 )); then
        print -u2 -- "--real-raw 缺少文件路径"
        exit 2
      fi
      real_raw="$2"
      shift 2
      ;;
    --require-tag)
      require_tag=true
      shift
      ;;
    --require-windows-ci)
      require_windows_ci=true
      shift
      ;;
    --allow-dirty)
      allow_dirty=true
      shift
      ;;
    --metadata-only)
      metadata_only=true
      shift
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

cd "$project_dir"

if [[ "$(git rev-parse --is-inside-work-tree 2>/dev/null)" != true ]]; then
  print -u2 "发布检查必须在 Git 工作树中运行"
  exit 1
fi
if [[ "$(git rev-parse --is-shallow-repository)" != false ]]; then
  print -u2 "发布预检需要完整历史，不能使用浅克隆计算 build 号"
  exit 1
fi

if [[ ! -f VERSION || ! -f "$plist_path" ]]; then
  print -u2 "缺少 VERSION 或 Support/Info.plist"
  exit 1
fi

# Test overrides would let a package carry a version or build that no tag
# or commit vouches for.
if [[ -n "${APP_VERSION:-}" || -n "${APP_BUILD:-}" ]]; then
  print -u2 "发布预检不接受 APP_VERSION / APP_BUILD 覆盖；它们只用于更新测试"
  exit 1
fi

version=$(tr -d '[:space:]' < VERSION)
plist_version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$plist_path")
# build-app.sh numbers each build by its commit count.
build_number=$(git rev-list --count HEAD 2>/dev/null || true)
minimum_system=$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" "$plist_path")

if [[ "$version" != <->.<->.<-> ]]; then
  print -u2 "VERSION 必须是 x.y.z，当前为 $version"
  exit 1
fi
if [[ "$plist_version" != "$version" ]]; then
  print -u2 "VERSION ($version) 与 CFBundleShortVersionString ($plist_version) 不一致"
  exit 1
fi
if [[ "$build_number" != <-> || "$build_number" == 0 ]]; then
  print -u2 "无法从 git rev-list --count HEAD 得到 build 号"
  exit 1
fi
if /usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$plist_path" >/dev/null 2>&1; then
  print -u2 "Support/Info.plist 不应手写 CFBundleVersion；build-app.sh 会按提交数写入"
  exit 1
fi
if [[ "$minimum_system" != "27.0" ]]; then
  print -u2 "LSMinimumSystemVersion 预期为 27.0，当前为 $minimum_system"
  exit 1
fi
/usr/bin/plutil -lint "$plist_path" >/dev/null
if ! grep -Fq "当前版本为 \`$version\`" README.md; then
  print -u2 "README.md 缺少当前版本：$version"
  exit 1
fi
if ! grep -Eq "^## ${version//./\\.}([[:space:]]|—|$)" CHANGELOG.md; then
  print -u2 "CHANGELOG.md 缺少 $version 版本章节"
  exit 1
fi
print "✓ 版本元数据一致：$version (build $build_number)"

dirty_status=$(git status --porcelain --untracked-files=all)
if [[ -n "$dirty_status" && "$allow_dirty" != true ]]; then
  print -u2 "Git 工作树不干净；正式发布前请提交或处理以下变更："
  print -u2 -- "$dirty_status"
  print -u2 "仅本地诊断可显式使用 --allow-dirty"
  exit 1
fi
if [[ -n "$dirty_status" ]]; then
  print "! 已显式允许当前脏工作树"
else
  print "✓ Git 工作树干净"
fi

expected_tag="v$version"
if [[ "${GITHUB_REF_TYPE:-}" == "tag" ]]; then
  require_tag=true
  if [[ "${GITHUB_REF_NAME:-}" != "$expected_tag" ]]; then
    print -u2 "GitHub 标签 ${GITHUB_REF_NAME:-<unset>} 与 $expected_tag 不一致"
    exit 1
  fi
fi

head_tags=$(git tag --points-at HEAD)
if print -r -- "$head_tags" | grep -Fxq "$expected_tag"; then
  tag_object_type=$(git cat-file -t "refs/tags/$expected_tag" 2>/dev/null || true)
  if [[ "$tag_object_type" != "tag" ]]; then
    print -u2 "$expected_tag 必须是 annotated tag，不接受 lightweight tag"
    exit 1
  fi
  print "✓ 发布标签：$expected_tag"
elif [[ "$require_tag" == true ]]; then
  print -u2 "HEAD 必须带有标签 $expected_tag"
  exit 1
elif [[ -n "$head_tags" ]]; then
  print "· HEAD 现有标签（本次未要求标签）：${head_tags//$'\n'/, }"
else
  print "· 本地候选构建未要求标签；正式发布请加 --require-tag"
fi

if [[ "$metadata_only" == true ]]; then
  print "✓ 元数据/Git 预检完成"
  exit 0
fi

# One commit, one tag, one Release for both platforms: a release candidate is
# only valid if the Windows workflow built and tested this exact commit too.
# Inside GitHub Actions the workflows themselves are that evidence.
if [[ "$require_tag" == true && "${GITHUB_ACTIONS:-}" != true ]]; then
  require_windows_ci=true
fi
if [[ "$require_windows_ci" == true ]]; then
  if ! command -v gh >/dev/null 2>&1; then
    print -u2 "需要 GitHub CLI (gh) 核对 Windows 工作流"
    exit 1
  fi
  head_sha=$(git rev-parse HEAD)
  windows_runs=$(gh run list --workflow windows.yml --commit "$head_sha" --status success \
    --json databaseId --jq 'length') || {
    print -u2 "无法查询 JNL Windows 工作流（gh 是否已登录？）"
    exit 1
  }
  if [[ "$windows_runs" != <-> || "$windows_runs" == 0 ]]; then
    print -u2 "提交 ${head_sha:0:12} 没有成功的 JNL Windows 工作流运行；先推送该提交并等待 Windows 构建通过"
    exit 1
  fi
  print "✓ JNL Windows 工作流已在 ${head_sha:0:12} 上通过"
fi

# Every user-facing feature must exist on both platforms before a release.
if ! command -v node >/dev/null 2>&1; then
  print -u2 "需要 Node.js 运行两端功能对齐检查 scripts/check-parity.mjs"
  exit 1
fi
node "$project_dir/scripts/check-parity.mjs" --strict
print "✓ macOS 与 Windows 功能对齐检查通过"

if [[ "$with_public_fixtures" == true ]]; then
  "$project_dir/scripts/fetch-public-fixtures.sh"
  export JNL_REQUIRE_PUBLIC_FIXTURE=1
  export JNL_PUBLIC_NEGATIVE_SAMPLE="$project_dir/Tests/.fixture-cache/KodakEktar100GrainScan04-960.png"
fi

if [[ -n "$real_raw" ]]; then
  if [[ ! -f "$real_raw" || ! -r "$real_raw" ]]; then
    print -u2 "真实 RAW 门禁文件不可读：$real_raw"
    exit 1
  fi
  export JNL_REAL_RAW_SAMPLE="${real_raw:A}"
fi

"$project_dir/scripts/test-core.sh"
"$project_dir/scripts/build-app.sh" release >/dev/null

app_path="$project_dir/Build/JiGuang Negative Lab.app"
app_plist="$app_path/Contents/Info.plist"
app_version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$app_plist")
app_build=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$app_plist")
if [[ "$app_version" != "$version" || "$app_build" != "$build_number" ]]; then
  print -u2 "构建产物版本不一致：$app_version ($app_build)"
  exit 1
fi

# A File Provider-backed Documents folder can reattach FinderInfo after the
# build script has verified its signature. Verify the exact app contents from
# a clean /tmp copy so the preflight itself remains deterministic.
verification_dir=$(mktemp -d /tmp/jnl-preflight-signature.XXXXXX)
verified_app="$verification_dir/JiGuang Negative Lab.app"
ditto "$app_path" "$verified_app"
xattr -cr "$verified_app"
codesign --force --deep --sign - "$verified_app"
codesign --verify --deep --strict "$verified_app"

post_status=$(git status --porcelain --untracked-files=all)
if [[ "$allow_dirty" != true && -n "$post_status" ]]; then
  print -u2 "验证过程改写了 Git 工作树："
  print -u2 -- "$post_status"
  exit 1
fi

print "✓ 发布预检通过：$version (build $build_number)"
print "· 产物为 ad-hoc 签名，本检查不代表 Developer ID 签名或 notarization"
