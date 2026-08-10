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
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$contents_dir/Info.plist"

if [[ ! -f "$project_dir/Support/JNLIcon.icns" || "$project_dir/Support/AppIcon.svg" -nt "$project_dir/Support/JNLIcon.icns" ]]; then
    "$project_dir/scripts/generate-icon.sh" >/dev/null
fi

if [[ -f "$project_dir/Support/JNLIcon.icns" ]]; then
    cp "$project_dir/Support/JNLIcon.icns" "$resources_dir/JNLIcon.icns"
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string JNLIcon" "$contents_dir/Info.plist" 2>/dev/null || \
        /usr/libexec/PlistBuddy -c "Set :CFBundleIconFile JNLIcon" "$contents_dir/Info.plist"
fi

cp "$project_dir/Support/ThirdPartyNotices.md" "$resources_dir/ThirdPartyNotices.md"

xattr -cr "$app_dir"
codesign --force --deep --sign - "$app_dir"
echo "$app_dir"
