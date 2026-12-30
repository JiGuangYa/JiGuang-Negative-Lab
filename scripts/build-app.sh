#!/bin/zsh
set -euo pipefail

script_dir=${0:A:h}
project_dir=${script_dir:h}
configuration=${1:-release}
app_name="JiGuang Negative Lab"
app_dir="$project_dir/Build/$app_name.app"
contents_dir="$app_dir/Contents"
macos_dir="$contents_dir/MacOS"
resources_dir="$contents_dir/Resources"

cd "$project_dir"
# SwiftPM links the committed encoder archive directly. Verify its pinned
# digest before compiling so a stale or altered binary cannot enter the app.
avif_archive="$project_dir/Vendor/AVIF/macos-arm64/libavif.a"
avif_archive_sha='9d5c3bbca041e424769f540e121954b67d383025f092c8537848b979aa0b4104'
[[ -f "$avif_archive" ]] || { print -u2 'Missing committed libavif archive'; exit 1; }
[[ "$(shasum -a 256 "$avif_archive" | awk '{print $1}')" == "$avif_archive_sha" ]] || {
    print -u2 'Unexpected committed libavif archive checksum'
    exit 1
}
# Pin both identifiers before compilation. APP_BUILD still supports Git-free test builds.
source_commit=$(git rev-parse --verify 'HEAD^{commit}' 2>/dev/null || true)
if [[ -n "$source_commit" ]]; then
    initial_status=$(git status --porcelain --untracked-files=all)
fi
# Never package a metallib that is stale relative to its Metal source.
"$script_dir/build-metal-kernels.sh" --check
xcrun swift build -c "$configuration"
bin_dir=$(xcrun swift build -c "$configuration" --show-bin-path)

if [[ -d "$app_dir" ]]; then
    rm -rf "$app_dir"
fi

