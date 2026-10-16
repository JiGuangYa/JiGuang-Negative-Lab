#!/bin/zsh
set -euo pipefail

# Renders the layered Liquid Glass icon (Support/AppIcon.icon, editable in
# Xcode's Icon Composer) into the static Support/JNLIcon.icns fallback used
# by builds on machines that only have the Command Line Tools.
project_dir="${0:A:h:h}"
source_icon="$project_dir/Support/AppIcon.icon"
destination_icns="$project_dir/Support/JNLIcon.icns"
icon_work_dir=$(mktemp -d /tmp/jnl-icon.XXXXXX)
trap 'rm -rf "$icon_work_dir"' EXIT

if ! xcrun --find actool >/dev/null 2>&1; then
    echo "需要完整 Xcode（actool）才能渲染 AppIcon.icon" >&2
    exit 1
fi

xcrun actool "$source_icon" \
    --compile "$icon_work_dir" \
    --platform macosx \
    --minimum-deployment-target 27.0 \
    --app-icon AppIcon \
    --output-partial-info-plist "$icon_work_dir/partial.plist" \
    --output-format human-readable-text >/dev/null

cp "$icon_work_dir/AppIcon.icns" "$destination_icns"
xattr -c "$destination_icns"
echo "$destination_icns"
