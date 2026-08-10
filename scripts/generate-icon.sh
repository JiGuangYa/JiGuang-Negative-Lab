#!/bin/zsh
set -euo pipefail

project_dir="${0:A:h:h}"
source_svg="$project_dir/Support/AppIcon.svg"
destination_icns="$project_dir/Support/JNLIcon.icns"
icon_work_dir=$(mktemp -d /tmp/jnl-icon.XXXXXX)
trap 'rm -rf "$icon_work_dir"' EXIT

qlmanage -t -s 1024 -o "$icon_work_dir" "$source_svg" >/dev/null 2>&1
source_png=$(find "$icon_work_dir" -maxdepth 1 -type f -name '*.png' -print -quit)
if [[ -z "$source_png" ]]; then
    echo "无法渲染 AppIcon.svg" >&2
    exit 1
fi

iconset="$icon_work_dir/JNLIcon.iconset"
mkdir -p "$iconset"

for spec in \
    '16 icon_16x16.png' \
    '32 icon_16x16@2x.png' \
    '32 icon_32x32.png' \
    '64 icon_32x32@2x.png' \
    '128 icon_128x128.png' \
    '256 icon_128x128@2x.png' \
    '256 icon_256x256.png' \
    '512 icon_256x256@2x.png' \
    '512 icon_512x512.png' \
    '1024 icon_512x512@2x.png'; do
    size=${spec%% *}
    name=${spec#* }
    sips -z "$size" "$size" "$source_png" --out "$iconset/$name" >/dev/null
done

iconutil -c icns "$iconset" -o "$destination_icns"
xattr -c "$destination_icns"
echo "$destination_icns"