mkdir -p "$macos_dir" "$resources_dir"
cp "$bin_dir/JiGuangNegativeLab" "$macos_dir/JiGuangNegativeLab"
cp "$bin_dir/jnl" "$macos_dir/jnl"
cp "$bin_dir/jnl-studio-cli" "$macos_dir/jnl-studio-cli"
if [[ "$configuration" == release ]]; then
    # Leave SwiftPM's binaries and dSYMs intact. Remove only debug and local
    # symbols from the copies before signing the app and both helpers below.
    xcrun strip -S -x -no_code_signature_warning "$macos_dir"/*
fi
cp "$project_dir/Support/Info.plist" "$contents_dir/Info.plist"

set_plist_string() {
    /usr/libexec/PlistBuddy -c "Add :$1 string $2" "$contents_dir/Info.plist" 2>/dev/null || \
        /usr/libexec/PlistBuddy -c "Set :$1 $2" "$contents_dir/Info.plist"
}

version=$(tr -d '[:space:]' < "$project_dir/VERSION")
plist_version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$project_dir/Support/Info.plist")
if [[ "$version" != "$plist_version" ]]; then
    print -u2 "VERSION ($version) 与 Support/Info.plist ($plist_version) 不一致"
    exit 1
fi
# The updater orders builds by commit count. Only the SHA identifies the source.
# APP_VERSION / APP_BUILD are for update tests; release-preflight.sh refuses them.
app_version=${APP_VERSION:-$version}
build_number=${APP_BUILD:-$(git rev-list --count "$source_commit" 2>/dev/null || true)}
if [[ "$app_version" != <->.<->.<-> ]]; then
    print -u2 "版本号必须是 x.y.z，当前为 $app_version"
    exit 1
fi
if [[ "$build_number" != <-> || "$build_number" == 0 ]]; then
    print -u2 "无法确定 build 号（git rev-list --count HEAD）；不在 Git 仓库中构建时请设置 APP_BUILD"
    exit 1
fi
set_plist_string CFBundleShortVersionString "$app_version"
set_plist_string CFBundleVersion "$build_number"

# Prefer the layered Liquid Glass icon compiled by actool (full Xcode). It
# provides the light, dark, tinted and clear variants macOS 26+ renders.
# Command Line Tools-only builds fall back to the pre-rendered .icns.
icon_work_dir=$(mktemp -d /tmp/jnl-app-icon.XXXXXX)
if xcrun --find actool >/dev/null 2>&1 && xcrun actool "$project_dir/Support/AppIcon.icon" \
        --compile "$icon_work_dir" \
        --platform macosx \
        --minimum-deployment-target 27.0 \
        --app-icon AppIcon \
        --output-partial-info-plist "$icon_work_dir/partial.plist" \
        --output-format human-readable-text >/dev/null 2>&1 \
    && [[ -f "$icon_work_dir/Assets.car" && -f "$icon_work_dir/AppIcon.icns" ]]; then
    cp "$icon_work_dir/Assets.car" "$resources_dir/Assets.car"
    cp "$icon_work_dir/AppIcon.icns" "$resources_dir/AppIcon.icns"
    set_plist_string CFBundleIconFile AppIcon
    set_plist_string CFBundleIconName AppIcon
elif [[ -f "$project_dir/Support/JNLIcon.icns" ]]; then
    cp "$project_dir/Support/JNLIcon.icns" "$resources_dir/JNLIcon.icns"
    set_plist_string CFBundleIconFile JNLIcon
fi

# SwiftPM builds a command-line product. Package the app's two actions with
# its resources before signing, just as an application target does in Xcode.
intent_source="$project_dir/Sources/JNLApp/Services/PhotoIntents.swift"
if [[ -f "$intent_source" ]]; then
    objects="${bin_dir:h:h}/Intermediates.noindex/JiGuangNegativeLab.build/${bin_dir:t}/JiGuangNegativeLab-p.build/Objects-normal/$(uname -m)"
    constants=("$objects"/*.swiftconstvalues(N))
    list="$icon_work_dir/intent-values"
    print -r -- "$intent_source" > "$icon_work_dir/intent-sources"
    print -rl -- "${constants[@]}" > "$list"
    tool=$(xcrun --find appintentsmetadataprocessor)
    "$tool" --module-name JNLApp --platform-family macOS --deployment-target 27.0 \
        --toolchain-dir "${tool:h:h:h}" --sdk-root "$(xcrun --sdk macosx --show-sdk-path)" \
        --xcode-version "$(xcodebuild -version | awk '/Build version/ {print $3}')" \
        --target-triple "$(uname -m)-apple-macosx27.0" --output "$resources_dir" \
        --source-file-list "$icon_work_dir/intent-sources" --swift-const-vals-list "$list"
    actions="$resources_dir/Metadata.appintents/extract.actionsdata"
    for name in DevelopAndExportIntent ImportFolderIntent; do
        LC_ALL=C grep -q "$name" "$actions" || { print -u2 "Missing App Intent: $name"; exit 1; }
    done
fi
rm -rf "$icon_work_dir"

cp "$project_dir/CHANGELOG.md" "$resources_dir/CHANGELOG.md"
cp "$project_dir/Support/ThirdPartyNotices.md" "$resources_dir/ThirdPartyNotices.md"
mkdir -p "$resources_dir/AVIF-Licenses"
cp "$project_dir"/Support/AVIF-Licenses/* "$resources_dir/AVIF-Licenses/"
for localization_dir in "$project_dir"/Support/Localization/*.lproj(N); do
    cp -R "$localization_dir" "$resources_dir/"
done
# The Mac interface looks its text up by the Chinese in the code.
node "$project_dir/scripts/localize-mac.mjs" "$resources_dir"

if [[ -n "$source_commit" ]]; then
    # A change during the build also makes the recorded commit insufficient.
    final_commit=$(git rev-parse --verify HEAD)
    final_status=$(git status --porcelain --untracked-files=all)
    plutil -insert JNLSourceCommit -string "$source_commit" "$contents_dir/Info.plist"
    if [[ -n "$initial_status" || -n "$final_status" || "$final_commit" != "$source_commit" ]]; then
        plutil -insert JNLSourceDirty -bool true "$contents_dir/Info.plist"
    fi
fi

signed_app=false
for attempt in 1 2 3; do
    # Cloud-backed Documents folders can reattach Finder/FileProvider xattrs
    # between packaging and signing. Clear, sign and strictly verify as one
    # bounded operation so local builds do not fail intermittently.
    xattr -cr "$app_dir"
    if codesign --force --deep --sign - "$app_dir"; then
        xattr -d com.apple.FinderInfo "$app_dir" 2>/dev/null || true
        xattr -d 'com.apple.fileprovider.fpfs#P' "$app_dir" 2>/dev/null || true
        if codesign --verify --deep --strict "$app_dir"; then
            signed_app=true
            break
        fi
    fi
    echo "签名验证未通过，重试 $attempt/3" >&2
done

if [[ "$signed_app" != true ]]; then
    echo "无法在当前文件提供器目录中生成可验证的应用签名" >&2
    exit 1
fi
echo "$app_dir"
