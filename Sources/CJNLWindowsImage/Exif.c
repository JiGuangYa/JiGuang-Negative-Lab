#include "Scan.h"
#include <stdio.h>
#include <string.h>

// PNG eXIf and WebP EXIF aren't exposed by all WIC versions. Preserve the
// original TIFF Make/Model for RAW, too: LibRaw normalizes them for camera
// lookup, while the Studio relinking and flat-field keys use exact EXIF text.
// Read only IFD0 and its EXIF subdirectory. No recursive offset following.
typedef struct {
    FILE *file;
    int64_t base, size;
    int big;
    void *context;
    JNLTagVisitor visit;
} Directory;

static int read_at(Directory *d, int64_t offset, void *bytes, size_t length) {
    if (offset < 0 || offset > d->size || (uint64_t)(d->size-offset) < length) return 0;
    return !_fseeki64(d->file, d->base + offset, SEEK_SET) && fread(bytes, 1, length, d->file) == length;
}

static uint32_t integer(const uint8_t *p, int bytes, int big) {
    uint32_t n = 0;
    for (int i=0; i<bytes; ++i) n = (n<<8) | p[big ? i : bytes-1-i];
    return n;
}

static uint32_t tags(Directory *d, uint32_t offset, JNLScan *scan, int exif) {
    uint8_t record[12], value[256];
    if (!offset || !read_at(d, offset, record, 2)) return 0;
    unsigned count = integer(record, 2, d->big);
    if (count > 4096 || (int64_t)offset + 2 + count*12 > d->size) return 0;
    uint32_t next = 0;
    for (unsigned i=0; i<count; ++i) {
        if (!read_at(d, (int64_t)offset + 2 + 12*i, record, 12)) break;
        uint32_t tag = integer(record, 2, d->big);
        uint32_t type = integer(record+2, 2, d->big);
        uint32_t n = integer(record+4, 4, d->big);
        static const int sizes[] = {0,1,1,2,4,8,0,1,0,4,8};
        if (!n || n > sizeof(value) || type >= sizeof sizes / sizeof *sizes || !sizes[type]) continue;
        if (!exif && tag == 34665 && type == 4 && n == 1) {
            next = integer(record+8, 4, d->big);
            continue;
        }
        size_t length = n * sizes[type];
        if (length > sizeof(value)) continue;
        if (length <= 4) memcpy(value, record+8, length);
        else if (!read_at(d, integer(record+8, 4, d->big), value, length)) continue;
        if (d->visit) {
            // RATIONAL is a pair of independently byte-ordered LONGs.
            int unit = sizes[type] == 8 ? 4 : sizes[type];
            if (d->big && unit > 1) {
                for (size_t j = 0; j < length; j += unit) {
                    uint32_t number = integer(value+j, unit, 1);
                    memcpy(value+j, &number, unit);
                }
            }
            d->visit(d->context, exif, tag, type, n, value, length);
            continue;
        }
        if (type == 2) {
            value[length < sizeof(value) ? length : length-1] = 0;
#define TEXT(field) snprintf(scan->field, sizeof scan->field, "%s", (const char *)value)
            if (!exif && tag == 271) TEXT(make);
            if (!exif && tag == 272) TEXT(model);
            if (exif && tag == 42036) TEXT(lens);
            if (exif && tag == 42033) TEXT(serial);
            if (exif && tag == 42037) TEXT(lensSerial);
            if (exif && tag == 36867) TEXT(date);
#undef TEXT
        } else if (type == 3) {
            unsigned v = integer(value, 2, d->big);
            if (!exif && tag == 274 && v >= 1 && v <= 8) scan->orientation = v;
            if (exif && tag == 34855) scan->iso = v;
        } else if (exif && type == 5) {
            unsigned denom = integer(value+4, 4, d->big);
            if (!denom) continue;
            double v = (double)integer(value, 4, d->big) / denom;
            if (tag == 37386) scan->focal = v;
            if (tag == 33437) scan->aperture = v;
            if (tag == 33434) scan->shutter = v;
        }
    }
    return next;
}

static void read_metadata(const uint16_t *path, JNLScan *scan, void *context, JNLTagVisitor visit) {
    Directory d = {0};
    d.context = context;
    d.visit = visit;
    if (_wfopen_s(&d.file, (const wchar_t *)path, L"rb") || !d.file) return;
    uint8_t header[12];
    if (_fseeki64(d.file, 0, SEEK_END)) goto done;
    d.size = _ftelli64(d.file);
    if (!read_at(&d, 0, header, 12)) goto done;
    int png = !memcmp(header, "\x89PNG\r\n\x1a\n", 8);
    int webp = !memcmp(header, "RIFF", 4) && !memcmp(header+8, "WEBP", 4);
    if (header[0] == 0xff && header[1] == 0xd8) {
        int64_t offset = 2;
        for (unsigned i = 0; i < 4096; ++i) {
            if (!read_at(&d, offset, header, 10) || header[0] != 0xff || header[1] == 0xda) goto done;
            uint32_t length = integer(header+2, 2, 1);
            if (length < 2 || length > d.size-offset-2) goto done;
            if (header[1] == 0xe1 && length >= 16 && !memcmp(header+4, "Exif\0\0", 6)) {
                d.base = offset+10;
                d.size = length-8;
                break;
            }
            offset += length+2;
        }
    } else if (png || webp) {
        int64_t offset = png ? 8 : 12;
        for (unsigned i=0; i<4096; ++i) {
            if (!read_at(&d, offset, header, 8)) goto done;
            uint32_t length = integer(header+(png ? 0 : 4), 4, png);
            if (!memcmp(header+(png ? 4 : 0), png ? "eXIf" : "EXIF", 4)) {
                if (length > d.size-offset-8) goto done;
                d.base = offset+8;
                d.size = length;
                if (webp && read_at(&d, 0, header, 6) && !memcmp(header, "Exif\0\0", 6)) {
                    d.base += 6;
                    d.size -= 6;
                }
                break;
            }
            offset += (int64_t)length + (png ? 12 : 8+(length&1));
        }
    }
    if (!read_at(&d, 0, header, 8)) goto done;
    d.big = !memcmp(header, "MM", 2);
    if ((!d.big && memcmp(header, "II", 2)) || integer(header+2, 2, d.big) != 42) goto done;
    uint32_t next = tags(&d, integer(header+4, 4, d.big), scan, 0);
    if (next) tags(&d, next, scan, 1);
done:
    fclose(d.file);
}

void jnl_exif(const uint16_t *path, JNLScan *scan) {
    read_metadata(path, scan, NULL, NULL);
}

void jnl_camera_tags(const uint16_t *path, void *context, JNLTagVisitor visit) {
    if (visit) read_metadata(path, NULL, context, visit);
}
