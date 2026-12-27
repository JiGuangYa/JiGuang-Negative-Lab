#define LIBRAW_NODLL
#include <libraw/libraw.h>
#include "Scan.h"
#include <math.h>
#include <string.h>
#include <time.h>

// Residual linear camera profiles relative to LibRaw's as-shot transforms.
// Measured in extended linear sRGB against the unboosted Apple decoder
// (Tests/WindowsServices/raw.json). These are fixed per sensor, never a
// scene-dependent auto-level or tone curve. DNGs carry
// their own matrices and black level, including when converted from CR2.
typedef struct {
    const char *make, *model;
    float matrix[3][3], black[3];
} CameraProfile;

static const CameraProfile profiles[] = {
    {"Canon", "EOS 6D", {{1.091f,-.028f,-.029f},{.001f,1.060f,-.029f},{.005f,.025f,.997f}},
        {.00349f,.00340f,.00329f}},
    {"Canon", "EOS 5D", {{1.084f,-.056f,.003f},{-.048f,1.126f,-.047f},{-.009f,-.036f,1.072f}},
        {.00429f,.00362f,.00376f}},
    {"Nikon", "D7000", {{.996f,.036f,-.064f},{.029f,.858f,.081f},{.015f,.060f,.892f}},
        {.00323f,.00319f,.00323f}},
    {"Sony", "ILCE-6000", {{1.233f,-.107f,-.013f},{-.051f,1.144f,.016f},{.021f,-.055f,1.145f}},
        {.00357f,.00349f,.00364f}}
};

// A matrix alone exaggerates saturated blues (negative red) and yellows
// in these early Canon profiles. Compress chroma only in the two affected
// hue sectors, leaving the neutral axis, WB and midtone scale unchanged.
// The measured white limit models CIRAW's zero extended dynamic range.
// This is specific to these sensors. Do not clamp arbitrary camera data.
static void canon_gamut(float *p) {
    float r = p[0], g = p[1], b = p[2];
    if (b > g && b > r && b > 0) {
        float d = b - fmaxf(0, r);
        float w = fminf(1, fmaxf(0, .90f - 2*r/b)) * fminf(1, 4*(b-g)/b);
        float c = w*d*d / (d + 1.02f);
        float hue = fminf(1, fmaxf(0, g/b));
        p[0] += c * fminf(.45f, fmaxf(0, 2*hue - .09f)) * fminf(1, .37f/fmaxf(.01f, hue));
        p[1] -= c * (hue - .27f) * .9f;
        p[2] -= c * (1.25f - .9f*hue);
    }
    if (r > g && g > b && g > 0) {
        float w = fminf(1, fmaxf(0, 3*(g/r - .28f))) * fminf(1, fmaxf(0, 1 - 6*b/g));
        p[1] += .06f * g*w;
        p[2] -= .009f * g*w;
    }
    float peak = fmaxf(r, fmaxf(g, b));
    if (peak > 1.025f) {
        float excess = peak - 1.025f;
        for (int j = 0; j < 3; ++j) p[j] = fminf(1.025f, p[j] - excess*(j == 0 ? .085f : .24f));
    }
}

// dcraw flip bits encode transpose, vertical flip, horizontal flip.
static const unsigned exif[] = {1, 2, 4, 3, 5, 8, 6, 7};

