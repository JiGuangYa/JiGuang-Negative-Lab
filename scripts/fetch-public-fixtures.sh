#!/bin/zsh
set -euo pipefail

project_dir="${0:A:h:h}"
cache_dir="$project_dir/Tests/.fixture-cache"
pixel_digest="$project_dir/scripts/png-pixel-digest.py"
mkdir -p "$cache_dir"

download_verified() {
  local url="$1"
  local destination="$2"
  local expected_bytes="$3"
  local expected_digest="$4"
  local digest_bits="${5:-256}"

  if [[ -f "$destination" ]]; then
    local cached_sha
    cached_sha=$(shasum -a "$digest_bits" "$destination" | awk '{print $1}')
    local cached_bytes
    cached_bytes=$(stat -f '%z' "$destination")
    if [[ "$cached_sha" == "$expected_digest" && "$cached_bytes" == "$expected_bytes" ]]; then
      print "✓ 已校验 $(basename "$destination")"
      return
    fi
  fi

  local temporary="$destination.part"
  curl --fail --location --retry 3 --output "$temporary" "$url"
  local actual_bytes
  actual_bytes=$(stat -f '%z' "$temporary")
  local actual_sha256
  actual_sha256=$(shasum -a "$digest_bits" "$temporary" | awk '{print $1}')
  if [[ "$actual_bytes" != "$expected_bytes" || "$actual_sha256" != "$expected_digest" ]]; then
    rm -f "$temporary"
    print -u2 "素材校验失败：$(basename "$destination")"
    print -u2 "bytes $actual_bytes / $expected_bytes"
    print -u2 "sha$digest_bits $actual_sha256 / $expected_digest"
    return 1
  fi
  mv -f "$temporary" "$destination"
  print "✓ 已下载并校验 $(basename "$destination")"
}

# Wikimedia re-renders thumbnails from the immutable original and refreshes
# PNG metadata (tIME/tEXt/eXIf) each time, so whole-file hashes drift while the
# image stays identical. Preview fixtures are therefore pinned by a digest of
# the decoded pixels; the original files below keep their exact SHA-1 pins.
download_pixel_verified() {
  local url="$1"
  local destination="$2"
  local expected_pixel_digest="$3"

  if [[ -f "$destination" ]]; then
    local cached_digest
    cached_digest=$(python3 "$pixel_digest" "$destination" 2>/dev/null || true)
    if [[ "$cached_digest" == "$expected_pixel_digest" ]]; then
      print "✓ 已校验 $(basename "$destination")"
      return
    fi
  fi

  local temporary="$destination.part"
  curl --fail --location --retry 3 --output "$temporary" "$url"
  local actual_digest
  actual_digest=$(python3 "$pixel_digest" "$temporary" || true)
  if [[ "$actual_digest" != "$expected_pixel_digest" ]]; then
    rm -f "$temporary"
    print -u2 "素材像素校验失败：$(basename "$destination")"
    print -u2 "pixel-sha256 ${actual_digest:-<无法解码>} / $expected_pixel_digest"
    return 1
  fi
  mv -f "$temporary" "$destination"
  print "✓ 已下载并按像素校验 $(basename "$destination")"
}

download_pixel_verified \
  "https://upload.wikimedia.org/wikipedia/commons/thumb/b/bf/KodakEktar100GrainScan04.tif/lossless-page1-960px-KodakEktar100GrainScan04.tif.png" \
  "$cache_dir/KodakEktar100GrainScan04-960.png" \
  "a130e815fe5aae055c2df2b34b4f13866a674c42f7ac97b84571cd9652ad53ae"

download_pixel_verified \
  "https://upload.wikimedia.org/wikipedia/commons/thumb/c/c9/DirtPath_colorChecker_source_RAW-Export.png/960px-DirtPath_colorChecker_source_RAW-Export.png" \
  "$cache_dir/DirtPath-colorchecker-960.png" \
  "dd7cd8abce7ea9ee0924ca2d69af2ab3d93b2c87b359a7735cd7af74b99fa8f3"

if [[ "${1:-}" == "--full" ]]; then
  download_verified \
    "https://upload.wikimedia.org/wikipedia/commons/b/bf/KodakEktar100GrainScan04.tif" \
    "$cache_dir/KodakEktar100GrainScan04.tif" \
    "162104613" \
    "b990ea7ab616ef7280ad159c6d215fd279f0e856" \
    "1"
  download_verified \
    "https://upload.wikimedia.org/wikipedia/commons/c/c9/DirtPath_colorChecker_source_RAW-Export.png" \
    "$cache_dir/DirtPath-colorchecker-original.png" \
    "164355407" \
    "3782a63e99eb45da8e36eccfef13ca338a4ee0c3" \
    "1"
fi
