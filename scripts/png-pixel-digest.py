#!/usr/bin/env python3
"""Print a metadata-independent SHA-256 for a non-interlaced PNG.

Wikimedia periodically re-renders thumbnails. The pixels stay the same, but
ImageMagick refreshes tIME/tEXt/eXIf chunks, so a whole-file hash breaks
without any change to the image. This digest covers only the decoded image:
"width x height, bit depth, color type" followed by the unfiltered scanlines.

Standard library only, so it runs on every CI runner and on a fresh Mac.
"""

import hashlib
import struct
import sys
import zlib

PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"
CHANNELS = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}


def paeth(a: int, b: int, c: int) -> int:
    p = a + b - c
    pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
    if pa <= pb and pa <= pc:
        return a
    return b if pb <= pc else c


def digest(path: str) -> str:
    with open(path, "rb") as handle:
        data = handle.read()
    if not data.startswith(PNG_SIGNATURE):
        raise ValueError("not a PNG file")

    offset = len(PNG_SIGNATURE)
    header = None
    compressed = bytearray()
    while offset < len(data):
        (length,) = struct.unpack(">I", data[offset:offset + 4])
        kind = data[offset + 4:offset + 8]
        body = data[offset + 8:offset + 8 + length]
        if kind == b"IHDR":
            header = struct.unpack(">IIBBBBB", body)
        elif kind == b"IDAT":
            compressed.extend(body)
        elif kind == b"IEND":
            break
        offset += 12 + length

    if header is None:
        raise ValueError("missing IHDR")
    width, height, bit_depth, color_type, _, _, interlace = header
    if interlace != 0:
        raise ValueError("interlaced PNG is not supported")
    if color_type not in CHANNELS:
        raise ValueError(f"unsupported color type {color_type}")

    bits_per_pixel = CHANNELS[color_type] * bit_depth
    stride = (width * bits_per_pixel + 7) // 8
    pixel_bytes = max(1, bits_per_pixel // 8)
    raw = zlib.decompress(bytes(compressed))
    if len(raw) != height * (stride + 1):
        raise ValueError("unexpected decompressed size")

    sha = hashlib.sha256(f"{width}x{height}:{bit_depth}:{color_type}\n".encode())
    previous = bytearray(stride)
    for row in range(height):
        start = row * (stride + 1)
        filter_type = raw[start]
        line = bytearray(raw[start + 1:start + 1 + stride])
        for index in range(stride):
            left = line[index - pixel_bytes] if index >= pixel_bytes else 0
            up = previous[index]
            upper_left = previous[index - pixel_bytes] if index >= pixel_bytes else 0
            if filter_type == 1:
                line[index] = (line[index] + left) & 0xFF
            elif filter_type == 2:
                line[index] = (line[index] + up) & 0xFF
            elif filter_type == 3:
                line[index] = (line[index] + ((left + up) >> 1)) & 0xFF
            elif filter_type == 4:
                line[index] = (line[index] + paeth(left, up, upper_left)) & 0xFF
            elif filter_type != 0:
                raise ValueError(f"unknown filter {filter_type} on row {row}")
        sha.update(line)
        previous = line
    return sha.hexdigest()


if __name__ == "__main__":
    if len(sys.argv) != 2:
        print("usage: png-pixel-digest.py <file.png>", file=sys.stderr)
        sys.exit(2)
    try:
        print(digest(sys.argv[1]))
    except (OSError, ValueError, zlib.error) as error:
        print(f"png-pixel-digest: {error}", file=sys.stderr)
        sys.exit(1)