int32_t jnl_raw_open(const uint16_t *path, uint32_t limit, JNLScan *s) {
    libraw_data_t *raw = libraw_init(0);
    if (!raw) return LIBRAW_UNSUFFICIENT_MEMORY;
    s->handle = raw;
#ifdef _WIN32
    int error = libraw_open_wfile(raw, (const wchar_t *)path);
#else
    // Standalone macOS comparison tool passes UTF-8.
    int error = libraw_open_file(raw, (const char *)path);
#endif
    if (error) return error;
    s->orientation = exif[raw->sizes.flip & 7];
    s->nativeWidth = raw->sizes.width;
    s->nativeHeight = raw->sizes.height;
    // Use the active photo, excluding the demosaic guard pixels that
    // dcraw retains. Older NEFs omit DefaultCropSize. The D7000's 4948
    // by 3280 readout has a 4928 by 3264 recording area at (8,8).
    libraw_raw_inset_crop_t crop = raw->sizes.raw_inset_crops[0];
    // Canon stores both the sensor photo area and the in-camera JPEG
    // aspect crop. CIRAW uses the former. Keep that choice for both
    // metadata and the demosaic window (including half-size decodes).
    if (!raw->idata.dng_version && !strcmp(raw->idata.normalized_make, "Canon")) {
        libraw_area_t area = raw->makernotes.canon.DefaultCropAbsolute;
        if (area.l >= raw->sizes.left_margin && area.t >= raw->sizes.top_margin &&
            area.r > area.l && area.b > area.t &&
            area.r < raw->sizes.left_margin + raw->sizes.width &&
            area.b < raw->sizes.top_margin + raw->sizes.height &&
            (area.r - area.l + 1 > crop.cwidth || area.b - area.t > crop.cheight)) {
            crop.cleft = area.l;
            crop.ctop = area.t;
            crop.cwidth = area.r - area.l + 1;
            crop.cheight = area.b - area.t + 1;
            raw->sizes.raw_inset_crops[0] = crop;
        }
    }
    // X-Trans demosaic alignment trims the recorded inset to a CFA
    // boundary. Recover the original RAF crop in sensor coordinates.
    if (!raw->idata.dng_version && !strcmp(raw->idata.normalized_model, "X-T2") &&
        crop.cwidth == 5998 && crop.cheight == 3997 && s->nativeWidth == 6032 && s->nativeHeight == 4028) {
        crop.cleft = 16;
        crop.ctop = 21;
        crop.cwidth = 6000;
        crop.cheight = 4000;
        raw->sizes.raw_inset_crops[0] = crop;
    }
    if (crop.cwidth && crop.cheight && crop.cwidth <= s->nativeWidth && crop.cheight <= s->nativeHeight) {
        s->nativeWidth = crop.cwidth;
        s->nativeHeight = crop.cheight + (!raw->idata.dng_version && (crop.cheight & 1) && crop.cheight < s->nativeHeight);
    } else if (s->nativeWidth == 4948 && s->nativeHeight == 3280 && strstr(raw->idata.model, "D7000")) {
        s->nativeWidth = 4928;
        s->nativeHeight = 3264;
    }
    if (!raw->idata.dng_version && s->nativeWidth == 4032 && s->nativeHeight == 3024 &&
        !strcmp(raw->idata.normalized_model, "COOLPIX P330")) {
        // No DefaultCropSize. The 12 MP recording area excludes the
        // demosaic guard band on each side, as in the D7000 case above.
        s->nativeWidth = 4000;
        s->nativeHeight = 3000;
    }
    double longest = fmax(s->nativeWidth, s->nativeHeight);
    if (!longest || !s->nativeWidth || !s->nativeHeight) return LIBRAW_DATA_ERROR;
    double scale = limit ? fmin(1, limit / longest) : 1;
    s->width = (unsigned)fmax(1, round(scale * s->nativeWidth));
    s->height = (unsigned)fmax(1, round(scale * s->nativeHeight));

#define COPY(field, source) snprintf(s->field, sizeof s->field, "%.*s", (int)sizeof(source), source)
    COPY(make, raw->idata.make);
    COPY(model, raw->idata.model);
    COPY(lens, raw->lens.Lens);
    COPY(serial, raw->shootinginfo.BodySerial);
    COPY(lensSerial, raw->lens.LensSerial);
#undef COPY
    s->focal = raw->other.focal_len;
    s->aperture = raw->other.aperture;
    s->shutter = raw->other.shutter;
    s->iso = raw->other.iso_speed;
    if (raw->other.timestamp) {
        struct tm wall;
#ifdef _WIN32
        if (localtime_s(&wall, &raw->other.timestamp) == 0)
#else
        if (localtime_r(&raw->other.timestamp, &wall))
#endif
            strftime(s->date, sizeof s->date, "%Y:%m:%d %H:%M:%S", &wall);
    }

#ifdef _WIN32
    jnl_exif(path, s);
#endif
    // LibRaw has no automatic lens profile stage. In particular it never
    // applies vignetting compensation on top of a JNL flat field.
    raw->params.user_flip = 0;
    // A monochrome linear DNG has no green or blue measurements. LibRaw's
    // missing-WB fallback would estimate gains from three empty channels
    // and quantize almost the whole scan to zero before our Float32 step.
    raw->params.use_camera_wb = raw->idata.colors != 1;
    if (raw->idata.colors == 1)
        for (int c = 0; c < 4; ++c) raw->params.user_mul[c] = 1;
    raw->params.no_auto_bright = 1;
    raw->params.adjust_maximum_thr = 0;
    raw->params.gamm[0] = raw->params.gamm[1] = 1;
    raw->params.output_bps = 16;
    raw->params.half_size = limit && limit <= 2000 && scale <= .5;
    if (limit && limit <= 2000) raw->params.user_qual = 0;
    // Avoid LibRaw's integer RGB conversion, which clamps negative and
    // super-white components. Retain all the demosaiced camera channels.
    raw->params.output_color = 0;
    raw->params.highlight = 1;
    return 0;
}

