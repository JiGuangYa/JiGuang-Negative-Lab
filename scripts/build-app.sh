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
xcrun swift build -c "$configuration"
bin_dir=$(xcrun swift build -c "$configuration" --show-bin-path)

if [[ -d "$app_dir" ]]; then
    rm -rf "$app_dir"
fi

mkdir -p "$macos_dir" "$resources_dir"
cp "$bin_dir/JiGuangNegativeLab" "$macos_dir/JiGuangNegativeLab"
cp "$project_dir/Support/Info.plist" "$contents_dir/Info.plist"

version=$(tr -d '[:space:]' < "$project_dir/VERSION")
plist_version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$project_dir/Support/Info.plist")
build_number=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$project_dir/Support/Info.plist")
if [[ "$version" != "$plist_version" ]]; then
    print -u2 "VERSION ($version) 与 Support/Info.plist ($plist_version) 不一致"
    exit 1
fi
if [[ "$build_number" != <-> ]]; then
    print -u2 "CFBundleVersion 必须是正整数，当前为 $build_number"
    exit 1
fi
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$contents_dir/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $build_number" "$contents_dir/Info.plist"

if [[ ! -f "$project_dir/Support/JNLIcon.icns" || "$project_dir/Support/AppIcon.svg" -nt "$project_dir/Support/JNLIcon.icns" ]]; then
    "$project_dir/scripts/generate-icon.sh" >/dev/null
fi

if [[ -f "$project_dir/Support/JNLIcon.icns" ]]; then
    cp "$project_dir/Support/JNLIcon.icns" "$resources_dir/JNLIcon.icns"
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string JNLIcon" "$contents_dir/Info.plist" 2>/dev/null || \
        /usr/libexec/PlistBuddy -c "Set :CFBundleIconFile JNLIcon" "$contents_dir/Info.plist"
fi

cp "$project_dir/Support/ThirdPartyNotices.md" "$resources_dir/ThirdPartyNotices.md"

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
