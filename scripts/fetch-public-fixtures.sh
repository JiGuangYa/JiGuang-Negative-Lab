#!/bin/zsh
set -euo pipefail

project_dir="${0:A:h:h}"
cache_dir="$project_dir/Tests/.fixture-cache"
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
    print -u2 "素材校验失败：$(basename "$destination")"
    print -u2 "bytes $actual_bytes / $expected_bytes"
    print -u2 "sha$digest_bits $actual_sha256 / $expected_digest"
    return 1
  fi
  mv -f "$temporary" "$destination"
  print "✓ 已下载并校验 $(basename "$destination")"
}

download_verified \
  "https://upload.wikimedia.org/wikipedia/commons/thumb/b/bf/KodakEktar100GrainScan04.tif/lossless-page1-960px-KodakEktar100GrainScan04.tif.png" \
  "$cache_dir/KodakEktar100GrainScan04-960.png" \
  "3917388" \
  "5f151b90387ac217671b71d2a17ce2f52d0ececa8aee4421d1ac9b85cf114cb9"

download_verified \
  "https://upload.wikimedia.org/wikipedia/commons/thumb/c/c9/DirtPath_colorChecker_source_RAW-Export.png/960px-DirtPath_colorChecker_source_RAW-Export.png" \
  "$cache_dir/DirtPath-colorchecker-960.png" \
  "6775911" \
  "1c1d235194285fd8d58ea21f8a8db03187aa10bdf6d2d6f2c78a253840f9df4b"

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