int32_t jnl_raw_read(JNLScan *s, float *out, uint8_t *clipping, int legacy) {
    libraw_data_t *raw = s->handle;
    int error = libraw_unpack(raw);
    if (!error) error = libraw_dcraw_process(raw);
    if (error) return error;
    unsigned w = raw->sizes.iwidth, h = raw->sizes.iheight;
    int channels = raw->idata.colors;
    if (!w || !h || !raw->image || channels < 1 || channels > 4) return LIBRAW_DATA_ERROR;
    // JNL versions before 0.22 applied EXIF twice. Only
    // rotations of 90/270 degrees survive that composition (as 180 degrees).
    int reverse = legacy && (s->orientation == 6 || s->orientation == 8);
    // highlight=1 normalizes WB to the largest multiplier. Restore green
    // unity in floating point so a change in WB doesn't change exposure.
    // Linear baseline only. Camera profiles conventionally place a diffuse
    // white below sensor saturation. The Apple decoder averages +0.2 EV on
    // the public reference set. Prefer the declared DNG baseline when present.
    float ev = raw->color.dng_levels.baseline_exposure;
    if (!raw->idata.dng_version || !(ev >= -8 && ev <= 8)) ev = channels == 1 ? 0.f : .2f;
    float gain = exp2f(ev) / (65535.f * fmaxf(.0001f, raw->color.pre_mul[1]));
    int canon = 0;
    float matrix[3][4] = {{0}}, black[3] = {0};
    memcpy(matrix, raw->color.rgb_cam, sizeof matrix);
    if (!raw->idata.dng_version && channels == 3) {
        for (unsigned i = 0; i < sizeof profiles / sizeof *profiles; ++i) {
            const CameraProfile *p = &profiles[i];
            if (strcmp(raw->idata.normalized_make, p->make) || strcmp(raw->idata.normalized_model, p->model)) continue;
            canon = !strcmp(p->make, "Canon");
            for (int c = 0; c < 3; ++c) {
                black[c] = p->black[c];
                for (int k = 0; k < 3; ++k) {
                    matrix[c][k] = 0;
                    for (int j = 0; j < 3; ++j) matrix[c][k] += p->matrix[c][j] * raw->color.rgb_cam[j][k];
                }
            }
            break;
        }
    }
    // The decoded channel ceiling is the matrix/WB result of a full raw
    // sample. Keep it per channel so a boosted red channel does not hide a
    // saturated green channel, and vice versa.
    s->clippingRed = s->clippingGreen = s->clippingBlue = 0;
    for (int c = 0; c < 3; ++c) {
        float sum = 0;
        for (int k = 0; k < channels; ++k) sum += fmaxf(0, matrix[c][k]);
        (&s->clippingRed)[c] = sum * 65535.f * gain - black[c];
    }
    if (canon) {
        s->clippingRed = fminf(s->clippingRed, 1.025f);
        s->clippingGreen = fminf(s->clippingGreen, 1.025f);
        s->clippingBlue = fminf(s->clippingBlue, 1.025f);
    }
    s->clippingKnown = s->clippingRed > 0 && s->clippingGreen > 0 && s->clippingBlue > 0;

    unsigned pitch = w;
    unsigned divisor = raw->params.half_size ? 2 : 1;
    unsigned cw = (s->nativeWidth + divisor-1)/divisor, ch = (s->nativeHeight + divisor-1)/divisor;
    unsigned left = 0, top = 0;
    if (cw <= w && ch <= h) {
        left = (w-cw)/2;
        top = (h-ch)/2;
        const libraw_raw_inset_crop_t crop = raw->sizes.raw_inset_crops[0];
        if (crop.cwidth && crop.cheight) {
            int x = (int)crop.cleft - raw->sizes.left_margin;
            int y = (int)crop.ctop - raw->sizes.top_margin;
            // Some CR2 DefaultCrop values use an inclusive bottom edge.
            if (s->nativeHeight > crop.cheight) --y;
            if (x >= 0 && x/divisor <= w-cw) left = x/divisor;
            if (y >= 0 && y/divisor <= h-ch) top = y/divisor;
        } else if (s->nativeWidth == 4928 && w == 4948/divisor && strstr(raw->idata.model, "D7000")) {
            left = 8/divisor;
        }
        w = cw;
        h = ch;
    }
    for (unsigned y = 0; y < s->height; ++y) {
        unsigned y0 = (uint64_t)y*h/s->height, y1 = (uint64_t)(y+1)*h/s->height;
        for (unsigned x = 0; x < s->width; ++x) {
            unsigned x0 = (uint64_t)x*w/s->width, x1 = (uint64_t)(x+1)*w/s->width;
            double sums[4] = {0};
            unsigned count = 0;
            for (unsigned row = y0; row < y1 || row == y0; ++row) {
                for (unsigned col = x0; col < x1 || col == x0; ++col) {
                    const ushort *p = raw->image[(size_t)(row+top)*pitch+col+left];
                    for (int k = 0; k < channels; ++k) sums[k] += p[k];
                    ++count;
                }
            }
            uint8_t clipped = 0;
            for (int k = 0; k < channels && k < 4; ++k) {
                float white = 65535.f * fmaxf(0.0001f, raw->color.pre_mul[k]);
                if (sums[k] / count >= 0.99f * white) clipped |= (uint8_t)(1u << k);
            }
            size_t i = (size_t)y*s->width + x;
            if (reverse) i = (size_t)s->width*s->height - 1 - i;
            if (clipping) clipping[i] = clipped;
            for (int c = 0; c < 3; ++c) {
                double value = 0;
                for (int k = 0; k < channels; ++k) value += matrix[c][k]*sums[k];
                out[4*i+c] = (float)(channels == 1 ? sums[0] : value) * gain / count - black[c];
            }
            if (canon) canon_gamut(out + 4*i);
            out[4*i+3] = 1;
        }
    }
    return 0;
}

void jnl_raw_close(JNLScan *s) {
    if (s->handle) libraw_close(s->handle);
    s->handle = NULL;
}

const char *jnl_raw_error(int32_t status) { return libraw_strerror(status); }
