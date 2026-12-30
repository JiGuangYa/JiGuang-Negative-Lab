#!/bin/zsh
set -euo pipefail

# Build the pinned, encoder-only AVIF graph used by the macOS host. The source
# archives are vendored so this script never follows a moving URL or loads a
# machine-local codec. Run it from the repository root.
project_dir=${0:A:h:h}
vendor_dir="$project_dir/Vendor/AVIF"
archive="$vendor_dir/macos-arm64/libavif.a"
libavif_sha='9c859c7c12ccb0f407511bfe303e6a7247f5f6738f54852662c6df8048daddf4'
libaom_sha='1e86d8a5ab7b901e94bab535808964ad430bb4b3b916e2a1c49a3afabfa22dfd'
archive_sha='9d5c3bbca041e424769f540e121954b67d383025f092c8537848b979aa0b4104'

[[ "$(uname -m)" == arm64 ]] || { print -u2 'AVIF macOS build requires arm64'; exit 1; }
command -v cmake >/dev/null || { print -u2 'cmake is required'; exit 1; }
[[ -f "$vendor_dir/libavif-1.2.1.tar.gz" && -f "$vendor_dir/libaom-3.9.1.tar.gz" ]] || {
    print -u2 'Pinned AVIF source archives are missing'
    exit 1
}
[[ "$(shasum -a 256 "$vendor_dir/libavif-1.2.1.tar.gz" | awk '{print $1}')" == "$libavif_sha" ]] || {
    print -u2 'Unexpected libavif source checksum'
    exit 1
}
[[ "$(shasum -a 256 "$vendor_dir/libaom-3.9.1.tar.gz" | awk '{print $1}')" == "$libaom_sha" ]] || {
    print -u2 'Unexpected libaom source checksum'
    exit 1
}
build_root=$(mktemp -d "${TMPDIR:-/tmp}/jnl-avif.XXXXXX")
trap 'rm -rf "$build_root"' EXIT
mkdir -p "$build_root/libavif-1.2.1/ext/aom"
tar -xzf "$vendor_dir/libavif-1.2.1.tar.gz" -C "$build_root"
tar -xzf "$vendor_dir/libaom-3.9.1.tar.gz" -C "$build_root/libavif-1.2.1/ext/aom"

cmake -S "$build_root/libavif-1.2.1" -B "$build_root/libavif-1.2.1/build" \
    -G 'Unix Makefiles' -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=27.0 \
    -DBUILD_SHARED_LIBS=OFF -DAVIF_BUILD_APPS=OFF -DAVIF_BUILD_TESTS=OFF \
    -DAVIF_BUILD_GDK_PIXBUF=OFF -DAVIF_LIBYUV=OFF -DAVIF_CODEC_AOM=LOCAL \
    -DAVIF_CODEC_AOM_ENCODE=ON -DAVIF_CODEC_AOM_DECODE=OFF \
    -DCONFIG_AV1_ENCODER=1 -DCONFIG_AV1_DECODER=0 \
    -DENABLE_DOCS=OFF -DENABLE_EXAMPLES=OFF -DENABLE_TESTDATA=OFF \
    -DENABLE_TESTS=OFF -DENABLE_TOOLS=OFF
cmake --build "$build_root/libavif-1.2.1/build" --target avif_static --parallel 4

[[ -f "$build_root/libavif-1.2.1/build/libavif.a" ]] || {
    print -u2 'libavif static archive was not produced'
    exit 1
}
[[ "$(shasum -a 256 "$build_root/libavif-1.2.1/build/libavif.a" | awk '{print $1}')" == "$archive_sha" ]] || {
    print -u2 'Rebuilt libavif archive checksum does not match the pinned binary'
    exit 1
}
mkdir -p "${archive:h}"
cp "$build_root/libavif-1.2.1/build/libavif.a" "$archive"
print -r -- "$(shasum -a 256 "$archive")"
